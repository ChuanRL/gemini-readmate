import 'dart:math';
import 'package:dio/dio.dart';
import '../storage_service.dart';
import '../model_selector_service.dart';
import 'rpd_cache_service.dart';

class GeminiApiClient {
  static const String defaultBaseUrl = 'https://generativelanguage.googleapis.com/v1beta';

  static List<dynamic>? _cachedRawModels;
  static Future<List<dynamic>>? _inFlightModelsFetch;
  static int _modelCacheGeneration = 0;

  static List<String>? _cachedSpeedModel;
  static List<String>? _cachedLayoutModel;
  static List<String>? _cachedTtsModel;
  static CancelToken? cancelToken;
  
  static int _ocrKeyIndex = 0;
  static int _ttsKeyIndex = 0;

  static void resetKeyCursors({bool clearModelCache = false}) {
    _ocrKeyIndex = 0;
    _ttsKeyIndex = 0;
    if (clearModelCache) {
      _modelCacheGeneration++;
      _cachedRawModels = null;
      _inFlightModelsFetch = null;
      _cachedSpeedModel = null;
      _cachedLayoutModel = null;
      _cachedTtsModel = null;
    }
  }

  static bool _isCancelException(Object e) {
    return e is DioException &&
        (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel);
  }

  static String getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : defaultBaseUrl;
  }

  static void resetCancelToken() {
    cancelToken = CancelToken();
  }

  static void cancelRequest() {
    cancelToken?.cancel();
  }

  static Dio createDio({
    void Function(String)? onLog,
    Duration receiveTimeout = const Duration(seconds: 120),
  }) {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: receiveTimeout,
    ));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains(':generateContent') && onLog != null) {
            try {
              final data = options.data as Map<String, dynamic>;
              final config = data['generationConfig'] as Map<String, dynamic>?;
              final modalities = config?['responseModalities'] ?? 'None';
              final hasSchema = config?['responseSchema'] != null;
              final thinkingLevel = config?['thinkingConfig']?['thinkingLevel'] ?? 'Default';
              final modelMatch = RegExp(r'/models/([^:]+):').firstMatch(options.path);
              final modelLabel = modelMatch?.group(1) ?? 'Unknown';
              onLog('🔎 [SYS_CONFIG] Model: $modelLabel | Thinking: $thinkingLevel | Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');
            } catch (e) {}
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          if (response.requestOptions.path.contains(':generateContent') && onLog != null) {
            try {
              final data = response.data as Map<String, dynamic>;
              final usage = data['usageMetadata'] as Map<String, dynamic>?;
              if (usage != null) {
                final thoughts = usage['thoughtsTokenCount'];
                final thoughtsStr = thoughts != null ? ', Thoughts: $thoughts' : '';
                onLog('✅ [META_USAGE] HTTP 200 | InTokens: ${usage["promptTokenCount"]}, OutTokens: ${usage["candidatesTokenCount"]}$thoughtsStr');
              }
            } catch (e) {}
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          if (e.requestOptions.path.contains(':generateContent') && onLog != null) {
            onLog('❌ [API_ERROR] HTTP ${e.response?.statusCode}: ${e.message}');
          }
          return handler.next(e);
        },
      ),
    );
    return dio;
  }

  static Future<List<dynamic>> _fetchModelsList({
    void Function(String)? onLog,
    CancelToken? requestCancelToken,
  }) async {
    final keys = await StorageService.getValidApiKeys();
    if (keys.isEmpty) throw Exception('API Key is missing');

    final dio = createDio(onLog: onLog);
    final baseUrl = getBaseUrl();
    final effectiveCancelToken = requestCancelToken ?? cancelToken;
    Object? lastError;

    for (int i = 0; i < keys.length; i++) {
      if (effectiveCancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: '$baseUrl/models'),
          type: DioExceptionType.cancel,
        );
      }
      final apiKey = keys[i];
      try {
        final List<dynamic> allModels = [];
        String? pageToken;

        do {
          final queryParams = <String, dynamic>{'pageSize': 1000};
          if (pageToken != null && pageToken.isNotEmpty) {
            queryParams['pageToken'] = pageToken;
          }
          final resp = await dio.get(
            '$baseUrl/models',
            queryParameters: queryParams,
            cancelToken: effectiveCancelToken,
            options: Options(headers: {'x-goog-api-key': apiKey}),
          );
          final data = resp.data as Map<String, dynamic>;
          final batch = (data['models'] as List<dynamic>?) ?? [];
          allModels.addAll(batch);
          pageToken = data['nextPageToken'] as String?;
        } while (pageToken != null && pageToken.isNotEmpty);

        return allModels;
      } catch (e) {
        if (_isCancelException(e)) rethrow;
        lastError = e;
        onLog?.call('⚠️ API Key ${i + 1} 取得模型清單失敗，嘗試下一把 Key...');
      }
    }

    throw Exception('Failed to fetch models: $lastError');
  }

  static Future<List<dynamic>> _getRawModels({
    void Function(String)? onLog,
    CancelToken? requestCancelToken,
  }) async {
    if (_cachedRawModels != null) return _cachedRawModels!;
    final inFlight = _inFlightModelsFetch;
    if (inFlight != null) return inFlight;

    final int generation = _modelCacheGeneration;
    late final Future<List<dynamic>> fetchFuture;
    fetchFuture = () async {
      try {
        final models = await _fetchModelsList(
          onLog: onLog,
          requestCancelToken: requestCancelToken,
        );
        if (generation == _modelCacheGeneration) {
          _cachedRawModels = models;
        }
        return models;
      } finally {
        if (generation == _modelCacheGeneration &&
            identical(_inFlightModelsFetch, fetchFuture)) {
          _inFlightModelsFetch = null;
        }
      }
    }();

    _inFlightModelsFetch = fetchFuture;
    return fetchFuture;
  }

  static Future<List<String>> discoverSpeedModel({void Function(String)? onLog}) async {
    if (_cachedSpeedModel != null) return _cachedSpeedModel!;
    final int generation = _modelCacheGeneration;
    final keys = await StorageService.getValidApiKeys();
    final models = await _getRawModels(onLog: onLog, requestCancelToken: cancelToken);
    final selected = ModelSelectorService.selectSpeedModel(models, validKeyCount: keys.length, onLog: onLog);
    if (generation == _modelCacheGeneration) {
      _cachedSpeedModel = selected;
    }
    return selected;
  }

  static Future<List<String>> discoverLayoutModel({void Function(String)? onLog}) async {
    if (_cachedLayoutModel != null) return _cachedLayoutModel!;
    final int generation = _modelCacheGeneration;
    final keys = await StorageService.getValidApiKeys();
    final models = await _getRawModels(onLog: onLog, requestCancelToken: cancelToken);
    final selected = ModelSelectorService.selectLayoutModel(models, validKeyCount: keys.length, onLog: onLog);
    if (generation == _modelCacheGeneration) {
      _cachedLayoutModel = selected;
    }
    return selected;
  }

  static Future<List<String>> discoverTTSModel({void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;
    final int generation = _modelCacheGeneration;
    try {
      final rawModels = await _getRawModels(onLog: onLog, requestCancelToken: cancelToken);
      final models = List<dynamic>.from(rawModels);
      models.add({"name": "models/gemini-3.1-flash-tts-preview", "supportedGenerationMethods": ["generateContent"]});
      models.add({"name": "models/gemini-2.5-flash-tts", "supportedGenerationMethods": ["generateContent"]});
      final selected = ModelSelectorService.selectTtsModel(models, onLog: onLog);
      if (generation == _modelCacheGeneration) {
        _cachedTtsModel = selected;
      }
      return selected;
    } catch (e) {
      if (_isCancelException(e)) rethrow;
      final fallback = ['gemini-3.1-flash-tts-preview', 'gemini-2.5-flash-tts'];
      if (generation == _modelCacheGeneration) {
        _cachedTtsModel = fallback;
      }
      return fallback;
    }
  }

  static Future<Response> executeVisionTask({
    required List<String> topModels,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
    int? maxRetries,
  }) async {
    return _executeWithKeyRotation(
      topModels: topModels,
      data: data,
      isTts: false,
      onLog: onLog,
      maxRetriesOverride: maxRetries,
    );
  }

  static Future<Response> executeTtsTask({
    required List<String> topModels,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
  }) async {
    return _executeWithKeyRotation(
      topModels: topModels,
      data: data,
      isTts: true,
      onLog: onLog,
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // 解析 429 錯誤，精確區分 RPD / RPM / RPD=0
  // ═══════════════════════════════════════════════════════════════

  /// 解析 429 錯誤回傳的 quotaId，判定是 RPD、RPM 還是 RPD=0
  /// 回傳: 'rpd' | 'rpd_zero' | 'rpm' | 'unknown'
  static String _classifyQuotaError(DioException e) {
    try {
      if (e.response?.data is Map) {
        final errorData = e.response!.data['error'] as Map<String, dynamic>?;
        if (errorData == null) return 'unknown';

        final details = errorData['details'] as List<dynamic>?;
        final message = (errorData['message'] ?? '').toString().toLowerCase();

        if (details != null) {
          for (var detail in details) {
            if (detail is Map<String, dynamic>) {
              final violations = detail['violations'] as List<dynamic>?;
              if (violations != null) {
                for (var v in violations) {
                  if (v is Map<String, dynamic>) {
                    final quotaId = (v['quotaId'] ?? '').toString();
                    if (quotaId.toLowerCase().contains('perday')) {
                      // 確認是否為 RPD=0（limit: 0）
                      if (message.contains('limit: 0') || message.contains('limit:0')) {
                        return 'rpd_zero';
                      }
                      return 'rpd';
                    }
                    if (quotaId.toLowerCase().contains('perminute')) {
                      return 'rpm';
                    }
                  }
                }
              }
            }
          }
        }

        // 若無法從 details 解析，退而求其次從 message 判斷
        if (message.contains('per day') || message.contains('perday') || message.contains('daily')) {
          if (message.contains('limit: 0') || message.contains('limit:0')) {
            return 'rpd_zero';
          }
          return 'rpd';
        }
        if (message.contains('per minute') || message.contains('perminute') || message.contains('rate limit')) {
          return 'rpm';
        }

        // 通用的 resource exhausted 但無法精確分類 → 視為 RPM（暫時性）
        return 'rpm';
      }
    } catch (_) {}
    return 'unknown';
  }

  // ═══════════════════════════════════════════════════════════════
  // 核心執行引擎：Key 輪替 + 模型備援 + RPD 持久化冷卻
  // ═══════════════════════════════════════════════════════════════

  static Future<Response> _executeWithKeyRotation({
    required List<String> topModels,
    required Map<String, dynamic> data,
    required bool isTts,
    void Function(String)? onLog,
    int? maxRetriesOverride,
  }) async {
    final keys = await StorageService.getValidApiKeys();
    if (keys.isEmpty) throw Exception('API_KEYS_EMPTY');

    final baseUrl = getBaseUrl();
    final CancelToken? requestCancelToken = cancelToken;
    // 視覺模型遇卡頓應快速切換備援（35秒超時），TTS 語音合成保留較長等待（120秒）
    final dio = createDio(
      onLog: onLog,
      receiveTimeout: isTts ? const Duration(seconds: 120) : const Duration(seconds: 35),
    );

    // 依據是 OCR 還是 TTS，決定使用哪一套游標並正規化至 0..keys.length-1
    final int rawStartIndex = isTts ? _ttsKeyIndex : _ocrKeyIndex;
    final int startKeyIndex = ((rawStartIndex % keys.length) + keys.length) % keys.length;
    if (isTts) {
      _ttsKeyIndex = startKeyIndex;
    } else {
      _ocrKeyIndex = startKeyIndex;
    }

    for (int offset = 0; offset < keys.length; offset++) {
      final int currentKeyIndex = (startKeyIndex + offset) % keys.length;
      final apiKey = keys[currentKeyIndex];
      onLog?.call('🔄 [${isTts ? 'TTS' : 'OCR'} 系統] 正在使用 API Key ${currentKeyIndex + 1} / ${keys.length}');

      bool hadRpdOnThisKey = false; // 追蹤此 Key 是否有真正的 RPD 額滿
      int availableModelCount = 0;  // 追蹤此 Key 有多少可用模型

      for (int i = 0; i < topModels.length; i++) {
        final modelName = topModels[i];

        // 檢查持久化冷卻（RPD 3 小時）
        if (RpdCacheService.isModelCoolingDown(apiKey, modelName)) {
          onLog?.call('⏭️ [$modelName] RPD 冷卻中 (3h)，跳過');
          continue;
        }

        // 檢查 RPD=0 冷卻（30 天）
        if (RpdCacheService.isModelBlocked(apiKey, modelName)) {
          onLog?.call('⏭️ [$modelName] 尚未開放 (RPD=0，30天冷卻中)，跳過');
          continue;
        }

        availableModelCount++;

        final url = '$baseUrl/models/$modelName:generateContent';
        
        // Handle Gemini 3.7+ breaking changes (remove parameters) using 3-part SemVer
        // gemini-helium → (4, 0, 5), gemini-4-hydrogen → (4, 0, 0)
        Map<String, dynamic> requestData = data;
        final lowerModelName = modelName.toLowerCase();
        int? semVerKey;
        if (lowerModelName == 'gemini-helium') {
          semVerKey = 4 * 10000 + 0 * 100 + 5; // 4.0.5
        } else if (lowerModelName == 'gemini-4-hydrogen') {
          semVerKey = 4 * 10000 + 0 * 100 + 0; // 4.0.0
        } else {
          final match = RegExp(r'gemini-(\d+)(?:\.(\d+))?(?:\.(\d+))?').firstMatch(lowerModelName);
          if (match != null) {
            final major = int.tryParse(match.group(1) ?? '0') ?? 0;
            final minor = int.tryParse(match.group(2) ?? '0') ?? 0;
            final patch = int.tryParse(match.group(3) ?? '0') ?? 0;
            semVerKey = major * 10000 + minor * 100 + patch;
          }
        }

        if (semVerKey != null && semVerKey >= 30700) {
          requestData = Map<String, dynamic>.from(data);
          final oldConfig = data.containsKey('generationConfig')
              ? Map<String, dynamic>.from(data['generationConfig'])
              : <String, dynamic>{};
          final Map<String, dynamic> cleanConfig = {};

          if (oldConfig.containsKey('responseMimeType')) {
            cleanConfig['responseMimeType'] = oldConfig['responseMimeType'];
          }
          if (oldConfig.containsKey('responseSchema')) {
            cleanConfig['responseSchema'] = oldConfig['responseSchema'];
          }
          // TTS 需要保留 responseModalities 和 speechConfig
          if (oldConfig.containsKey('responseModalities')) {
            cleanConfig['responseModalities'] = oldConfig['responseModalities'];
          }
          if (oldConfig.containsKey('speechConfig')) {
            cleanConfig['speechConfig'] = oldConfig['speechConfig'];
          }
          // Gemini 3.7+ / 4.0+ 思考型視覺模型預設深度思考過久，鎖定 LOW 避免 2 分鐘超時
          if (!isTts) {
            cleanConfig['thinkingConfig'] = {'thinkingLevel': 'LOW'};
          }

          if (cleanConfig.isNotEmpty) {
            requestData['generationConfig'] = cleanConfig;
          }
        } else if (!isTts && semVerKey != null && semVerKey >= 30600) {
          requestData = Map<String, dynamic>.from(data);
          final updatedConfig = data.containsKey('generationConfig')
              ? Map<String, dynamic>.from(data['generationConfig'])
              : <String, dynamic>{};
          updatedConfig['thinkingConfig'] = {'thinkingLevel': 'LOW'};
          requestData['generationConfig'] = updatedConfig;
        }
        
        int retries = 0;
        int maxRetries = maxRetriesOverride ?? (isTts ? 5 : 1);
        while (retries < maxRetries) {
          try {
            if (requestCancelToken?.isCancelled ?? false) {
              throw DioException(
                requestOptions: RequestOptions(path: url),
                type: DioExceptionType.cancel,
              );
            }
            return await dio.post(
              url,
              cancelToken: requestCancelToken,
              data: requestData,
              options: Options(headers: {'x-goog-api-key': apiKey}),
            );
          } catch (e) {
            if (_isCancelException(e)) {
              onLog?.call('⏹️ [$modelName] 請求已取消，中止備援輪詢。');
              rethrow;
            }

            final int? statusCode = e is DioException ? e.response?.statusCode : null;
            final bool isServerError = statusCode == 503;
            final bool isRateLimit = statusCode == 429;
            
            if (isRateLimit && e is DioException) {
              final quotaType = _classifyQuotaError(e);

              if (quotaType == 'rpd_zero') {
                // RPD=0：該模型尚未開放，記錄最新嘗試時間，30 天後重試
                onLog?.call('🚫 [$modelName] RPD=0，此帳戶目前無法使用此模型，30 天內跳過。');
                RpdCacheService.markModelBlocked(apiKey, modelName);
                break; // 換下一個模型
              }

              if (quotaType == 'rpd') {
                // 真正的 RPD 額滿：記入持久化 cache，3 小時冷卻
                onLog?.call('⚠️ [$modelName] RPD 每日額度耗盡，進入 3 小時冷卻期。');
                RpdCacheService.recordRpd(apiKey, modelName);
                hadRpdOnThisKey = true;
                break; // 換下一個模型
              }

              // RPM 或 unknown：暫時性限流
              if (isTts) {
                // TTS 模型選擇少，值得重試
                retries++;
                if (retries >= maxRetries) {
                  onLog?.call('❌ [$modelName] RPM 重試 $maxRetries 次失敗，切換備位模型。');
                  break;
                }
                
                int baseDelayMs = 3000 * pow(2, retries - 1).toInt();
                if (baseDelayMs > 30000) baseDelayMs = 30000;
                int jitter = Random().nextInt(1000);
                int totalDelayMs = baseDelayMs + jitter;
                
                onLog?.call('⏳ [$modelName] RPM 限流，${totalDelayMs/1000} 秒後重試 (第 $retries/$maxRetries 次)...');
                await Future.delayed(Duration(milliseconds: totalDelayMs));
                if (requestCancelToken?.isCancelled ?? false) {
                  onLog?.call('⏹️ [$modelName] 請求已取消，中止重試。');
                  throw DioException(
                    requestOptions: RequestOptions(path: url),
                    type: DioExceptionType.cancel,
                  );
                }
                continue;
              } else {
                // 非 TTS：不重試，直接換模型
                onLog?.call('⏭️ [$modelName] RPM 限流，直接切換下一模型。');
                break;
              }
            }

            if (isServerError) {
              if (isTts) {
                // TTS 遇到 503：值得重試
                retries++;
                if (retries >= maxRetries) {
                  onLog?.call('❌ [$modelName] 503 重試 $maxRetries 次失敗，切換備位模型。');
                  break;
                }
                
                int baseDelayMs = 3000 * pow(2, retries - 1).toInt();
                if (baseDelayMs > 30000) baseDelayMs = 30000;
                int jitter = Random().nextInt(1000);
                int totalDelayMs = baseDelayMs + jitter;
                
                onLog?.call('⏳ [$modelName] 503 擁塞，${totalDelayMs/1000} 秒後重試 (第 $retries/$maxRetries 次)...');
                await Future.delayed(Duration(milliseconds: totalDelayMs));
                if (requestCancelToken?.isCancelled ?? false) {
                  onLog?.call('⏹️ [$modelName] 請求已取消，中止重試。');
                  throw DioException(
                    requestOptions: RequestOptions(path: url),
                    type: DioExceptionType.cancel,
                  );
                }
                continue;
              } else {
                // 非 TTS 遇到 503：不重試，直接換模型
                onLog?.call('⏭️ [$modelName] 503 擁塞，直接切換下一模型。');
                break;
              }
            }
            
            // 其他錯誤（網路斷線等）
            onLog?.call('❌ [$modelName] 異常: $e');
            break;
          }
        }
        
        if (i < topModels.length - 1) {
          onLog?.call('🔄 嘗試使用備援模型 ${topModels[i + 1]}...');
        }
      }
      
      // 判定是否應該推進 Key 游標：
      // 只有在此 Key 確實有模型遇到 RPD 額滿，或所有可用模型都冷卻中時，才推進
      if (hadRpdOnThisKey || availableModelCount == 0) {
        onLog?.call('⚠️ [${isTts ? 'TTS' : 'OCR'} 系統] API Key ${currentKeyIndex + 1} 可用模型額度耗盡，切換下一個 Key。');
        final int nextKeyIndex = (currentKeyIndex + 1) % keys.length;
        
        // 單執行緒條件更新（CAS）：僅當全域游標仍等於本次 Key 時才推進，防止平行請求倒退覆寫
        if (isTts) {
          if (_ttsKeyIndex == currentKeyIndex) {
            _ttsKeyIndex = nextKeyIndex;
          }
        } else {
          if (_ocrKeyIndex == currentKeyIndex) {
            _ocrKeyIndex = nextKeyIndex;
          }
        }
        
        if (offset < keys.length - 1) {
          onLog?.call('🔄 [${isTts ? 'TTS' : 'OCR'} 游標] 切換至 API Key ${nextKeyIndex + 1}');
        }
      } else {
        // 所有模型都是暫時性失敗（RPM/503），不推進 Key
        // 直接拋出錯誤讓上層決定如何處理
        onLog?.call('❌ [${isTts ? 'TTS' : 'OCR'} 系統] API Key ${currentKeyIndex + 1} 所有模型暫時不可用 (RPM/503)。');
        throw Exception('ALL_MODELS_TEMPORARILY_UNAVAILABLE');
      }
    }

    throw Exception('QUOTA_EXCEEDED');
  }
}
