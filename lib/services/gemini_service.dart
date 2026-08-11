import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import 'storage_service.dart';
import 'model_selector_service.dart';

/// Gemini 服務層 (2026 最優化單次聚合架構 - Region-Level Purge 版)：
/// 1. 第一階段 OCR：使用 JSON Schema 與區域連坐法進行物理裁切
/// 2. 第二階段 TTS：純文字端點，摒棄 system_instruction 避免幻覺
class GeminiService {
  static const String _defaultBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  static String? _cachedModel;
  static CancelToken? _cancelToken;

  static String _getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : _defaultBaseUrl;
  }

  /// 動態查詢最新可用的 Flash 模型
  static Future<String> _discoverFlashModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedModel != null) return _cachedModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      final bestModel = ModelSelectorService.selectBestModel(models, isOcr: true, onLog: onLog);
      _cachedModel = bestModel;
      return bestModel;
    } on DioException catch (e) {
      throw Exception('無法取得模型列表: ${e.message}\n${e.response?.data ?? ""}');
    } catch (e) {
      throw Exception('讀取模型時發生未知的錯誤: $e');
    }
  }

  static String? _cachedTtsModel;
  
  /// 動態查詢最新的 TTS 模型
  static Future<String> _discoverTTSModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      final bestModel = ModelSelectorService.selectBestModel(models, isOcr: false, onLog: onLog);
      _cachedTtsModel = bestModel;
      return bestModel;
    } catch (e) {
      return await _discoverFlashModel(apiKey, onLog: onLog);
    }
  }

  /// 階段一：視覺 OCR (Block Isolation 獨立區塊隔離)
  static Future<Map<String, dynamic>> extractTextFromImage({
    required String apiKey,
    required String base64Jpeg,
    void Function(String)? onLog,
  }) async {
    final modelName = await _discoverFlashModel(apiKey, onLog: onLog);
    final baseUrl = _getBaseUrl();
    final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
    _cancelToken = CancelToken();
    final dio = Dio();
    
    final userPrompt = StorageService.getPrompt();
    final systemInstruction = '''
You are an expert document analyst and reading assistant.
1. Extract ONLY the text present in the image. Do not summarize, interpret, or add commentary.
2. No Hallucination: Do not guess, complete, or fix any words from illustrations.
3. Layout Understanding: Extract text in logical reading order. If a sentence is cut across pages or columns, automatically concatenate it into a single logical sentence in your output.
4. If there is no text at all, say exactly: "沒有找到文字喔"

Additional user instructions: $userPrompt
''';

    try {
      final response = await dio.post(
        url.toString(),
        cancelToken: _cancelToken,
        options: Options(headers: {'Content-Type': 'application/json'}),
        data: jsonEncode({
          "system_instruction": {
            "parts": [{"text": systemInstruction}]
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
                {"text": "請解析圖片，並依照 schema 回傳結構化資料。"}
              ]
            }
          ],
          "generationConfig": {
            "temperature": 0.1,
            "responseMimeType": "application/json",
            "responseSchema": {
              "type": "ARRAY",
              "items": {
                "type": "OBJECT",
                "properties": {
                  "block_type": {
                    "type": "STRING",
                    "enum": ["FULL_PAGE", "PARAGRAPH", "COLUMN", "TITLE"]
                  },
                  "metadata_text": {
                    "type": "STRING"
                  },
                  "story_lines": {
                    "type": "ARRAY",
                    "items": { "type": "STRING" }
                  }
                },
                "required": ["block_type", "story_lines"]
              }
            }
          }
        }),
      );

      final text = response.data['candidates'][0]['content']['parts'][0]['text'];
      final List<dynamic> blocks = jsonDecode(text);
      
      if (blocks.isEmpty) {
        return {'isBook': false, 'text': ''};
      }

      List<Map<String, dynamic>> finalBlocks = [];
      for (var block in blocks) {
        final lines = block['story_lines'] as List<dynamic>?;
        if (lines != null && lines.isNotEmpty) {
          finalBlocks.add({
            'text': lines.join(""),
            'isTitle': block['block_type'] == 'TITLE'
          });
        }
      }

      return {
        'isBook': true,
        'blocks': finalBlocks,
      };

    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw Exception('請求已取消');
      }
      throw Exception('網路請求錯誤: ${e.message}');
    } catch (e) {
      throw Exception('與 Gemini 通訊失敗: $e');
    }
  }

  /// 階段二：TTS 語音生成
  static Future<void> generateAudioFromText({
    required String apiKey,
    required String text,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    void Function(String)? onLog,
  }) async {
    if (text.isEmpty || text == '沒有找到文字喔') return;

    final modelName = await _discoverTTSModel(apiKey, onLog: onLog);
    final baseUrl = _getBaseUrl();
    final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
    
    final userPrompt = StorageService.getPrompt();
    final requestPayload = {
      "contents": [
        {
          "role": "user",
          "parts": [{"text": "請遵守以下客製化要求（過濾不宜內容、使用特定口音等）：$userPrompt\n\n要朗讀的文字如下：\n$text"}]
        }
      ],
      "generationConfig": {
        "responseModalities": ["AUDIO"],
        "speechConfig": {
          "voiceConfig": {
            "prebuiltVoiceConfig": {
              "voiceName": "Aoede" 
            }
          }
        }
      }
    };

    try {
      print("[GeminiService] 🚀 發送 Gemini TTS 請求: $url");
      final response = await http.post(
        url,
        headers: {"Content-Type": "application/json"},
        body: jsonEncode(requestPayload),
      );

      print("[GeminiService] 📥 收到 Gemini API 回應 (HTTP ${response.statusCode})");
      
      if (response.statusCode != 200) {
        throw Exception("HTTP 錯誤 ${response.statusCode}: ${response.body}");
      }

      final jsonResponse = jsonDecode(response.body);
      
      if (jsonResponse['candidates'] == null || jsonResponse['candidates'].isEmpty) {
        throw Exception("異常: 回傳的 candidates 為空。原始 JSON: ${response.body}");
      }

      final parts = jsonResponse['candidates'][0]['content']['parts'];
      if (parts == null || parts.isEmpty) {
        throw Exception("異常: 回傳的 parts 為空。原始 JSON: ${response.body}");
      }

      final part = parts[0];

      if (part.containsKey('text')) {
        print("[GeminiService] ❌ 模型拒絕生成語音 (靜默降級)！回傳文字: ${part['text']}");
        throw Exception("Gemini 拒絕生成語音，回傳文字: ${part['text']}");
      }

      if (!part.containsKey('inlineData') || !part['inlineData'].containsKey('data')) {
        throw Exception("資料結構錯誤: 沒有 inlineData。");
      }

      final mime = part['inlineData']['mimeType'] as String;
      final String base64Audio = part['inlineData']['data'];
      final audioBytes = base64Decode(base64Audio);
      
      onAudioReceived(audioBytes, mime);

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
