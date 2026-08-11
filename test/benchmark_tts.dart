import 'dart:convert';
import 'package:dio/dio.dart';

// 執行方式: dart run test/benchmark_tts.dart <API_KEY>

void main(List<String> args) async {
  if (args.isEmpty) {
    print('Usage: dart run test/benchmark_tts.dart <API_KEY>');
    return;
  }

  final apiKey = args[0];
  final dio = Dio();
  
  // 我們可以測試 gemini-3.6-flash 是否原生支援 AUDIO
  final modelName = 'gemini-3.6-flash';
  final url = 'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent?key=$apiKey';

  final payload = {
    "contents": [
      {
        "role": "user",
        "parts": [
          {"text": "你好，請測試語音生成能力。"}
        ]
      }
    ],
    "generationConfig": {
      "responseModalities": ["AUDIO"]
    }
  };

  print('🚀 開始測試 Gemini TTS ($modelName)...');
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
      final parts = data['candidates'][0]['content']['parts'] as List;
      
      print('✅ 成功 (耗時: ${elapsedMs}ms)');
      
      bool hasAudio = false;
      for (var part in parts) {
        if (part.containsKey('inlineData')) {
          final mime = part['inlineData']['mimeType'];
          print('🎵 成功取得音訊! (MimeType: $mime)');
          hasAudio = true;
        } else if (part.containsKey('text')) {
          print('📝 收到文字: ${part['text']}');
        }
      }
      
      if (!hasAudio) {
        print('⚠️ 警告：API 回傳 200，但沒有包含 inlineData (音訊)，只回傳了文字！');
        print('這代表 $modelName 可能不支援原生 AUDIO，或缺少 speechConfig 參數。');
      }
    } else {
      print('❌ 失敗 (耗時: ${elapsedMs}ms)');
      print('Status: ${response.statusCode}');
      print('Response: ${response.data}');
    }
  } catch (e) {
    stopwatch.stop();
    print('❌ 發生例外 (耗時: ${stopwatch.elapsedMilliseconds}ms)');
    print(e);
  }
}
