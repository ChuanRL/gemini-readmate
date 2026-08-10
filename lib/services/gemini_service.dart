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

  /// 階段一：視覺 OCR (JSON Schema + 區域連坐淘汰機制 Region-Level Purge)
  static Future<Map<String, dynamic>> extractTextFromImage({
    required String apiKey,
    required String base64Jpeg,
  }) async {
    final modelName = await _discoverFlashModel(apiKey);
    final baseUrl = _getBaseUrl();
    final url = '$baseUrl/models/$modelName:generateContent?key=$apiKey';

    _cancelToken = CancelToken();
    final dio = Dio();
    
    // 依據 2026 最優化 System Instruction
    // 我們將 userPrompt (例如「請用台灣口音朗讀...遇到六歲以下不宜請跳過」) 也融入這裡
    // 讓模型在 OCR 階段就將不宜內容過濾掉，只輸出乾淨的 text
    final userPrompt = StorageService.getPrompt();
    final systemInstruction = "你是一位專為閱讀障礙與幼童設計的視覺 OCR 專家。\n"
        "請分析影像中的文字流向 (reading_orientation)。\n"
        "請將畫面中的文字依據『實體頁面』或『獨立文章版塊』劃分為不同的 region_id。\n"
        "對於每一個文字區塊，精準判定 is_truncated：只要該行文字有任何一個字被相機邊框切到、因摺角消失、或句意未完就被邊界截斷，該區塊的 is_truncated 必須標註為 true。\n"
        "使用者客製化要求（請在輸出 text 前套用此過濾規則）：$userPrompt";

    try {
      final response = await dio.post(
        url,
        cancelToken: _cancelToken,
        data: {
          "system_instruction": {
            "parts": [
              {"text": systemInstruction}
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
                }
              ]
            }
          ],
          "generationConfig": {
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
      if (candidates != null && candidates.isNotEmpty) {
        final parts = candidates[0]['content']['parts'] as List<dynamic>?;
        if (parts != null) {
          for (var part in parts) {
            if (part['text'] != null) {
              final jsonResp = jsonDecode(part['text'] as String);
              
              String layoutCategory = jsonResp['layout_category'] ?? 'INVALID_OR_NO_TEXT';
              if (layoutCategory == 'INVALID_OR_NO_TEXT') {
                return {'isBook': false, 'text': ''};
              }
              
              List<dynamic> regions = jsonResp['text_regions'] ?? [];
              List<Map<String, dynamic>> validBlocks = [];

              for (var region in regions) {
                List<dynamic> blocks = region['blocks'] ?? [];
                
                // 核心演算法：區域連坐檢查 (Region Integrity Check)
                bool isRegionCorrupted = blocks.any((b) {
                  bool truncated = b['is_truncated'] ?? false;
                  List<dynamic> box = b['box_2d'] ?? [0,0,0,0];
                  // 只要有任何字觸及安全區邊緣 3%
                  bool nearEdge = box[0] < 30 || box[1] < 30 || box[2] > 970 || box[3] > 970;
                  return truncated || nearEdge;
                });

                if (layoutCategory == 'ONE_FULL_PAGE_WITH_TRUNCATED_ADJACENT') {
                  if (!isRegionCorrupted) {
                    validBlocks.addAll(List<Map<String, dynamic>>.from(blocks));
                  }
                } else {
                  // 兩頁皆完整 或 純段落模式：單行濾除
                  for (var b in blocks) {
                    bool truncated = b['is_truncated'] ?? false;
                    List<dynamic> box = b['box_2d'] ?? [0,0,0,0];
                    bool nearEdge = box[0] < 30 || box[1] < 30 || box[2] > 970 || box[3] > 970;
                    if (!truncated && !nearEdge) {
                      validBlocks.add(Map<String, dynamic>.from(b));
                    }
                  }
                }
              }

              // 根據 reading_order 升冪排序
              validBlocks.sort((a, b) => (a['reading_order'] as int).compareTo(b['reading_order'] as int));

              String finalText = validBlocks.map((b) => b['text']).join(" ").trim();
              if (finalText.isEmpty) {
                 return {'isBook': false, 'text': ''};
              }
              return {'isBook': true, 'text': finalText};
            }
          }
        }
      }
      return {'isBook': false, 'text': ''};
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
    // 另外我們已經在 Stage 1 (OCR) 處理完使用者的客製化要求，這裡只需要純粹朗讀文字
    final requestPayload = {
      "contents": [
        {
          "role": "user",
          "parts": [{"text": text}]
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
