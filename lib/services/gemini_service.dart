import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import 'storage_service.dart';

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

  /// 動態查詢最新可用的 Flash 模型 (排除 live, tts, omni 限制，找出純 flash 最高版本供 OCR 使用)
  static Future<String> _discoverFlashModel(String apiKey) async {
    if (_cachedModel != null) return _cachedModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      final flashModels = models
          .map((m) => m['name'] as String)
          .where((name) {
            final lower = name.toLowerCase();
            return lower.contains('flash') && 
                   !lower.contains('live') && 
                   !lower.contains('tts') && 
                   !lower.contains('omni');
          })
          .toList();

      if (flashModels.isNotEmpty) {
        flashModels.sort((a, b) => a.compareTo(b));
        _cachedModel = flashModels.last.replaceFirst('models/', '');
        print('[GeminiService] 選擇的 OCR Flash 模型: $_cachedModel');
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

  static String? _cachedTtsModel;
  
  /// 動態查詢最新的 TTS 模型
  static Future<String> _discoverTTSModel(String apiKey) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;

    try {
      final dio = Dio();
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];

      final ttsModels = models
          .map((m) => m['name'] as String)
          .where((name) {
            final lower = name.toLowerCase();
            return lower.contains('tts') && lower.contains('flash');
          })
          .toList();

      if (ttsModels.isNotEmpty) {
        ttsModels.sort((a, b) => a.compareTo(b));
        _cachedTtsModel = ttsModels.last.replaceFirst('models/', '');
        print('[GeminiService] 選擇的 TTS 模型: $_cachedTtsModel');
        return _cachedTtsModel!;
      } else {
        // Fallback if no specific tts model is found (e.g. some early access accounts)
        return await _discoverFlashModel(apiKey);
      }
    } catch (e) {
      return await _discoverFlashModel(apiKey);
    }
  }

  /// 階段一：視覺 OCR (Block Isolation 獨立區塊隔離)
  static Future<Map<String, dynamic>> extractTextFromImage({
    required String apiKey,
    required String base64Jpeg,
  }) async {
    final modelName = await _discoverFlashModel(apiKey);
    final baseUrl = _getBaseUrl();
    final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
    _cancelToken = CancelToken();
    final dio = Dio();
    
    // 依據 2026 最優化 System Instruction (僅保留視覺解析職責)
    final systemInstruction = "你是一位專為閱讀障礙與幼童設計的視覺 OCR 專家。\n"
        "請將畫面切分為不同的『獨立文字區塊』（可能是完整的一頁、一個專欄、或一個獨立段落）。\n"
        "若畫面包含跨頁，請嚴格拆分為左右不同的區塊。\n"
        "請將『頁碼、章節標題、書名』等非故事正文的附屬文字，隔離到 metadata_text 欄位，嚴禁混入 story_lines 之中。\n"
        "針對『該區塊』，精準判定 is_cut_off：只要該區塊的文字被相機畫面邊緣切斷、或句意未完就被截斷，必須設為 true。";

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
              "type": "OBJECT",
              "properties": {
                "reading_orientation": {
                  "type": "STRING",
                  "enum": ["VERTICAL_RTL", "HORIZONTAL_LTR", "HORIZONTAL_RTL"],
                  "description": "文字閱讀流向：直排右至左(如傳統中文)、橫排左至右(如英文/現代中文)、橫排右至左(如阿拉伯文)"
                },
                "layout_category": {
                  "type": "STRING",
                  "enum": ["SINGLE_PARAGRAPHS", "ONE_FULL_PAGE_WITH_TRUNCATED_ADJACENT", "TWO_FULL_PAGES", "INVALID_OR_NO_TEXT"],
                  "description": "版面類型判定"
                },
                "text_regions": {
                  "type": "ARRAY",
                  "description": "依據實體頁面或獨立版塊進行分組",
                  "items": {
                    "type": "OBJECT",
                    "properties": {
                      "region_id": {
                        "type": "STRING",
                        "description": "區域識別符，例如 'REGION_A', 'REGION_B'"
                      },
                      "blocks": {
                        "type": "ARRAY",
                        "items": {
                          "type": "OBJECT",
                          "properties": {
                            "text": { "type": "STRING" },
                            "reading_order": { 
                              "type": "INTEGER", 
                              "description": "符合 reading_orientation 的全局朗讀順序 (1, 2, 3...)" 
                            },
                            "box_2d": { 
                              "type": "ARRAY", 
                              "items": { "type": "INTEGER" },
                              "description": "邊界框 [y_min, x_min, y_max, x_max]，範圍 0-1000"
                            },
                            "is_truncated": {
                              "type": "BOOLEAN",
                              "description": "此行/此句是否被圖片邊框、書脊陰影或裁切線截斷（字體不完整或句意中斷）"
                            }
                          },
                          "required": ["text", "reading_order", "box_2d", "is_truncated"]
                        }
                      }
                    },
                    "required": ["region_id", "blocks"]
                  }
                }
              },
              "required": ["reading_orientation", "layout_category", "text_regions"]
            }
          }
        },
      );

      final candidates = response.data['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) {
        throw Exception('API 回傳格式錯誤 (candidates 為空)');
      }

      final content = candidates[0]['content'];
      if (content == null) {
        throw Exception('API 回傳格式錯誤 (content 為空)');
      }

      final parts = content['parts'] as List<dynamic>?;
      if (parts == null || parts.isEmpty) {
        throw Exception('API 回傳格式錯誤 (parts 為空)');
      }

      final text = parts[0]['text'] as String?;
      if (text == null || text.isEmpty) {
        throw Exception('無法解析圖片中的文字');
      }

      // 解析 JSON 陣列
      final List<dynamic> blocks = jsonDecode(text);
      
      if (blocks.isEmpty) {
        return {'isBook': false, 'text': ''};
      }

      List<String> validSentences = [];
      for (var block in blocks) {
        // Dart 端無腦過濾邏輯：只要 is_cut_off 為 true，整塊丟棄
        if (block['is_cut_off'] == true) {
          print('[GeminiService] 區塊被切斷，已捨棄 (類型: ${block['block_type']})');
          continue;
        }

        // 只提取純淨的故事正文，忽略 metadata_text(頁碼等)
        final lines = block['story_lines'] as List<dynamic>?;
        if (lines != null && lines.isNotEmpty) {
          validSentences.add(lines.join(""));
        }
      }

      final finalResult = validSentences.join(" ");

      return {
        'isBook': true,
        'text': finalResult,
      };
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

  /// 階段二：TTS 語音生成 (極致嚴謹的 HTTP 請求封裝)
  static Future<void> generateAudioFromText({
    required String apiKey,
    required String text,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
  }) async {
    if (text.isEmpty || text == '沒有找到文字喔') return;

    final modelName = await _discoverTTSModel(apiKey);
    final baseUrl = _getBaseUrl();
    final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
    
    // 依據 2026 建議，TTS 請求絕不可夾帶 image，且必須精準放置 responseModalities
    // 由於 gemini-3.x-flash-tts 模型不支援 system_instruction，將客製化指令直接 prepend 到本文中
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
