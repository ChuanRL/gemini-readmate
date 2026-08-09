import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:gemini_live/gemini_live.dart';
import 'storage_service.dart';

/// Gemini 服務層：
/// 1. 動態取得最新 Flash Live 模型
/// 2. 透過 Live API (WebSocket) 傳送圖片並接收語音串流
class GeminiService {
  static const String _defaultBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  static GoogleGenAI? _genAI;
  static LiveSession? _session;
  static String? _cachedModel;

  /// 隱藏的固定 Prompt（PRD 2.3 規定的嚴格 OCR 規範）
  static const String _strictOcrPrompt =
      'You are a strict reading assistant. When you receive an image of a book page, '
      'do the following:\n'
      '1. Extract ONLY the text present in the image. Do not summarize, interpret, or add commentary.\n'
      '2. No Hallucination: Do not guess, complete, or fix any words.\n'
      '3. Read the extracted text aloud in a warm, expressive, child-friendly voice.\n'
      '4. No Preamble or Postscript: Start reading immediately. Do NOT include phrases '
      'like "Here is the text", "Sure!", or any conversational filler.\n'
      '5. If there is no text at all, say exactly: "沒有找到文字喔"';

  /// 取得 API 根路徑
  static String _getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : _defaultBaseUrl;
  }

  /// 動態查詢最新可用的 Flash Live 模型
  /// 呼叫 GET /v1beta/models?key=xxx，過濾出包含 'flash' 和 'live' 的最新模型
  static Future<String> _discoverLiveModel(String apiKey) async {
    if (_cachedModel != null) return _cachedModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      // 篩選同時包含 'flash' 和 'live' 的模型名稱
      final liveFlashModels = models
          .map((m) => m['name'] as String)
          .where((name) {
            final lower = name.toLowerCase();
            return lower.contains('flash') && lower.contains('live');
          })
          .toList();

      if (liveFlashModels.isNotEmpty) {
        // 取最後一個（通常是最新的）
        _cachedModel = liveFlashModels.last.replaceFirst('models/', '');
        return _cachedModel!;
      }
    } catch (_) {
      // 網路錯誤時使用預設
    }

    // Fallback：使用目前已知最新的 Live Flash 模型
    _cachedModel = 'gemini-3.1-flash-live-preview';
    return _cachedModel!;
  }

  /// 建立 Live API 連線
  static Future<void> connect({
    required String apiKey,
    required void Function(Uint8List audioChunk) onAudioChunk,
    required void Function(String text) onText,
    required void Function() onTurnComplete,
    required void Function(String error) onError,
  }) async {
    final modelName = await _discoverLiveModel(apiKey);
    _genAI = GoogleGenAI(apiKey: apiKey);

    // 組合固定 Prompt + 使用者個性化 Prompt
    final userPrompt = StorageService.getPrompt();
    final systemInstruction = '$_strictOcrPrompt\n\nAdditional user instructions: $userPrompt';

    _session = await _genAI!.live.connect(
      LiveConnectParameters(
        model: modelName,
        config: GenerationConfig(
          responseModalities: [Modality.AUDIO],
        ),
        systemInstruction: Content(
          role: 'user',
          parts: [Part(text: systemInstruction)],
        ),
        callbacks: LiveCallbacks(
          onOpen: () => print('[GeminiService] ✅ Live API connected to $modelName'),
          onMessage: (LiveServerMessage message) {
            // 處理音訊片段
            if (message.data != null) {
              final audioBytes = base64Decode(message.data!);
              onAudioChunk(audioBytes);
            }
            // 處理文字回應
            if (message.text != null) {
              onText(message.text!);
            }
            // 回合結束
            if (message.serverContent?.turnComplete ?? false) {
              onTurnComplete();
            }
          },
          onError: (e, s) => onError('連線錯誤：$e'),
          onClose: (code, reason) => print('[GeminiService] 🚪 Connection closed: $reason'),
        ),
      ),
    );
  }

  /// 傳送圖片給 Gemini（Base64 JPEG）
  static void sendImage(String base64Jpeg) {
    _session?.sendRealtimeInput(
      video: Blob(mimeType: 'image/jpeg', data: base64Jpeg),
    );
    // 傳完圖片後，發送文字指令觸發朗讀
    _session?.sendText('請朗讀這張圖片中的所有文字。');
  }

  /// 中斷連線
  static void disconnect() {
    _session?.close();
    _session = null;
    _genAI = null;
    _cachedModel = null;
  }

  /// 是否已連線
  static bool get isConnected => _session != null;
}
