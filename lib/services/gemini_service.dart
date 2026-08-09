import 'package:dio/dio.dart';
import 'storage_service.dart';

class GeminiService {
  static const String _defaultUrl = 'https://generativelanguage.googleapis.com/v1beta/models/';

  static Future<String> readImageAndGetText(String base64Image) async {
    final apiKey = await StorageService.getApiKey();
    if (apiKey == null || apiKey.isEmpty) return '錯誤：未設定 API Key';

    String baseUrl = StorageService.getBaseUrl();
    if (baseUrl.isEmpty) baseUrl = _defaultUrl;

    // v0.3 使用 Gemini 1.5 Flash 
    final endpoint = '$baseUrl/gemini-1.5-flash:generateContent?key=$apiKey';

    final dio = Dio();
    
    // 【雙層 Prompt 架構】：固定嚴格 OCR 指令消除幻覺 + 使用者自訂指令
    const strictOcrPrompt = "You are a strict OCR reader. Your sole task is to transcribe the text from the provided image and read it out loud exactly as it is.\nConstraints:\n1. Extract and read ONLY the text present in the image. Do not summarize, interpret, or add commentary.\n2. No Hallucination: Do not attempt to guess, complete, or fix words.\n3. No Preamble or Postscript: Start directly with the extracted text. Do NOT include phrases like 'Here is the text', 'Sure!', or any conversational filler.\n4. If there is no text at all, output exactly the phrase: [NO_TEXT_FOUND].";
    
    final userPrompt = StorageService.getPrompt();
    final combinedPrompt = "$strictOcrPrompt\n\nUser Instructions: $userPrompt";

    try {
      final response = await dio.post(
        endpoint,
        options: Options(headers: {'Content-Type': 'application/json'}),
        data: {
          "contents": [
            {
              "parts": [
                {"text": combinedPrompt},
                {"inlineData": {"mimeType": "image/jpeg", "data": base64Image}}
              ]
            }
          ]
        }
      );

      final text = response.data['candidates'][0]['content']['parts'][0]['text'];
      if (text.trim() == '[NO_TEXT_FOUND]') {
        return '沒有找到文字喔'; // 友善的錯誤語音回饋
      }
      return text;
    } catch (e) {
      return '辨識發生錯誤，請稍後再試。';
    }
  }
}
