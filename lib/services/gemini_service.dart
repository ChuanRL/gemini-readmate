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

  /// 建立掛載了 Deep Interceptor 的 Dio 實例
  static Dio _createDio({void Function(String)? onLog}) {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains(':generateContent') && onLog != null) {
            // [REQ_PAYLOAD] & [SYS_CONFIG]
            try {
              final data = options.data as Map<String, dynamic>;
              
              // 擷取 SYS_CONFIG
              final config = data['generationConfig'] as Map<String, dynamic>?;
              final modalities = config?['responseModalities'] ?? 'None';
              final hasSchema = config?['responseSchema'] != null;
              onLog('🛠️ [SYS_CONFIG] Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');

              // 擷取 REQ_PAYLOAD
              final contents = data['contents'] as List<dynamic>?;
              if (contents != null && contents.isNotEmpty) {
                final parts = contents[0]['parts'] as List<dynamic>?;
                if (parts != null && parts.isNotEmpty) {
                  // 嘗試尋找 text part
                  final textPart = parts.firstWhere((p) => p['text'] != null, orElse: () => null);
                  if (textPart != null) {
                    final text = textPart['text'].toString().replaceAll('\n', ' ');
                    final truncated = text.length > 50 ? '${text.substring(0, 50)}...' : text;
                    onLog('📦 [REQ_PAYLOAD] Text: "$truncated"');
                  }
                }
              }
            } catch (e) {
              // Ignore payload parsing errors in interceptor
            }
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          if (response.requestOptions.path.contains(':generateContent') && onLog != null) {
            try {
              final data = response.data as Map<String, dynamic>;
              
              // [META_USAGE]
              final usage = data['usageMetadata'] as Map<String, dynamic>?;
              if (usage != null) {
                onLog('📊 [META_USAGE] HTTP 200 | InputTokens: ${usage["promptTokenCount"]}, OutputTokens: ${usage["candidatesTokenCount"]}');
              } else {
                onLog('📊 [META_USAGE] HTTP 200 | No Usage Metadata');
              }

              // [FINISH_REASON]
              final candidates = data['candidates'] as List<dynamic>?;
              if (candidates != null && candidates.isNotEmpty) {
                final reason = candidates[0]['finishReason'] ?? 'UNKNOWN';
                onLog('🛑 [FINISH_REASON] $reason');
              }
            } catch (e) {
              // Ignore response parsing errors
            }
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          if (e.requestOptions.path.contains(':generateContent') && onLog != null) {
            final statusCode = e.response?.statusCode;
            if (statusCode == 429) {
              final errorBody = e.response?.data?.toString() ?? 'No Response Body';
              onLog('🚨 [META_USAGE] HTTP 429 Quota Exceeded! Body: $errorBody');
            } else {
              onLog('🚨 [META_USAGE] HTTP $statusCode Error! ${e.message}');
            }
          }
          return handler.next(e);
        },
      ),
    );
    return dio;
  }

  /// 動態查詢最新可用的 Flash 模型
  static Future<String> _discoverFlashModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedModel != null) return _cachedModel!;

    try {
      final dio = _createDio(onLog: onLog);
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
      final dio = _createDio(onLog: onLog);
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
    final dio = _createDio(onLog: onLog);
    
    final userPrompt = StorageService.getPrompt();
    final systemInstruction = '''
你現在是一個「印刷廠的排版校對掃描器」，不是 AI，也沒有人類常識。
這張圖是印刷廠的測試稿，上面印著隨機抽取的文字片段，並不是一個完整的故事。

【絕對禁止事項（違反將導致當機）】：
1. 嚴禁腦補：不可用任何故事、童話、常識來填補或連貫句子。
2. 嚴禁翻譯或改變原文。
3. 嚴禁輸出任何「畫面上沒有實體印出來」的字。

【任務要求】：
請「極度冷酷且機械化」地把畫面上「清晰可見的實體墨水字」轉成文字。字跡若被切斷就不要猜。如果畫面上只有兩個字，你就只能輸出兩個字。

【使用者偏好】：$userPrompt
''';

    try {
      final response = await dio.post(
        url.toString(),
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
                {"text": systemInstruction}
              ]
            }
          ],
          "generationConfig": {
            "temperature": 0.0,
            "responseMimeType": "application/json",
            "responseSchema": {
              "type": "OBJECT",
              "properties": {
                "illustration_description_ignore": {
                  "type": "STRING",
                  "description": "【注意力排流】請詳細描述畫面中的插圖。此欄位僅用於吸收您的視覺注意力。"
                },
                "extracted_pages": {
                  "type": "ARRAY",
                  "items": {
                    "type": "OBJECT",
                    "properties": {
                      "page_side": {
                        "type": "STRING",
                        "enum": ["LEFT_PAGE", "RIGHT_PAGE"]
                      },
                      "is_truncated": {
                        "type": "BOOLEAN",
                        "description": "若此頁面有文字被邊界切斷，請設為 true。"
                      },
                      "blocks": {
                        "type": "ARRAY",
                        "items": {
                          "type": "OBJECT",
                          "properties": {
                            "block_type": {
                              "type": "STRING",
                              "enum": ["TITLE", "STORY_TEXT", "PAGE_NUMBER"]
                            },
                            "text": {
                              "type": "STRING"
                            }
                          },
                          "required": ["block_type", "text"]
                        }
                      }
                    },
                    "required": ["page_side", "is_truncated", "blocks"]
                  }
                }
              },
              "required": ["illustration_description_ignore", "extracted_pages"]
            }
          }
        }
      );

      final data = response.data as Map<String, dynamic>;
      final text = data['candidates'][0]['content']['parts'][0]['text'];
      final Map<String, dynamic> result = jsonDecode(text);
      
      final pages = result['extracted_pages'] as List<dynamic>?;
      if (pages == null || pages.isEmpty) {
        return {'isBook': false, 'text': ''};
      }

      List<Map<String, dynamic>> finalBlocks = [];
      for (var page in pages) {
        final blocks = page['blocks'] as List<dynamic>? ?? [];
        for (var block in blocks) {
          final blockType = block['block_type'] as String?;
          final blockText = block['text']?.toString().trim() ?? '';
          
          if (blockText.isNotEmpty && blockType != 'PAGE_NUMBER') {
            finalBlocks.add({
              'text': blockText,
              'isTitle': blockType == 'TITLE',
            });
          }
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
    
    final dio = _createDio(onLog: onLog);
    final userCustomPrompt = StorageService.getPrompt().trim();

    final dynamicPrompt = "請遵守以下客製化要求：\n$userCustomPrompt\n\n要朗讀的文字如下（請直接以原文語言朗讀，絕對禁止翻譯）：\n$text";

    final requestPayload = {
      "contents": [
        {
          "role": "user",
          "parts": [{"text": dynamicPrompt}]
        }
      ],
      "generationConfig": {
        "responseModalities": ["AUDIO"],
      }
    };

    try {
      final response = await dio.post(
        url.toString(),
        data: requestPayload,
      );

      final data = response.data as Map<String, dynamic>;
      final candidates = data['candidates'] as List<dynamic>?;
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

      // 找出 AUDIO 類型的資料
      for (var part in parts) {
        if (part['inlineData'] != null && part['inlineData']['data'] != null) {
          final mimeType = part['inlineData']['mimeType'] as String;
          final base64Data = part['inlineData']['data'] as String;
          final audioBytes = base64Decode(base64Data);
          onAudioReceived(audioBytes, mimeType);
          return;
        }
      }

      // 如果找不到 AUDIO，可能被模型降級為純文字
      final textPart = parts.firstWhere((p) => p['text'] != null, orElse: () => null);
      if (textPart != null) {
        throw Exception("Gemini 拒絕生成語音，回傳文字: ${textPart['text']}");
      }

      throw Exception('回應中找不到音訊資料');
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
