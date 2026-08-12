import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'storage_service.dart';
import 'model_selector_service.dart';

/// Gemini 服務層 (2026 終極版面裁切與自動切塊架構)：
/// 1. Phase 1: 雙層尋標 (page_box, text_box) 與智能切塊 (任意角度旋轉)
/// 2. Phase 2: 本機裁切、轉正、Gemini Lite 最佳化壓縮 (70% 防護閥值)
/// 3. Phase 3: 異步 OCR Queue (Top-3 降級容錯機制)
/// 4. TTS: 2-5-12-30 漸進式分段與停頓注入
class GeminiService {
  static const String _defaultBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  static List<String>? _cachedModel;
  static List<String>? _cachedTtsModel;
  static CancelToken? _cancelToken;

  static String _getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : _defaultBaseUrl;
  }

  static Dio _createDio({void Function(String)? onLog}) {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains(':generateContent') && onLog != null) {
            try {
              final data = options.data as Map<String, dynamic>;
              final config = data['generationConfig'] as Map<String, dynamic>?;
              final modalities = config?['responseModalities'] ?? 'None';
              final hasSchema = config?['responseSchema'] != null;
              onLog('🛠️ [SYS_CONFIG] Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');
            } catch (e) {}
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          if (response.requestOptions.path.contains(':generateContent') && onLog != null) {
            try {
              final data = response.data as Map<String, dynamic>;
              final usage = data['usageMetadata'] as Map<String, dynamic>?;
              if (usage != null) {
                onLog('📊 [META_USAGE] HTTP 200 | InTokens: ${usage["promptTokenCount"]}, OutTokens: ${usage["candidatesTokenCount"]}');
              }
            } catch (e) {}
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          if (e.requestOptions.path.contains(':generateContent') && onLog != null) {
            onLog('🚨 [API_ERROR] HTTP ${e.response?.statusCode}: ${e.message}');
          }
          return handler.next(e);
        },
      ),
    );
    return dio;
  }

  static Future<bool> _validateApiKey(String apiKey, {void Function(String)? onLog}) async {
    try {
      final dio = _createDio(onLog: null);
      final baseUrl = _getBaseUrl();
      final response = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      return response.statusCode == 200 && response.data['models'] != null;
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 400) {
        onLog?.call('🚨 API Key 格式錯誤或已被撤銷');
      }
      return false;
    }
  }

  static Future<List<String>> _discoverFlashModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedModel != null) return _cachedModel!;
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (${i+1}/3)...');
      isValid = await _validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = _createDio(onLog: onLog);
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: true, onLog: onLog);
      _cachedModel = bestModels;
      return bestModels;
    } catch (e) {
      throw Exception('無法取得模型: $e');
    }
  }

  static Future<List<String>> _discoverTTSModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (TTS) (${i+1}/3)...');
      isValid = await _validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與 TTS 模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = _createDio(onLog: onLog);
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: false, onLog: onLog);
      _cachedTtsModel = bestModels;
      return bestModels;
    } catch (e) {
      return await _discoverFlashModel(apiKey, onLog: onLog);
    }
  }

  /// 通用 Top-3 降級容錯發送方法 (單次切換，全掛才報錯)
  static Future<Response> _executeWithFallback({
    required Dio dio,
    required List<String> topModels,
    required String apiKey,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
  }) async {
    final baseUrl = _getBaseUrl();
    for (int i = 0; i < topModels.length; i++) {
      final modelName = topModels[i];
      final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
      try {
        return await dio.post(url.toString(), cancelToken: _cancelToken, data: data);
      } catch (e) {
        onLog?.call('⚠️ 模型 $modelName 拒絕連線或發生錯誤 ($e)');
        if (i < topModels.length - 1) {
          onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[i + 1]}');
        }
      }
    }
    throw Exception('無法與模型溝通，請檢查 API Key 是否正確且具有權限。');
  }

  static List<List<int>> _splitTextBox(List<int> box, int splits) {
    if (splits <= 1) return [box];
    final ymin = box[0], xmin = box[1], ymax = box[2], xmax = box[3];
    final height = ymax - ymin;
    final chunkHeight = height ~/ splits;
    List<List<int>> chunks = [];
    for (int i = 0; i < splits; i++) {
      int chunkYmin = ymin + (i * chunkHeight);
      int chunkYmax = (i == splits - 1) ? ymax : chunkYmin + chunkHeight;
      chunks.add([chunkYmin, xmin, chunkYmax, xmax]);
    }
    return chunks;
  }

  static String _processImageChunk(img.Image originalImage, List<int> box, int rotationAngle) {
    int ymin = (box[0] * originalImage.height ~/ 1000).clamp(0, originalImage.height);
    int xmin = (box[1] * originalImage.width ~/ 1000).clamp(0, originalImage.width);
    int ymax = (box[2] * originalImage.height ~/ 1000).clamp(0, originalImage.height);
    int xmax = (box[3] * originalImage.width ~/ 1000).clamp(0, originalImage.width);

    int w = xmax - xmin;
    int h = ymax - ymin;
    if (w <= 0 || h <= 0) return ""; 

    // 1. 裁切
    img.Image cropped = img.copyCrop(originalImage, x: xmin, y: ymin, width: w, height: h);

    // 2. 轉正 (支援任意角度)
    if (rotationAngle != 0) {
      cropped = img.copyRotate(cropped, angle: rotationAngle);
    }

    // 3. 針對 Gemini Lite 最佳化畫質壓縮 (限制最大邊長 3072)
    const int maxDimension = 3072;
    if (cropped.width > maxDimension || cropped.height > maxDimension) {
      if (cropped.width > cropped.height) {
        cropped = img.copyResize(cropped, width: maxDimension);
      } else {
        cropped = img.copyResize(cropped, height: maxDimension);
      }
    }

    // 4. Adobe 級光照洗白
    img.adjustColor(cropped, contrast: 1.25, gamma: 0.85);

    final bytes = img.encodeJpg(cropped, quality: 90);
    return base64Encode(bytes);
  }

  static Stream<Map<String, dynamic>> extractTextFromImageStream({
    required String apiKey,
    required String base64Jpeg,
    bool isFullPage = true,
    void Function(String)? onLog,
  }) async* {
    final topModels = await _discoverFlashModel(apiKey, onLog: onLog);
    _cancelToken = CancelToken();
    final dio = _createDio(onLog: onLog);

    onLog?.call('🔄 [Phase 1] 巨觀尋標與密度鑑定...');
    
    final phase1Instruction = 
      'You are a document layout parser. Analyze the image and return EXACTLY this JSON structure:\n'
      '{\n'
      '  "rotation_angle": 0, // integer degrees to make text upright (e.g. 0, 90, 22, -15)\n'
      '  "needs_splitting": false, // true ONLY IF it is a very dense university textbook.\n'
      '  "pages": [\n'
      '    {\n'
      '      "page_box": [ymin, xmin, ymax, xmax], // physical paper boundary 0-1000\n'
      '      "text_box": [ymin, xmin, ymax, xmax]  // boundary of the text inside the page 0-1000\n'
      '    }\n'
      '  ]\n'
      '}';

    Map<String, dynamic> layoutJson = {};
    try {
      final p1Response = await _executeWithFallback(
        dio: dio,
        topModels: topModels,
        apiKey: apiKey,
        data: {
          "contents": [
            {
              "role": "user",
              "parts": [
                {"text": phase1Instruction},
                {"inlineData": {"mimeType": "image/jpeg", "data": base64Jpeg}}
              ]
            }
          ],
          "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p1Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      layoutJson = jsonDecode(text);
    } catch (e) {
      onLog?.call('⚠️ [Phase 1] 尋標失敗: $e');
      yield {'isBook': false, 'text': ''};
      return;
    }

    int rotation = layoutJson['rotation_angle'] ?? 0;
    bool needsSplitting = layoutJson['needs_splitting'] == true;
    List<dynamic> rawPages = layoutJson['pages'] ?? [];

    onLog?.call('🔄 [Phase 2] 本機面積過濾 (70% 閥值) 與洗白裁切...');
    
    double maxArea = 0;
    for (var p in rawPages) {
      final pb = p['page_box'];
      if (pb != null && pb.length == 4) {
        double area = (pb[2] - pb[0]) * (pb[3] - pb[1]).toDouble();
        if (area > maxArea) maxArea = area;
      }
    }

    List<List<int>> validTextBoxes = [];
    for (var p in rawPages) {
      final pb = p['page_box'];
      final tb = p['text_box'];
      if (pb != null && pb.length == 4 && tb != null && tb.length == 4) {
        double area = (pb[2] - pb[0]) * (pb[3] - pb[1]).toDouble();
        if (area >= maxArea * 0.70) {
          validTextBoxes.add(List<int>.from(tb));
        } else {
          onLog?.call('🗑️ 捨棄嚴重扭曲或殘留邊緣 (面積 $area < 閾值 ${maxArea * 0.70})');
        }
      }
    }

    if (validTextBoxes.isEmpty) {
      onLog?.call('⚠️ 沒有找到有效的文字區域');
      yield {'isBook': false, 'text': ''};
      return;
    }

    List<List<int>> finalTextBoxes = [];
    for (var box in validTextBoxes) {
      if (needsSplitting) {
        onLog?.call('✂️ 偵測到高密度文本，進行動態切塊 (Splitting)');
        finalTextBoxes.addAll(_splitTextBox(box, 3));
      } else {
        finalTextBoxes.add(box);
      }
    }

    final Uint8List imageBytes = base64Decode(base64Jpeg);
    img.Image? decodedImage = img.decodeImage(imageBytes);
    if (decodedImage == null) return;

    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${finalTextBoxes.length} 塊');
    
    final String promptConstraint = 'You are a strict OCR engine. OCR all text accurately.';
    final systemInstruction = '$promptConstraint\n'
        'Output EXACTLY as a JSON array with this structure:\n'
        '[\n'
        '  {"is_title": true, "chars": ["大", "獅", "子"]},\n'
        '  {"is_title": false, "chars": ["嗡", "嗡", "嗡"]}\n'
        ']\n'
        'Each Chinese character must be a separate element in the array. Never invent text.';

    for (int i = 0; i < finalTextBoxes.length; i++) {
      if (i > 0) {
        onLog?.call('⏳ 節流保護 (Rate Limiting)，等待 20 秒...');
        await Future.delayed(const Duration(seconds: 20));
      }

      onLog?.call('▶️ 處理 Chunk ${i + 1} / ${finalTextBoxes.length}');
      
      String chunkBase64 = _processImageChunk(decodedImage, finalTextBoxes[i], rotation);
      if (chunkBase64.isEmpty) continue;

      bool success = false;
      List<Map<String, dynamic>> chunkBlocks = [];

      try {
        final response = await _executeWithFallback(
          dio: dio,
          topModels: topModels,
          apiKey: apiKey,
          data: {
            "contents": [
              {
                "role": "user",
                "parts": [
                  {"text": systemInstruction},
                  {"inlineData": {"mimeType": "image/jpeg", "data": chunkBase64}}
                ]
              }
            ],
            "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
          },
          onLog: onLog
        );

        final text = response.data['candidates'][0]['content']['parts'][0]['text'] as String;
        if (text.trim().isEmpty || text.trim() == '[]') {
          throw Exception('模型偷懶回傳空值');
        }

        final jsonResult = jsonDecode(text);
        if (jsonResult is List) {
          for (var item in jsonResult) {
            if (item is Map) {
              final isTitle = item['is_title'] == true;
              final charsList = item['chars'] as List<dynamic>?;
              if (charsList != null && charsList.isNotEmpty) {
                chunkBlocks.add({
                  'block_type': isTitle ? 'TITLE' : 'STORY_TEXT',
                  'text': charsList.join('').trim()
                });
              }
            }
          }
        }
        success = true;
        onLog?.call('✅ Chunk ${i + 1} 辨識成功');
      } catch (e) {
        onLog?.call('❌ Chunk ${i + 1} 辨識失敗 ($e)');
      }

      if (!success) {
        chunkBlocks.add({
          'block_type': 'STORY_TEXT',
          'text': ' *(此段落讀取失敗)* '
        });
      }

      if (chunkBlocks.isNotEmpty) {
        yield {
          'isBook': true,
          'blocks': chunkBlocks,
          'chunkIndex': i,
          'totalChunks': finalTextBoxes.length
        };
      }
    }
  }

  /// TTS: 2-5-12-30 漸進式分段與停頓注入 (支援 TITLE 與書脊交界)
  static Future<void> generateAudioFromBlocks({
    required String apiKey,
    required List<Map<String, dynamic>> blocks,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    void Function(String)? onLog,
  }) async {
    if (blocks.isEmpty) return;
    final topModels = await _discoverTTSModel(apiKey, onLog: onLog);
    final dio = _createDio(onLog: onLog);
    final userCustomPrompt = StorageService.getPrompt().trim();
    
    // 1. 將 blocks 轉換為句子陣列，並注入停頓標記
    List<String> sentences = [];
    for (int i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final text = block['text'] as String? ?? '';
      if (text.isEmpty || text.contains('讀取失敗')) continue;

      if (block['block_type'] == 'TITLE') {
        sentences.add(text + '......'); // TITLE 後停頓
      } else {
        // 將故事文本依據標點符號切分成句子
        final splitted = text.split(RegExp(r'(?<=[。！？!?\n]+)'));
        sentences.addAll(splitted.where((s) => s.trim().isNotEmpty));
      }
      // 書脊處(或不同區塊交界處)的停頓
      if (i < blocks.length - 1) {
        sentences.add('......'); 
      }
    }

    if (sentences.isEmpty) return;

    // 2. 2-5-12-30 分段發送
    final chunkLimits = [2, 5, 12, 30];
    int currentLimitIdx = 0;
    int processedCount = 0;

    while (processedCount < sentences.length) {
      int limit = chunkLimits[currentLimitIdx];
      int endIndex = (processedCount + limit < sentences.length) 
          ? processedCount + limit 
          : sentences.length;
          
      String chunkText = sentences.sublist(processedCount, endIndex).join(' ');
      processedCount = endIndex;
      if (currentLimitIdx < chunkLimits.length - 1) {
        currentLimitIdx++;
      }

      if (chunkText.trim().replaceAll('.', '').isEmpty) continue;

      final dynamicPrompt = "請遵守以下客製化要求：\n$userCustomPrompt\n\n要朗讀的文字如下（請直接以原文語言朗讀，遇到 ...... 請停頓）：\n$chunkText";
      final requestPayload = {
        "contents": [
          {"role": "user", "parts": [{"text": dynamicPrompt}]}
        ],
        "generationConfig": {"responseModalities": ["AUDIO"]}
      };

      try {
        final response = await _executeWithFallback(
          dio: dio, topModels: topModels, apiKey: apiKey, data: requestPayload, onLog: onLog
        );
        
        final data = response.data as Map<String, dynamic>;
        final candidates = data['candidates'] as List<dynamic>?;
        if (candidates == null || candidates.isEmpty) throw Exception('API 回傳格式錯誤 (candidates 為空)');
        final content = candidates[0]['content'];
        final parts = content['parts'] as List<dynamic>?;
        if (parts == null || parts.isEmpty) throw Exception('API 回傳格式錯誤 (parts 為空)');

        for (var part in parts) {
          if (part['inlineData'] != null && part['inlineData']['data'] != null) {
            final mimeType = part['inlineData']['mimeType'] as String;
            final base64Data = part['inlineData']['data'] as String;
            onAudioReceived(base64Decode(base64Data), mimeType);
            break;
          }
        }
      } catch (e) {
        onLog?.call('❌ TTS Chunk 語音生成失敗: $e');
      }
    }
  }

  static void cancelRequest() {
    _cancelToken?.cancel('使用者取消');
    _cancelToken = null;
  }
}
