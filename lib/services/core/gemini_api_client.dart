import 'dart:convert';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../storage_service.dart';
import '../model_selector_service.dart';
import 'rpd_cache_service.dart';

/// 三軌獨立 API Key 游標，避免某一軌額滿拖累其他軌道
enum QuotaTrack { layout, ocr, tts }

class GeminiApiClient {
  static const String defaultBaseUrl = 'https://generativelanguage.googleapis.com/v1beta';

  static List<dynamic>? _cachedRawModels;
  static Future<List<dynamic>>? _inFlightModelsFetch;
  static int _modelCacheGeneration = 0;

  static List<String>? _cachedSpeedModel;
  static List<String>? _cachedLayoutModel;
  static List<String>? _cachedTtsModel;
  static CancelToken? cancelToken;
  
  static int _layoutKeyIndex = 0;
  static int _ocrKeyIndex = 0;
  static int _ttsKeyIndex = 0;

  static const Duration _transientPenaltyDuration = Duration(minutes: 5);
  static final Map<String, DateTime> _transientPenaltyUntil = {};

  @visibleForTesting
  static Duration debugTransientRescueDelay = const Duration(milliseconds: 1500);

  @visibleForTesting
  static Dio Function({void Function(String)? onLog, Duration receiveTimeout})? debugDioFactory;

  @visibleForTesting
  static Future<List<String>> Function()? debugKeysProvider;

  @visibleForTesting
  static int debugGetKeyIndex(QuotaTrack track) => _getKeyIndex(track);

  @visibleForTesting
  static void debugResetTransientPenalties() => _transientPenaltyUntil.clear();

  @visibleForTesting
  static bool debugIsModelPenalized(String modelName) {
    final now = DateTime.now();
    _pruneExpiredPenalties(now);
    final until = _transientPenaltyUntil[modelName.toLowerCase()];
    return until != null && now.isBefore(until);
  }

  static void _pruneExpiredPenalties(DateTime now) {
    _transientPenaltyUntil.removeWhere((_, until) => !now.isBefore(until));
  }

  static void _penalizeModel(String modelName) {
    _transientPenaltyUntil[modelName.toLowerCase()] =
        DateTime.now().add(_transientPenaltyDuration);
  }

  static void _clearModelPenalty(String modelName) {
    _transientPenaltyUntil.remove(modelName.toLowerCase());
  }

  static List<String> _reorderByTransientPenalty(List<String> models) {
    final now = DateTime.now();
    _pruneExpiredPenalties(now);
    final healthy = <String>[];
    final penalized = <String>[];
    for (final m in models) {
      final until = _transientPenaltyUntil[m.toLowerCase()];
      if (until != null && now.isBefore(until)) {
        penalized.add(m);
      } else {
        healthy.add(m);
      }
    }
    return [...healthy, ...penalized];
  }

  static bool _isTimeoutException(Object e) {
    return e is DioException &&
        (e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.sendTimeout);
  }

  static int _getKeyIndex(QuotaTrack track) {
    switch (track) {
      case QuotaTrack.layout:
        return _layoutKeyIndex;
      case QuotaTrack.ocr:
        return _ocrKeyIndex;
      case QuotaTrack.tts:
        return _ttsKeyIndex;
    }
  }

  static void _setKeyIndex(QuotaTrack track, int value) {
    switch (track) {
      case QuotaTrack.layout:
        _layoutKeyIndex = value;
        break;
      case QuotaTrack.ocr:
        _ocrKeyIndex = value;
        break;
      case QuotaTrack.tts:
        _ttsKeyIndex = value;
        break;
    }
  }

  static String _trackLabel(QuotaTrack track) {
    switch (track) {
      case QuotaTrack.layout:
        return 'LAYOUT';
      case QuotaTrack.ocr:
        return 'OCR';
      case QuotaTrack.tts:
        return 'TTS';
    }
  }

  static final Set<String> _modelsWithoutMinimalThinking = {
    'gemini-4-hydrogen',
    'gemini-3.8-flash',
    'gemini-3.7-flash',
  };

  static final Set<String> _modelsWithoutMediumThinking = {};
  static final Set<String> _modelsWithoutThinkingConfig = {};

  static bool _matchesPrefixSet(String modelName, Set<String> prefixes) {
    final lower = modelName.toLowerCase();
    return prefixes.any(
      (prefix) => lower == prefix || lower.startsWith('$prefix-'),
    );
  }

  static bool _lacksMinimalThinking(String modelName) {
    return _matchesPrefixSet(modelName, _modelsWithoutMinimalThinking);
  }

  static bool _lacksMediumThinking(String modelName) {
    return _matchesPrefixSet(modelName, _modelsWithoutMediumThinking);
  }

  static bool _lacksThinkingConfig(String modelName) {
    return _matchesPrefixSet(modelName, _modelsWithoutThinkingConfig);
  }

  static bool _isThinkingLevelError(DioException e) {
    if (e.response?.statusCode != 400) return false;
    final body = '${e.response?.data ?? ''} ${e.message ?? ''}'.toLowerCase();
    return body.contains('thinking') || body.contains('minimal');
  }

  static void resetKeyCursors({bool clearModelCache = false}) {
    _layoutKeyIndex = 0;
    _ocrKeyIndex = 0;
    _ttsKeyIndex = 0;
    if (clearModelCache) {
      _modelCacheGeneration++;
      _cachedRawModels = null;
      _inFlightModelsFetch = null;
      _cachedSpeedModel = null;
      _cachedLayoutModel = null;
      _cachedTtsModel = null;
      _transientPenaltyUntil.clear();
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
            } catch (_) {
              // 忽略日誌攔截器解析例外，避免影響 API 呼叫
            }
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
            } catch (_) {
              // 忽略日誌攔截器解析例外，避免影響 API 呼叫
            }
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

  static Future<void> prewarmModels() async {
    try {
      await _getRawModels(requestCancelToken: null);
    } catch (_) {
      // 背景預熱失敗（如尚未填寫 Key 或離線）靜默略過，不干擾 UI
    }
  }

  static Future<List<String>> discoverTTSModel({void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;
    final int generation = _modelCacheGeneration;
    try {
      final rawModels = await _getRawModels(onLog: onLog, requestCancelToken: cancelToken);
      final selected = ModelSelectorService.selectTtsModel(rawModels, onLog: onLog);
      if (generation == _modelCacheGeneration) {
        _cachedTtsModel = selected;
      }
      return selected;
    } catch (e) {
      if (_isCancelException(e)) rethrow;
      const fallback = ['gemini-3.8-flash-tts', 'gemini-3.8-flash-lite-tts'];
      if (generation == _modelCacheGeneration) {
        _cachedTtsModel = List<String>.from(fallback);
      }
      return List<String>.from(fallback);
    }
  }

  static Future<Response> executeVisionTask({
    required QuotaTrack track,
    required List<String> topModels,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
    int? maxRetries,
    String preferredThinkingLevel = 'LOW',
    String? legacyFlashThinkingLevel,
  }) async {
    return _executeWithKeyRotation(
      track: track,
      topModels: topModels,
      data: data,
      onLog: onLog,
      maxRetriesOverride: maxRetries,
      preferredThinkingLevel: preferredThinkingLevel,
      legacyFlashThinkingLevel: legacyFlashThinkingLevel,
    );
  }

  static Future<Response> executeTtsTask({
    required List<String> topModels,
    Map<String, dynamic>? data,
    Map<String, dynamic> Function(String modelName)? dataBuilder,
    void Function(String)? onLog,
  }) async {
    return _executeWithKeyRotation(
      track: QuotaTrack.tts,
      topModels: topModels,
      data: data,
      dataBuilder: dataBuilder,
      onLog: onLog,
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // 解析 429 錯誤，精確區分 RPD / RPM / RPD=0
  // ═══════════════════════════════════════════════════════════════

  static final RegExp _limitZeroPattern = RegExp(r'\blimit\s*:\s*0(?![.\d])');

  /// 解析 429 回應內容（支援 Map 或 JSON String），掃描所有 violations 後判定。
  /// 優先權：'rpd_zero' > 'rpd' > 'rpm'（完全依據 API 回傳，不寫死任何免費層數值）。
  @visibleForTesting
  static String classifyQuotaErrorData(dynamic responseData) {
    try {
      dynamic parsed = responseData;
      if (parsed is String) {
        if (parsed.trim().isEmpty) return 'unknown';
        parsed = jsonDecode(parsed);
      }
      if (parsed is! Map) return 'unknown';

      final errorData = parsed['error'];
      if (errorData is! Map) return 'unknown';

      final message = (errorData['message'] ?? '').toString().toLowerCase();
      final bool messageHasZero = _limitZeroPattern.hasMatch(message);

      bool hasDaily = false;
      bool hasMinute = false;
      bool hasZeroQuota = false;

      final details = errorData['details'];
      if (details is List) {
        for (final detail in details) {
          if (detail is! Map) continue;
          final violations = detail['violations'];
          if (violations is! List) continue;
          for (final v in violations) {
            if (v is! Map) continue;
            final combined =
                '${v['quotaId'] ?? ''} ${v['quotaMetric'] ?? ''} ${v['description'] ?? ''}'
                    .toLowerCase();
            if (combined.contains('perday') ||
                combined.contains('per_day') ||
                combined.contains('per day') ||
                combined.contains('daily')) {
              hasDaily = true;
            }
            if (combined.contains('perminute') ||
                combined.contains('per_minute') ||
                combined.contains('per minute')) {
              hasMinute = true;
            }
            if (v['quotaValue']?.toString().trim() == '0') {
              hasZeroQuota = true;
            }
          }
        }
      }

      if (hasZeroQuota || messageHasZero) {
        return 'rpd_zero';
      }
      if (hasDaily) {
        return 'rpd';
      }
      if (hasMinute) {
        return 'rpm';
      }

      // 若 details 無明確標記，退而從 message 檢索
      if (message.contains('per day') ||
          message.contains('perday') ||
          message.contains('per_day') ||
          message.contains('daily')) {
        return 'rpd';
      }
      if (message.contains('per minute') ||
          message.contains('perminute') ||
          message.contains('per_minute') ||
          message.contains('rate limit')) {
        return 'rpm';
      }

      // 通用 RESOURCE_EXHAUSTED 但無法精確分類 → 保守視為暫時性 RPM
      return 'rpm';
    } catch (_) {
      return 'unknown';
    }
  }

  /// 解析 429 錯誤回傳，判定是 RPD、RPM 還是 RPD=0
  /// 回傳: 'rpd' | 'rpd_zero' | 'rpm' | 'unknown'
  static String _classifyQuotaError(DioException e) {
    return classifyQuotaErrorData(e.response?.data);
  }

  // ═══════════════════════════════════════════════════════════════
  // 核心執行引擎：三軌獨立 Key 輪替 + 模型備援 + RPD 持久化冷卻
  // ═══════════════════════════════════════════════════════════════

  static Future<({Response? response, bool exhaustedOrBlocked})> _tryModelWithThinkingFallback({
    required Dio dio,
    required String baseUrl,
    required String apiKey,
    required String modelName,
    required bool isTts,
    required Map<String, dynamic> baseRequestData,
    required int maxRetries,
    required Duration receiveTimeout,
    required CancelToken? requestCancelToken,
    String? preferredThinkingLevel,
    String? legacyFlashThinkingLevel,
    void Function(String)? onLog,
  }) async {
    final url = '$baseUrl/models/$modelName:generateContent';
    final int? semVerKey = ModelSelectorService.resolveSemVerKey(modelName);

    bool hasFallbackFromMedium = false;
    bool hasFallbackFromMinimal = false;
    bool hasFallbackFromLow = false;
    bool shouldPenalizeTransient = false;
    int retries = 0;

    while (retries < maxRetries) {
      Map<String, dynamic> requestData = baseRequestData;
      String? sentThinkingLevel;

      // 保留原 generationConfig；僅對非 TTS 且 3.0+ 視覺模型注入 thinkingLevel
      if (!isTts &&
          semVerKey != null &&
          semVerKey >= 30000 &&
          !_lacksThinkingConfig(modelName)) {
        final String baseDesiredLevel = (preferredThinkingLevel ?? 'LOW').toUpperCase();
        final String desiredLevel = (legacyFlashThinkingLevel != null &&
                semVerKey >= 30000 &&
                semVerKey < 30600)
            ? legacyFlashThinkingLevel.toUpperCase()
            : baseDesiredLevel;
        String effectiveLevel = desiredLevel;
        if (effectiveLevel == 'MEDIUM' && _lacksMediumThinking(modelName)) {
          effectiveLevel = 'LOW';
        } else if (effectiveLevel == 'MINIMAL' && _lacksMinimalThinking(modelName)) {
          effectiveLevel = 'LOW';
        }
        requestData = Map<String, dynamic>.from(baseRequestData);
        final updatedConfig = baseRequestData.containsKey('generationConfig')
            ? Map<String, dynamic>.from(baseRequestData['generationConfig'] as Map)
            : <String, dynamic>{};
        updatedConfig['thinkingConfig'] = {'thinkingLevel': effectiveLevel};
        requestData['generationConfig'] = updatedConfig;
        sentThinkingLevel = effectiveLevel;
      }

      try {
        if (requestCancelToken?.isCancelled ?? false) {
          throw DioException(
            requestOptions: RequestOptions(path: url),
            type: DioExceptionType.cancel,
          );
        }
        final resp = await dio.post(
          url,
          cancelToken: requestCancelToken,
          data: requestData,
          options: Options(headers: {'x-goog-api-key': apiKey}),
        );
        // 一旦成功回傳 HTTP 200，立即解除 5 分鐘短期降級
        _clearModelPenalty(modelName);
        return (response: resp, exhaustedOrBlocked: false);
      } catch (e) {
        if (_isCancelException(e)) {
          onLog?.call('⏹️ [$modelName] 請求已取消，中止備援輪詢。');
          rethrow;
        }

        if (!isTts && e is DioException && _isThinkingLevelError(e)) {
          if (sentThinkingLevel == 'MEDIUM' && !hasFallbackFromMedium) {
            _modelsWithoutMediumThinking.add(modelName.toLowerCase());
            hasFallbackFromMedium = true;
            onLog?.call('⚠️ [$modelName] 不支援 thinkingLevel=MEDIUM，已記住並改用 LOW 重試一次。');
            continue; // 降級重試不消耗 maxRetries
          }
          if (sentThinkingLevel == 'MINIMAL' && !hasFallbackFromMinimal) {
            _modelsWithoutMinimalThinking.add(modelName.toLowerCase());
            hasFallbackFromMinimal = true;
            onLog?.call('⚠️ [$modelName] 不支援 thinkingLevel=MINIMAL，已記住並改用 LOW 重試一次。');
            continue; // 降級重試不消耗 maxRetries
          }
          if (sentThinkingLevel == 'LOW' && !hasFallbackFromLow) {
            _modelsWithoutThinkingConfig.add(modelName.toLowerCase());
            hasFallbackFromLow = true;
            onLog?.call('⚠️ [$modelName] 不支援 thinkingLevel=LOW，已記住並移除 thinkingConfig 重試一次。');
            continue; // 降級重試不消耗 maxRetries
          }
        }

        final int? statusCode = e is DioException ? e.response?.statusCode : null;
        final bool isServerError = statusCode == 503;
        final bool isRateLimit = statusCode == 429;
        final bool isNotFound = statusCode == 404;
        final bool isTimeout = _isTimeoutException(e);

        if (isNotFound) {
          onLog?.call('🚫 [$modelName] HTTP 404（端點不存在或已移除），30 天內跳過。');
          await RpdCacheService.markModelBlocked(apiKey, modelName);
          return (response: null, exhaustedOrBlocked: true);
        }

        if (isRateLimit && e is DioException) {
          final quotaType = _classifyQuotaError(e);

          if (quotaType == 'rpd_zero') {
            // RPD=0：該模型尚未開放，記錄最新嘗試時間，30 天後重試
            onLog?.call('🚫 [$modelName] RPD=0，此帳戶目前無法使用此模型，30 天內跳過。');
            await RpdCacheService.markModelBlocked(apiKey, modelName);
            return (response: null, exhaustedOrBlocked: true);
          }

          if (quotaType == 'rpd') {
            // 真正的 RPD 額滿：記入持久化 cache，3 小時冷卻
            onLog?.call('⚠️ [$modelName] RPD 每日額度耗盡，進入 3 小時冷卻期。');
            await RpdCacheService.recordRpd(apiKey, modelName);
            return (response: null, exhaustedOrBlocked: true);
          }

          // RPM 或 unknown：暫時性限流
          if (isTts) {
            // TTS 免費層僅 3 RPM，絕不因 RPM 429 寫入 5 分鐘降級
            retries++;
            if (retries >= maxRetries) {
              onLog?.call('❌ [$modelName] RPM 重試 $maxRetries 次失敗，切換備位模型。');
              break;
            }

            int baseDelayMs = 3000 * pow(2, retries - 1).toInt();
            if (baseDelayMs > 30000) baseDelayMs = 30000;
            int jitter = Random().nextInt(1000);
            int totalDelayMs = baseDelayMs + jitter;

            onLog?.call('⏳ [$modelName] RPM 限流，${totalDelayMs / 1000} 秒後重試 (第 $retries/$maxRetries 次)...');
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
            // 非 TTS：不重試，寫入 5 分鐘短期降級並換模型
            shouldPenalizeTransient = true;
            onLog?.call('⏭️ [$modelName] RPM 限流，暫時降級 5 分鐘並切換下一模型。');
            break;
          }
        }

        if (isServerError) {
          if (isTts) {
            retries++;
            if (retries >= maxRetries) {
              shouldPenalizeTransient = true;
              onLog?.call('❌ [$modelName] 503 重試 $maxRetries 次失敗，暫時降級 5 分鐘並切換備位模型。');
              break;
            }

            int baseDelayMs = 3000 * pow(2, retries - 1).toInt();
            if (baseDelayMs > 30000) baseDelayMs = 30000;
            int jitter = Random().nextInt(1000);
            int totalDelayMs = baseDelayMs + jitter;

            onLog?.call('⏳ [$modelName] 503 擁塞，${totalDelayMs / 1000} 秒後重試 (第 $retries/$maxRetries 次)...');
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
            shouldPenalizeTransient = true;
            onLog?.call('⏭️ [$modelName] 503 擁塞，暫時降級 5 分鐘並切換下一模型。');
            break;
          }
        }

        if (isTimeout) {
          shouldPenalizeTransient = true;
          onLog?.call('⏭️ [$modelName] 請求逾時 (${receiveTimeout.inSeconds}s)，暫時降級 5 分鐘並切換下一模型。');
          break;
        }

        // 其他錯誤（網路斷線等）
        onLog?.call('❌ [$modelName] 異常: $e');
        break;
      }
    }

    if (shouldPenalizeTransient) {
      _penalizeModel(modelName);
    }
    return (response: null, exhaustedOrBlocked: false);
  }

  static Future<Response> _executeWithKeyRotation({
    required QuotaTrack track,
    required List<String> topModels,
    Map<String, dynamic>? data,
    Map<String, dynamic> Function(String modelName)? dataBuilder,
    void Function(String)? onLog,
    int? maxRetriesOverride,
    String? preferredThinkingLevel,
    String? legacyFlashThinkingLevel,
  }) async {
    if (data == null && dataBuilder == null) {
      throw ArgumentError('Either data or dataBuilder must be provided.');
    }

    final bool isTts = track == QuotaTrack.tts;
    final String trackLabel = _trackLabel(track);
    final keys = await (debugKeysProvider != null
        ? debugKeysProvider!()
        : StorageService.getValidApiKeys());
    if (keys.isEmpty) throw Exception('API_KEYS_EMPTY');

    final baseUrl = getBaseUrl();
    final CancelToken? requestCancelToken = cancelToken;
    // 視覺模型遇卡頓應快速切換備援（20秒超時），TTS 語音合成保留較長等待（120秒）
    final receiveTimeout = isTts ? const Duration(seconds: 120) : const Duration(seconds: 20);
    final dio = debugDioFactory != null
        ? debugDioFactory!(onLog: onLog, receiveTimeout: receiveTimeout)
        : createDio(onLog: onLog, receiveTimeout: receiveTimeout);

    // 依軌道讀取獨立游標並正規化至 0..keys.length-1
    final int rawStartIndex = _getKeyIndex(track);
    final int startKeyIndex = ((rawStartIndex % keys.length) + keys.length) % keys.length;
    _setKeyIndex(track, startKeyIndex);

    // 穩定重排：將 5 分鐘降級期內模型移至隊尾（全掛時仍保留兜底）
    final List<String> orderedModels = _reorderByTransientPenalty(topModels);

    bool hadTransientFailure = false;

    for (int offset = 0; offset < keys.length; offset++) {
      final int currentKeyIndex = (startKeyIndex + offset) % keys.length;
      final apiKey = keys[currentKeyIndex];
      onLog?.call('🔄 [$trackLabel 系統] 正在使用 API Key ${currentKeyIndex + 1} / ${keys.length}');

      int exhaustedOrBlockedOnThisKey = 0; // 追蹤此 Key 回傳 RPD / RPD=0 / 404 的模型數量
      int availableModelCount = 0;         // 追蹤此 Key 有多少可用模型

      for (int i = 0; i < orderedModels.length; i++) {
        final modelName = orderedModels[i];

        // 檢查持久化冷卻（RPD 3 小時）
        if (RpdCacheService.isModelCoolingDown(apiKey, modelName)) {
          onLog?.call('⏭️ [$modelName] RPD 冷卻中 (3h)，跳過');
          continue;
        }

        // 檢查 RPD=0 / 404 冷卻（30 天）
        if (RpdCacheService.isModelBlocked(apiKey, modelName)) {
          onLog?.call('⏭️ [$modelName] 暫不開放或無效 (30天冷卻中)，跳過');
          continue;
        }

        availableModelCount++;

        final Map<String, dynamic> baseRequestData =
            dataBuilder != null ? dataBuilder(modelName) : data!;
        final int maxRetries = maxRetriesOverride ?? (isTts ? 5 : 1);

        final attempt = await _tryModelWithThinkingFallback(
          dio: dio,
          baseUrl: baseUrl,
          apiKey: apiKey,
          modelName: modelName,
          isTts: isTts,
          baseRequestData: baseRequestData,
          maxRetries: maxRetries,
          receiveTimeout: receiveTimeout,
          requestCancelToken: requestCancelToken,
          preferredThinkingLevel: preferredThinkingLevel,
          legacyFlashThinkingLevel: legacyFlashThinkingLevel,
          onLog: onLog,
        );

        if (attempt.response != null) {
          return attempt.response!;
        }
        if (attempt.exhaustedOrBlocked) {
          exhaustedOrBlockedOnThisKey++;
        }

        if (i < orderedModels.length - 1) {
          onLog?.call('🔄 嘗試使用備援模型 ${orderedModels[i + 1]}...');
        }
      }

      // 判定是否應該推進該軌 Key 游標：
      // 唯有所有可用模型皆已確認 RPD 額滿 / RPD=0 / 404 / 冷卻中，才判定此 Key 真正耗盡並推進游標
      final bool keyTrulyExhausted =
          availableModelCount == 0 || exhaustedOrBlockedOnThisKey >= availableModelCount;
      if (keyTrulyExhausted) {
        onLog?.call('⚠️ [$trackLabel 系統] API Key ${currentKeyIndex + 1} 可用模型額度耗盡，切換下一個 Key。');
        final int nextKeyIndex = (currentKeyIndex + 1) % keys.length;

        // 單執行緒條件更新（CAS）：僅當全域游標仍等於本次 Key 時才推進，防止平行請求倒退覆寫
        if (_getKeyIndex(track) == currentKeyIndex) {
          _setKeyIndex(track, nextKeyIndex);
        }

        if (offset < keys.length - 1) {
          onLog?.call('🔄 [$trackLabel 游標] 切換至 API Key ${nextKeyIndex + 1}');
        }
      } else if (exhaustedOrBlockedOnThisKey > 0) {
        // 混合情境（部分模型 RPD/RPD=0/404 ＋ 部分模型暫時性 503/RPM/逾時/斷網）：
        // 不推進全域游標，繼續嘗試下一把 Key 救援當次請求
        hadTransientFailure = true;
        onLog?.call('⚠️ [$trackLabel 系統] API Key ${currentKeyIndex + 1} 部分模型額滿且部分暫時不可用，不推進游標，嘗試下一把 Key 救援。');
      } else {
        // 所有模型皆為純暫時性失敗：視覺任務先退避 1500ms 對原始清單前 2 個可用模型救援 1 次
        if (!isTts) {
          final rescueCandidates = topModels
              .where((m) =>
                  !RpdCacheService.isModelCoolingDown(apiKey, m) &&
                  !RpdCacheService.isModelBlocked(apiKey, m))
              .take(2)
              .toList();

          if (rescueCandidates.isNotEmpty) {
            final delay = debugTransientRescueDelay;
            onLog?.call('⏳ [$trackLabel 系統] 暫時性錯誤，${delay.inMilliseconds}ms 後對前 ${rescueCandidates.length} 個可用模型進行單次救援...');
            if (delay > Duration.zero) {
              await Future.delayed(delay);
            }
            if (requestCancelToken?.isCancelled ?? false) {
              throw DioException(
                requestOptions: RequestOptions(path: '$baseUrl/models'),
                type: DioExceptionType.cancel,
              );
            }

            for (final rescueModel in rescueCandidates) {
              final Map<String, dynamic> rescueRequestData =
                  dataBuilder != null ? dataBuilder(rescueModel) : data!;
              final attempt = await _tryModelWithThinkingFallback(
                dio: dio,
                baseUrl: baseUrl,
                apiKey: apiKey,
                modelName: rescueModel,
                isTts: false,
                baseRequestData: rescueRequestData,
                maxRetries: 1,
                receiveTimeout: receiveTimeout,
                requestCancelToken: requestCancelToken,
                preferredThinkingLevel: preferredThinkingLevel,
                legacyFlashThinkingLevel: legacyFlashThinkingLevel,
                onLog: onLog,
              );
              if (attempt.response != null) {
                return attempt.response!;
              }
            }
          }
        }

        // 不推進 Key，直接 fail-fast 避免全球 503 時狂打 5 把 Key
        onLog?.call('❌ [$trackLabel 系統] API Key ${currentKeyIndex + 1} 所有模型暫時不可用 (RPM/503/逾時)。');
        throw Exception('ALL_MODELS_TEMPORARILY_UNAVAILABLE');
      }
    }

    if (!hadTransientFailure) {
      throw Exception('QUOTA_EXCEEDED');
    }
    throw Exception('ALL_MODELS_TEMPORARILY_UNAVAILABLE');
  }
}
