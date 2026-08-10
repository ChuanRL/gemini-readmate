import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'storage_service.dart';

/// Gemini 服務層 (2026 最優化單次聚合架構)：
/// 1. 第一階段 OCR：使用 JSON Schema 與 2D 座標進行物理裁切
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

  /// 動態查詢最新可用的 Flash 模型 (排除 live, tts, omni 限制，找出純 flash 最高版本)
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

  /// 階段一：視覺 OCR (JSON Schema + 空間座標本機過濾)
  /// 回傳：包含過濾後的純文字 (text) 以及是否為書本的狀態 (isBook)
  static Future<Map<String, dynamic>> extractTextFromImage({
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
                  "text": "Analyze this image and extract text with spatial bounds. If it's not a book/text, set layout_status to D_NOT_A_BOOK."
                }
              ]
            }
          ],
          "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": {
              "type": "OBJECT",
              "properties": {
                "layout_status": {
                  "type": "STRING",
                  "enum": ["A_SINGLE_PARAGRAPH", "B_ONE_FULL_ONE_BROKEN", "C_TWO_FULL_PAGES", "D_NOT_A_BOOK"],
                  "description": "分析畫面佈局狀態"
                },
                "extracted_lines": {
                  "type": "ARRAY",
                  "description": "如果是 D 狀態，此陣列可為空",
                  "items": {
                    "type": "OBJECT",
                    "properties": {
                      "text": { "type": "STRING" },
                      "page_side": {
                        "type": "STRING",
                        "enum": ["LEFT", "RIGHT", "CENTER"],
                        "description": "標記此句文字位於左頁或右頁，用於 C 狀態的 TTS 停頓"
                      },
                      "is_residual": {
                        "type": "BOOLEAN",
                        "description": "TRUE如果這是因為拍攝邊界而裁切不完整的隔壁頁面殘字，FALSE如果是主要目標閱讀頁面的完整段落"
                      },
                      "box_2d": {
                        "type": "ARRAY",
                        "items": { "type": "INTEGER" },
                        "description": "邊界框 [y_min, x_min, y_max, x_max]，範圍 0-1000"
                      }
                    },
                    "required": ["text", "page_side", "is_residual", "box_2d"]
                  }
                }
              },
              "required": ["layout_status", "extracted_lines"]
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
              
              String layoutStatus = jsonResp['layout_status'] ?? 'D_NOT_A_BOOK';
              if (layoutStatus == 'D_NOT_A_BOOK') {
                return {'isBook': false, 'text': ''};
              }
              
              List lines = jsonResp['extracted_lines'] ?? [];
              List<String> leftPageText = [];
              List<String> rightPageText = [];
              // 為了包容書本天然弧度，將絕對物理裁切放寬至 1%，並同時仰賴 Gemini 的 is_residual 語意判斷
              int marginThreshold = 10; 

              for (var line in lines) {
                List<dynamic> box = line['box_2d'];
                bool isResidual = line['is_residual'] ?? false;
                
                // 1. 若被 Gemini 判定為隔壁頁殘字，直接捨棄
                // 2. 若超出極限物理邊界 (1%)，也捨棄，避免不可預期的極端邊緣字
                if (isResidual || 
                    box[1] < marginThreshold || box[3] > (1000 - marginThreshold) || 
                    box[0] < marginThreshold || box[2] > (1000 - marginThreshold)) {
                  continue;
                }
                
                if (line['page_side'] == 'LEFT') {
                  leftPageText.add(line['text']);
                } else {
                  rightPageText.add(line['text']);
                }
              }

              List<String> finalTtsSentences = [];
              if (layoutStatus == 'C_TWO_FULL_PAGES') {
                // 中文直書由右至左閱讀，所以先加右頁，再加左頁，並在中間插入停頓
                finalTtsSentences.add(rightPageText.join(" "));
                finalTtsSentences.add("...\n\n"); 
                finalTtsSentences.add(leftPageText.join(" "));
              } else {
                // 若只有單頁，直接合併
                finalTtsSentences.add(rightPageText.join(" "));
                finalTtsSentences.add(leftPageText.join(" "));
              }

              String finalText = finalTtsSentences.join(" ").trim();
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

  /// 階段二：TTS 語音生成 (完全捨棄 system_instruction 以免模型幻覺)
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
    // 根據官方警告：將所有 prompt 塞進 contents 內，絕不使用 system_instruction
    final combinedText = '$userPrompt\n$ttsCommand\n\n$text';

    _cancelToken = CancelToken();
    final dio = Dio();

    try {
      final response = await dio.post(
        url,
        cancelToken: _cancelToken,
        data: {
          "contents": [
            {
              "role": "user",
              "parts": [
                {
                  "text": combinedText
                }
              ]
            }
          ],
          "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
              "voiceConfig": {
                "prebuiltVoiceConfig": {
                  "voiceName": "Aoede" // 使用官方範例音色，避免特定自訂音色失敗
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
                return;
              }
            } else if (part['text'] != null) {
              // 攔截到未預期的文字回傳
              throw Exception('Gemini 拒絕生成語音，回傳文字: ${part['text']}');
            }
          }
        }
      }
      throw Exception('API 未回傳音訊也未回傳文字');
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
