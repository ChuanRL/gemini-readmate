import 'package:dio/dio.dart';
import '../storage_service.dart';
import '../model_selector_service.dart';

class GeminiApiClient {
  static const String defaultBaseUrl = 'https://generativelanguage.googleapis.com/v1beta';

  static List<String>? _cachedModel;
  static List<String>? _cachedTtsModel;
  static List<String>? _cachedLayoutModel;
  static CancelToken? cancelToken;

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
              onLog('🛠️ [SYS_CONFIG] Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');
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
                onLog('📊 [META_USAGE] HTTP 200 | InTokens: ${usage["promptTokenCount"]}, OutTokens: ${usage["candidatesTokenCount"]}');
              }
            } catch (e) {}
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          if (e.requestOptions.path.contains(':generateContent') && onLog != null) {
            onLog('🚨 [API_ERROR] HTTP ${e.response?.statusCode}: ${e.message}');
          }
          return handler.next(e);
        },
      ),
    );
    return dio;
  }

  static Future<bool> validateApiKey(String apiKey, {void Function(String)? onLog}) async {
    try {
      final dio = createDio(onLog: null);
      final baseUrl = getBaseUrl();
      final response = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      return response.statusCode == 200 && response.data['models'] != null;
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 400) {
        onLog?.call('🚨 API Key 格式錯誤或已被撤銷');
      }
      return false;
    }
  }

  static Future<List<String>> discoverFlashModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedModel != null) {
      onLog?.call('🔍 [Cache] 沿用 OCR 模型: ${_cachedModel!.first}');
      return _cachedModel!;
    }
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (${i+1}/3)...');
      isValid = await validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = createDio(onLog: onLog);
      final baseUrl = getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: true, onLog: onLog);
      _cachedModel = bestModels;
      return bestModels;
    } catch (e) {
      throw Exception('無法取得模型: $e');
    }
  }

  static Future<List<String>> discoverLayoutModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedLayoutModel != null) {
      onLog?.call('🔍 [Cache] 沿用 Layout 模型: ${_cachedLayoutModel!.first}');
      return _cachedLayoutModel!;
    }

    try {
      final dio = createDio(onLog: onLog);
      final baseUrl = getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectLayoutModel(models, onLog: onLog);
      _cachedLayoutModel = bestModels;
      return bestModels;
    } catch (e) {
      throw Exception('無法取得 Layout 模型: $e');
    }
  }

  static Future<List<String>> discoverTTSModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) {
      onLog?.call('🔍 [Cache] 沿用 TTS 模型: ${_cachedTtsModel!.first}');
      return _cachedTtsModel!;
    }
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (TTS) (${i+1}/3)...');
      isValid = await validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與 TTS 模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = createDio(onLog: onLog);
      final baseUrl = getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      
      // 將專案指定的 TTS 模型注入清單中參與評分 (防範 API 未公開預覽版)
      models.add({"name": "models/gemini-3.1-flash-tts-preview", "supportedGenerationMethods": ["generateContent"]});
      models.add({"name": "models/gemini-2.5-flash-tts", "supportedGenerationMethods": ["generateContent"]});
      
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: false, onLog: onLog);
      _cachedTtsModel = bestModels;
      return bestModels;
    } catch (e) {
      final fallback = ['gemini-3.1-flash-tts-preview', 'gemini-2.5-flash-tts'];
      onLog?.call('⚠️ 模型清單獲取異常 ($e)，啟用安全備援: $fallback');
      _cachedTtsModel = fallback;
      return fallback;
    }
  }

  static Future<Response> executeWithFallback({
    required Dio dio,
    required List<String> topModels,
    required String apiKey,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
  }) async {
    final baseUrl = getBaseUrl();
    for (int i = 0; i < topModels.length; i++) {
      final modelName = topModels[i];
      final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
      
      int retries = 0;
      while (retries < 3) {
        try {
          return await dio.post(url.toString(), cancelToken: cancelToken, data: data);
        } catch (e) {
          final isServerError = e.toString().contains('503');
          final isRateLimit = e.toString().contains('429');
          if ((isServerError || isRateLimit) && retries < 2) {
            onLog?.call('⚠️ 模型 $modelName 遭遇 ${isServerError ? '503 Server Error' : '429 Rate Limit'}，等待 4 秒後重試 (第 ${retries + 1} 次)...');
            await Future.delayed(const Duration(seconds: 4));
            retries++;
            continue;
          }
          onLog?.call('⚠️ 核心模型 $modelName 失敗 (嘗試 $retries 次): $e');
          break;
        }
      }
      if (i < topModels.length - 1) {
        onLog?.call('🔄 自動降級切換至備援模型 ${topModels[i + 1]}...');
      }
    }
    throw Exception('所有可用模型皆無法完成請求');
  }
}
