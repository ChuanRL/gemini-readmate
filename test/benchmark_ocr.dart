import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';

// 執行方式: dart run test/benchmark_ocr.dart <API_KEY> <IMAGE_PATH>

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run test/benchmark_ocr.dart <API_KEY> <IMAGE_PATH>');
    return;
  }

  final apiKey = args[0];
  final imagePath = args[1];

  final imageFile = File(imagePath);
  if (!imageFile.existsSync()) {
    print('Image not found: $imagePath');
    return;
  }

  final imageBytes = await imageFile.readAsBytes();
  final base64Image = base64Encode(imageBytes);

  final dio = Dio();
  final modelName = 'gemini-3.6-flash';
  final url = 'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent?key=$apiKey';

  final prompt = '''
[SYSTEM INSTRUCTION]
你現在是一個「印刷廠的排版校對掃描器」，不是 AI，也沒有人類常識。
這張圖是印刷廠的測試稿，上面印著隨機抽取的文字片段，並不是一個完整的故事。

【絕對禁止事項（違反將導致當機）】：
1. 嚴禁腦補：不可用任何故事、童話、常識來填補或連貫句子。
2. 嚴禁翻譯或改變原文。
3. 嚴禁輸出任何「畫面上沒有實體印出來」的字。

【任務要求】：
請「極度冷酷且機械化」地把畫面上「清晰可見的實體墨水字」轉成文字。字跡若被切斷就不要猜。如果畫面上只有兩個字，你就只能輸出兩個字。
''';

  final payload = {
    "contents": [
      {
        "role": "user",
        "parts": [
          {
            "inlineData": {
              "mimeType": "image/jpeg",
              "data": base64Image
            }
          },
          {"text": prompt}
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
  };

  print('🚀 開始測試 Gemini OCR ($modelName)...');
  final stopwatch = Stopwatch()..start();

  try {
    final response = await dio.post(
      url,
      data: payload,
      options: Options(
        validateStatus: (status) => true,
        headers: {'Content-Type': 'application/json'},
      ),
    );

    stopwatch.stop();
    final elapsedMs = stopwatch.elapsedMilliseconds;

    if (response.statusCode == 200) {
      final data = response.data;
      final usage = data['usageMetadata'];
      final text = data['candidates'][0]['content']['parts'][0]['text'];
      
      print('✅ 成功 (耗時: \${elapsedMs}ms)');
      if (usage != null) {
        print('📊 Token 消耗: Input \${usage['promptTokenCount']} | Output \${usage['candidatesTokenCount']} | Total \${usage['totalTokenCount']}');
      }
      print('--- 回傳結果 ---');
      print(text);
      print('----------------');
    } else {
      print('❌ 失敗 (耗時: \${elapsedMs}ms)');
      print('Status: \${response.statusCode}');
      print('Response: \${response.data}');
    }
  } catch (e) {
    stopwatch.stop();
    print('❌ 發生例外 (耗時: \${stopwatch.elapsedMilliseconds}ms)');
    print(e);
  }
}
