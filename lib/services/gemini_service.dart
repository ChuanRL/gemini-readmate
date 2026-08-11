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
You are an expert document analyst and reading assistant.
1. Extract ONLY the text present in the image. Do not summarize, interpret, or add commentary.
2. No Hallucination: Do not guess, complete, or fix any words from illustrations.
3. If there is no text at all, say exactly: "沒有找到文字喔"

Additional user instructions: $userPrompt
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
                "illustration_description_ignore": {
                  "type": "STRING",
                  "description": "【廢棄欄位】請簡短描述插圖內容。此欄位僅用於吸收視覺干擾，App 不會採用。"
                },
                "extracted_pages": {
                  "type": "ARRAY",
                  "items": {
                    "type": "OBJECT",
                    "properties": {
                      "page_side": {
                        "type": "STRING",
                        "enum": ["LEFT_PAGE", "RIGHT_PAGE"],
                        "description": "區分此頁面在書脊的左側或右側"
                      },
                      "is_truncated": {
                        "type": "BOOLEAN",
                        "description": "【邊界判定】：請觀察此頁，是否有任何文字的頭尾被畫面邊界切斷？如果有殘缺字，請設為 true。"
                      },
                      "text_blocks": {
                        "type": "ARRAY",
                        "items": {
                          "type": "OBJECT",
                          "properties": {
                            "block_type": { 
                              "type": "STRING", 
                              "enum": ["TITLE", "STORY_TEXT", "PAGE_NUMBER"] 
                            },
                            "text": { 
                              "type": "STRING", 
                              "description": "依照正確語系方向一字不漏擷取，嚴禁發揮或擴寫。" 
                            }
                          },
                          "required": ["block_type", "text"]
                        }
                      }
                    },
                    "required": ["page_side", "is_truncated", "text_blocks"]
                  }
                }
              },
              "required": ["illustration_description_ignore", "extracted_pages"]
            }
          },
          "systemInstruction": {
            "parts": [
              {"text": systemInstruction}
            ]
          }
        }
      );

      final data = response.data as Map<String, dynamic>;
      final text = data['candidates'][0]['content']['parts'][0]['text'];
      final Map<String, dynamic> result = jsonDecode(text);
      
      final pages = result['extracted_pages'] as List<dynamic>? ?? [];
      
      if (pages.isEmpty) {
        return {'isBook': false, 'text': ''};
      }

      List<Map<String, dynamic>> finalBlocks = [];
      for (var page in pages) {
        if (page['is_truncated'] == true) {
          onLog?.call('✂️ [OCR] 捨棄殘缺頁面: ${page["page_side"]}');
          continue;
        }

        final blocks = page['text_blocks'] as List<dynamic>? ?? [];
        for (var block in blocks) {
          final blockText = block['text']?.toString() ?? '';
          if (blockText.isNotEmpty) {
            finalBlocks.add({
              'text': blockText,
              'isTitle': block['block_type'] == 'TITLE'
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
    required bool isFirstChunk,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    void Function(String)? onLog,
  }) async {
    if (text.isEmpty || text == '沒有找到文字喔') return;

    final modelName = await _discoverTTSModel(apiKey, onLog: onLog);
    final baseUrl = _getBaseUrl();
    final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
    
    final dio = _createDio(onLog: onLog);
    final userCustomPrompt = StorageService.getPrompt().trim();

    String styleSection = userCustomPrompt.isNotEmpty
        ? "【使用者自訂設定】(請嚴格套用此風格與語氣)：\n$userCustomPrompt"
        : "【使用者自訂設定】：\n(無特定設定，請直接朗讀原文)";

    String dynamicPrompt = "";
    if (isFirstChunk) {
      dynamicPrompt = """
請根據以下【使用者自訂設定】的風格，開始朗讀【朗讀內容】。

$styleSection

【朗讀內容】：
$text
""";
    } else {
      dynamicPrompt = """
請繼續使用【使用者自訂設定】的風格，接續朗讀【朗讀內容】。
【強制警告】：這是接續段落，請直接朗讀本文，絕對禁止重複任何開場白或問候語。

$styleSection

【朗讀內容】：
$text
""";
    }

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
