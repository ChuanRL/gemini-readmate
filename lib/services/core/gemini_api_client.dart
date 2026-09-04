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
  }) async {
    return _executeWithKeyRotation(
      topModels: topModels,
      data: data,
      isTts: false,
      onLog: onLog,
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
        
        // Handle Gemini 3.8 Flash breaking changes (remove parameters)
        Map<String, dynamic> requestData = data;
        if (modelName.contains('gemini-3.8') || modelName.contains('gemini-4')) {
          if (data.containsKey('generationConfig')) {
            requestData = Map<String, dynamic>.from(data);
            Map<String, dynamic> genConfig = Map<String, dynamic>.from(data['generationConfig']);
            genConfig.remove('temperature');
            genConfig.remove('top_p');
            genConfig.remove('top_k');
            genConfig.remove('thinking_budget');
            requestData['generationConfig'] = genConfig;
          }
        }
        
        int retries = 0;
        while (retries < 3) {
          try {
            return await dio.post(url.toString(), cancelToken: cancelToken, data: requestData);
          } catch (e) {
            final isServerError = e.toString().contains('503');
            final isRateLimit = e.toString().contains('429');
            
            if (isRateLimit && retries == 2) {
              onLog?.call('⚠️ [$modelName] 已達 429。進入 60 分鐘冷卻期。');
              _exhaustedModelsCooldown[cooldownKey] = DateTime.now().add(const Duration(minutes: 60));
              break; 
            }

            if ((isServerError || isRateLimit) && retries < 2) {
              onLog?.call('⏳ [$modelName] 遇到 ${isServerError ? '503' : '429'}，等待 4 秒後重試 (${retries + 1}/3)...');
              await Future.delayed(const Duration(seconds: 4));
              retries++;
              continue;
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
