import 'dart:math';
import 'package:dio/dio.dart';
import '../storage_service.dart';
import '../model_selector_service.dart';

class GeminiApiClient {
  static const String defaultBaseUrl = 'https://generativelanguage.googleapis.com/v1beta';

  static List<String>? _cachedSpeedModel;
  static List<String>? _cachedLayoutModel;
  static List<String>? _cachedTtsModel;
  static CancelToken? cancelToken;
  
  static int _ocrKeyIndex = 0;
  static int _ttsKeyIndex = 0;
  static Map<String, DateTime> _exhaustedModelsCooldown = {};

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
  
  static void resetKeyIndices() {
    _ocrKeyIndex = 0;
    _ttsKeyIndex = 0;
  }

  static Dio createDio({void Function(String)? onLog}) {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 120),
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
              onLog('🔎 [SYS_CONFIG] Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');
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
                onLog('✅ [META_USAGE] HTTP 200 | InTokens: ${usage["promptTokenCount"]}, OutTokens: ${usage["candidatesTokenCount"]}');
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

  static Future<List<dynamic>> _fetchModelsList({void Function(String)? onLog}) async {
    final keys = await StorageService.getValidApiKeys();
    if (keys.isEmpty) throw Exception('API Key is missing');
    final apiKey = keys.first;
    
    try {
      final dio = createDio(onLog: onLog);
      final baseUrl = getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      return (resp.data['models'] as List<dynamic>?) ?? [];
    } catch (e) {
      throw Exception('Failed to fetch models: $e');
    }
  }

  static Future<List<String>> discoverSpeedModel({void Function(String)? onLog}) async {
    if (_cachedSpeedModel != null) return _cachedSpeedModel!;
    final keys = await StorageService.getValidApiKeys();
    final models = await _fetchModelsList(onLog: onLog);
    _cachedSpeedModel = ModelSelectorService.selectSpeedModel(models, validKeyCount: keys.length, onLog: onLog);
    return _cachedSpeedModel!;
  }

  static Future<List<String>> discoverLayoutModel({void Function(String)? onLog}) async {
    if (_cachedLayoutModel != null) return _cachedLayoutModel!;
    final keys = await StorageService.getValidApiKeys();
    final models = await _fetchModelsList(onLog: onLog);
    _cachedLayoutModel = ModelSelectorService.selectLayoutModel(models, validKeyCount: keys.length, onLog: onLog);
    return _cachedLayoutModel!;
  }

  static Future<List<String>> discoverTTSModel({void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;
    try {
      final models = await _fetchModelsList(onLog: onLog);
      models.add({"name": "models/gemini-3.1-flash-tts-preview", "supportedGenerationMethods": ["generateContent"]});
      models.add({"name": "models/gemini-2.5-flash-tts", "supportedGenerationMethods": ["generateContent"]});
      _cachedTtsModel = ModelSelectorService.selectTtsModel(models, onLog: onLog);
    } catch (e) {
      _cachedTtsModel = ['gemini-3.1-flash-tts-preview', 'gemini-2.5-flash-tts'];
    }
    return _cachedTtsModel!;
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
    final dio = createDio(onLog: onLog);

    // 依據是 OCR 還是 TTS，決定使用哪一套游標
    int currentKeyIndex = isTts ? _ttsKeyIndex : _ocrKeyIndex;

    while (currentKeyIndex < keys.length) {
      final apiKey = keys[currentKeyIndex];
      onLog?.call('🔄 [${isTts ? 'TTS' : 'OCR'} 系統] 正在使用 API Key ${currentKeyIndex + 1} / ${keys.length}');

      for (int i = 0; i < topModels.length; i++) {
        final modelName = topModels[i];
        final String cooldownKey = '$apiKey:$modelName';
        
        final cooldownUntil = _exhaustedModelsCooldown[cooldownKey];
        if (cooldownUntil != null && DateTime.now().isBefore(cooldownUntil)) {
          onLog?.call('⏭️ [$modelName] 處於冷卻期 (至 ${cooldownUntil.hour}:${cooldownUntil.minute.toString().padLeft(2, '0')})，直接跳過');
          continue;
        }

        final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
        
        // Handle Gemini 3.7+ breaking changes (remove parameters)
        Map<String, dynamic> requestData = data;
        double? version;
        final match = RegExp(r'gemini-(\d+\.\d+)').firstMatch(modelName);
        if (match != null) {
          version = double.tryParse(match.group(1)!);
        } else if (modelName.contains('gemini-4')) {
          version = 4.0;
        }

        if (version != null && version >= 3.7) {
          if (data.containsKey('generationConfig')) {
            requestData = Map<String, dynamic>.from(data);
            Map<String, dynamic> oldConfig = Map<String, dynamic>.from(data['generationConfig']);
            Map<String, dynamic> cleanConfig = {};
            
            if (oldConfig.containsKey('responseMimeType')) {
              cleanConfig['responseMimeType'] = oldConfig['responseMimeType'];
            }
            if (oldConfig.containsKey('responseSchema')) {
              cleanConfig['responseSchema'] = oldConfig['responseSchema'];
            }
            
            requestData['generationConfig'] = cleanConfig;
          }
        }
        
        int retries = 0;
        int maxRetries = maxRetriesOverride ?? (modelName.contains('tts') ? 5 : 3);
        while (retries < maxRetries) {
          try {
            return await dio.post(url.toString(), cancelToken: cancelToken, data: requestData);
          } catch (e) {
            final isServerError = e.toString().contains('503');
            final isRateLimit = e.toString().contains('429');
            
            String errMsg = '';
            if (e is DioException && e.response?.data != null) {
              try {
                if (e.response!.data is Map) {
                  final errData = e.response!.data['error'] ?? {};
                  errMsg = '${errData['message']} ${errData['details'] ?? ''}'.toLowerCase();
                }
              } catch (_) {}
            }
            
            if (isRateLimit || isServerError) {
              bool isRpdLimit = errMsg.contains('perday') || errMsg.contains('resource has been exhausted') || errMsg.contains('check quota');
              
              if (isRpdLimit) {
                onLog?.call('⚠️ [$modelName] 已達 429 (每日額度耗盡)。進入 60 分鐘冷卻期並切換備位模型。');
                _exhaustedModelsCooldown[cooldownKey] = DateTime.now().add(const Duration(minutes: 60));
                break; // True exhaustion: Break to fallback
              }
              
              // False exhaustion (RPM/503): Aggressive Exponential Backoff with Jitter
              retries++;
              if (retries >= maxRetries) {
                onLog?.call('❌ [$modelName] 假性耗盡重試 $maxRetries 次失敗，放棄並切換備位模型。');
                break; // 盡了全力還是失敗，只好換模型
              }
              
              int baseDelayMs;
              if (modelName.contains('lite')) {
                 // Lite (15 RPM): Faster retries. 1s, 2s, 4s, 8s, 16s
                 baseDelayMs = 1000 * pow(2, retries - 1).toInt();
              } else {
                 // Flash/TTS (3-5 RPM): Slower retries. 3s, 6s, 12s, 24s, 30s
                 baseDelayMs = 3000 * pow(2, retries - 1).toInt();
              }
              
              // Cap at 30 seconds
              if (baseDelayMs > 30000) baseDelayMs = 30000;
              
              // Add Jitter (0 to 1000 ms)
              int jitter = Random().nextInt(1000);
              int totalDelayMs = baseDelayMs + jitter;
              
              onLog?.call('⏳ [$modelName] 遇到假性額度耗盡/擁塞 (${isServerError ? '503' : '429'})。為保護兒童閱讀體驗，啟動 Jitter 指數重試 (${totalDelayMs/1000} 秒後，第 $retries/$maxRetries 次)...');
              
              await Future.delayed(Duration(milliseconds: totalDelayMs));
              continue; // 繼續 Retry
            }
            
            onLog?.call('❌ [$modelName] 異常: $e');
            break;
          }
        }
        
        
        if (i < topModels.length - 1) {
          onLog?.call('🔄 嘗試使用備援模型 ${topModels[i + 1]}...');
        }
      }
      
      // 這個 API Key 的所有模型都耗盡了（多半是全部 429）
      onLog?.call('⚠️ [${isTts ? 'TTS' : 'OCR'} 系統] API Key ${currentKeyIndex + 1} 所有模型額度皆耗盡！');
      currentKeyIndex++;
      
      // 更新全域狀態
      if (isTts) {
        _ttsKeyIndex = currentKeyIndex;
      } else {
        _ocrKeyIndex = currentKeyIndex;
      }
      
      if (currentKeyIndex < keys.length) {
        onLog?.call('🔄 [${isTts ? 'TTS' : 'OCR'} 游標] 切換至 API Key ${currentKeyIndex + 1}');
      }
    }

    throw Exception('QUOTA_EXCEEDED');
  }
}
