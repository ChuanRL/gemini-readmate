import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'storage_service.dart';

/// Gemini 服務層：
/// 1. 動態取得最新 Flash 模型（不限定 live）
/// 2. 透過 REST API (generateContent) 傳送圖片，並要求 AUDIO 回應
class GeminiService {
  static const String _defaultBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  static String? _cachedModel;
  static CancelToken? _cancelToken;

  /// 結構化 Prompt：針對繁體中文直書(右至左)與跨頁殘缺頁面優化
  static const String _strictOcrPrompt =
      'You are a reading assistant for children reading a Traditional Chinese book.\n'
      'CRITICAL RULES for Vertical Text Layout (直書):\n'
      '1. The text is written vertically and read from RIGHT to LEFT. You must transcribe the columns strictly in this right-to-left order.\n'
      '2. Identify the PRIMARY, fully-visible page. Extract and read ONLY the complete text from this PRIMARY page.\n'
      '3. IGNORE any partial edge fragments or single columns from an adjacent page (e.g. if the left edge shows cut-off words, ignore them entirely).\n'
      '4. If it\'s a 2-page spread, read the right page first, then the left page.\n'
      '5. Output ONLY the extracted text. No hallucination, guessing, preamble, or postscript.\n'
      '6. If no text is found, say: "沒有找到文字喔"';

  static String _getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : _defaultBaseUrl;
  }

  /// 動態查詢最新可用的 Flash 模型 (排除 live, tts, omni 限制，找出純 flash 最高版本)
  static Future<String> _discoverFlashModel(String apiKey) async {
    if (_cachedModel != null) return _cachedModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      // 篩選包含 'flash' 的模型名稱，並排除特定的變體以確保是標準版且有免費額度
      final flashModels = models
          .map((m) => m['name'] as String)
          .where((name) {
            final lower = name.toLowerCase();
            return lower.contains('flash') && 
                   !lower.contains('live') && 
                   !lower.contains('tts') && 
                   !lower.contains('omni'); // omni 免費額度為 0，必須排除
          })
          .toList();

      if (flashModels.isNotEmpty) {
        // 簡單排序以取得最高版本，例如 gemini-3.6-flash
        flashModels.sort((a, b) => a.compareTo(b));
        _cachedModel = flashModels.last.replaceFirst('models/', '');
        print('[GeminiService] 選擇的 Flash 模型: $_cachedModel');
        return _cachedModel!;
      } else {
        throw Exception('在您的 API Key 權限中找不到可用的 Flash 模型。');
      }
    } on DioException catch (e) {
      throw Exception('無法取得模型列表: ${e.message}\n${e.response?.data ?? ""}');
    } catch (e) {
      throw Exception('讀取模型時發生未知的錯誤: $e');
    }
  }

  /// 階段一：視覺 OCR (僅萃取文字)
  static Future<String> extractTextFromImage({
    required String apiKey,
    required String base64Jpeg,
  }) async {
    final modelName = await _discoverFlashModel(apiKey);
    final baseUrl = _getBaseUrl();
    final url = '$baseUrl/models/$modelName:generateContent?key=$apiKey';

    _cancelToken = CancelToken();
    final dio = Dio();
    
    try {
      final response = await dio.post(
        url,
        cancelToken: _cancelToken,
        data: {
          "system_instruction": {
            "parts": [
              {"text": _strictOcrPrompt}
            ]
          },
          "contents": [
            {
              "role": "user",
              "parts": [
                {
                  "inlineData": {
                    "mimeType": "image/jpeg",
                    "data": base64Jpeg
                  }
                },
                {
                  "text": "請辨識這張圖片中的文字。"
                }
              ]
            }
          ]
        },
      );

      final candidates = response.data['candidates'] as List<dynamic>?;
      if (candidates != null && candidates.isNotEmpty) {
        final parts = candidates[0]['content']['parts'] as List<dynamic>?;
        if (parts != null) {
          for (var part in parts) {
            if (part['text'] != null) {
              return part['text'] as String;
            }
          }
        }
      }
      return '沒有找到文字喔';
    } on DioException catch (e) {
      String errMsg = '網路請求錯誤: ${e.message}';
      if (e.response != null) {
        errMsg += '\n伺服器回應內容: ${e.response!.data}';
      }
      throw Exception(errMsg);
    } catch (e) {
      throw Exception('未知錯誤: $e');
    }
  }

  /// 階段二：TTS 語音生成 (帶入使用者自訂的 Prompt 控制語音)
  static Future<void> generateAudioFromText({
    required String apiKey,
    required String text,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
  }) async {
    if (text.isEmpty || text == '沒有找到文字喔') return;

    final modelName = await _discoverFlashModel(apiKey);
    final baseUrl = _getBaseUrl();
    final url = '$baseUrl/models/$modelName:generateContent?key=$apiKey';
    
    final userPrompt = StorageService.getPrompt();
    final ttsCommand = '[請將以下文字轉換為語音，不要加入任何前後廢話]';

    _cancelToken = CancelToken();
    final dio = Dio();

    try {
      final response = await dio.post(
        url,
        cancelToken: _cancelToken,
        data: {
          "system_instruction": {
            "parts": [
              {"text": userPrompt}
            ]
          },
          "contents": [
            {
              "role": "user",
              "parts": [
                {
                  "text": "$ttsCommand\n\n$text"
                }
              ]
            }
          ],
          "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
              "voiceConfig": {
                "prebuiltVoiceConfig": {
                  "voiceName": "Puck"
                }
              }
            }
          }
        },
      );

      final candidates = response.data['candidates'] as List<dynamic>?;
      if (candidates != null && candidates.isNotEmpty) {
        final parts = candidates[0]['content']['parts'] as List<dynamic>?;
        if (parts != null) {
          for (var part in parts) {
            if (part['inlineData'] != null) {
              final mime = part['inlineData']['mimeType'] as String;
              if (mime.startsWith('audio/')) {
                final base64Audio = part['inlineData']['data'] as String;
                final audioBytes = base64Decode(base64Audio);
                onAudioReceived(audioBytes, mime);
              }
            }
          }
        }
      }
    } on DioException catch (e) {
      String errMsg = '語音生成錯誤: ${e.message}';
      if (e.response != null) {
        errMsg += '\n伺服器回應內容: ${e.response!.data}';
      }
      throw Exception(errMsg);
    } catch (e) {
      throw Exception('語音生成發生錯誤: $e');
    }
  }

  /// 中斷進行中的請求
  static void cancelRequest() {
    _cancelToken?.cancel('使用者取消');
    _cancelToken = null;
  }
}
