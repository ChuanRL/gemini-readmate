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
    int padding = 25;
    int ymin = (box[0] - padding).clamp(0, originalImage.height);
    int xmin = (box[1] - padding).clamp(0, originalImage.width);
    int ymax = (box[2] + padding).clamp(0, originalImage.height);
    int xmax = (box[3] + padding).clamp(0, originalImage.width);

    int w = xmax - xmin;
    int h = ymax - ymin;
    if (w <= 0 || h <= 0) return ""; 

    // 1. 裁切 (使用原始未旋轉影像，配合還原後的真實像素座標)
    img.Image cropped = img.copyCrop(originalImage, x: xmin, y: ymin, width: w, height: h);

    // 2. 轉正 (支援任意角度)
    if (rotationAngle != 0) {
      cropped = img.copyRotate(cropped, angle: rotationAngle);
    }

    // 3. 限制最大邊長 1024 (確保只辨識目標文字)
    const int maxDimension = 1024;
    if (cropped.width > maxDimension || cropped.height > maxDimension) {
      if (cropped.width > cropped.height) {
        cropped = img.copyResize(cropped, width: maxDimension);
      } else {
        cropped = img.copyResize(cropped, height: maxDimension);
      }
    }

    // 4. Adobe Scan 級別光照校正與除干擾 (V10 參數)
    img.adjustColor(cropped, gamma: 1.8, contrast: 1.8, exposure: 0.1, saturation: 0.0);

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
      'You are an OCR and document layout parser. Analyze this raw camera photo of a book spread.\n'
      'Find the bounding boxes for the overall pages and the specific text blocks.\n'
      'Return EXACTLY this JSON structure:\n'
      '{\n'
      '  "full_image_box": [ymin, xmin, ymax, xmax], // MUST represent the max bounds of the entire image you see\n'
      '  "case_type": "A",\n'
      '  "rotation_angle": 90,\n'
      '  "spine_x": 500,\n'
      '  "reading_direction": "right-to-left",\n'
      '  "pages": [\n'
      '    { "page_side": "left", "box": [ymin, xmin, ymax, xmax] }\n'
      '  ],\n'
      '  "text_blocks": [\n'
      '    { "page_side": "left", "box": [ymin, xmin, ymax, xmax] }\n'
      '    // CRITICAL: Return exactly ONE single box per page that tightly encloses ALL text on that page, INCLUDING the story title AND the main paragraphs.\n'
      '    // Even if there is a gap between the title and the text, you MUST stretch the box to include BOTH.\n'
      '    // There should be exactly ONE text_block per physical page.\n'
      '    // EXCLUDE illustrations, page numbers, and desk mat.\n'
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

    String caseType = layoutJson['case_type'] ?? 'C';
    int rotation = layoutJson['rotation_angle'] ?? 0;
    String readingDir = layoutJson['reading_direction'] ?? 'right-to-left';
    List<dynamic> fullBoxRaw = layoutJson['full_image_box'] ?? [0, 0, 1000, 1000];
    List<dynamic> rawPages = layoutJson['pages'] ?? [];
    List<dynamic> rawBlocks = layoutJson['text_blocks'] ?? [];

    onLog?.call('🔄 [Phase 2] 本機準備裁切...');

    final Uint8List imageBytes = base64Decode(base64Jpeg);
    img.Image? decodedImage = img.decodeImage(imageBytes);
    if (decodedImage == null) return;

    int origH = decodedImage.height;
    int origW = decodedImage.width;
    
    int modelH = (fullBoxRaw[2] - fullBoxRaw[0]).toInt();
    if (modelH <= 0) modelH = 1000;
    int modelW = (fullBoxRaw[3] - fullBoxRaw[1]).toInt();
    if (modelW <= 0) modelW = 1000;

    List<int> transformBox(List<dynamic> box) {
      double yScale = origH / modelH;
      double xScale = origW / modelW;
      int ymin = ((box[0] - fullBoxRaw[0]) * yScale).toInt();
      int xmin = ((box[1] - fullBoxRaw[1]) * xScale).toInt();
      int ymax = ((box[2] - fullBoxRaw[0]) * yScale).toInt();
      int xmax = ((box[3] - fullBoxRaw[1]) * xScale).toInt();
      return [ymin, xmin, ymax, xmax];
    }
    
    List<List<int>> finalTextBoxes = [];

    // 1. 優先使用 text_blocks
    if (rawBlocks.isNotEmpty) {
      for (var b in rawBlocks) {
        if (b['box'] != null && b['box'].length == 4) {
          finalTextBoxes.add(transformBox(b['box']));
        }
      }
    }
    
    // 2. 如果沒有 text_blocks，Fallback 回實體頁面框 (pages)
    if (finalTextBoxes.isEmpty && rawPages.isNotEmpty) {
      onLog?.call('⚠️ 沒有發現純文字框，退回使用整頁裁切');
      for (var p in rawPages) {
         if (p['box'] != null && p['box'].length == 4) {
            finalTextBoxes.add(transformBox(p['box']));
         }
      }
    }
    
    // 3. 極端情況 Fallback (整張圖)
    if (finalTextBoxes.isEmpty) {
        onLog?.call('⚠️ 尋標完全失敗，保留全圖');
        finalTextBoxes.add([0, 0, origH, origW]);
    }
    
    // 4. 依照閱讀方向排序
    if (readingDir.toLowerCase() == 'right-to-left') {
        onLog?.call('🔄 偵測為直書排版 (右至左)，開始排序');
        finalTextBoxes.sort((a, b) => b[1].compareTo(a[1]));
    } else {
        onLog?.call('🔄 偵測為橫書排版 (左至右)，開始排序');
        finalTextBoxes.sort((a, b) => a[1].compareTo(b[1]));
    }

    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${finalTextBoxes.length} 塊');
    
    final String systemInstruction = '你是嚴格OCR，只辨識文字。遇到文章的標題請用{title}標示。\n'
        'CRITICAL: 絕對不要辨識或輸出「頁碼」(Page numbers)。請直接忽略角落或邊緣的孤立數字。\n'
        'Output the extracted text ONLY. Do NOT wrap it in JSON. Do NOT invent text. If there is no text, output exactly "沒有找到文字喔".';

    for (int i = 0; i < finalTextBoxes.length; i++) {
      if (i > 0) {
        onLog?.call('⏳ 節流保護 (Rate Limiting)，等待 5 秒...');
        await Future.delayed(const Duration(seconds: 5));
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
            "generationConfig": {"temperature": 0.0, "responseMimeType": "text/plain"}
          },
          onLog: onLog
        );

        final text = response.data['candidates'][0]['content']['parts'][0]['text'] as String;
        if (text.trim().isEmpty) {
          throw Exception('模型偷懶回傳空值');
        }

        chunkBlocks.add({
          'block_type': text.contains('{title}') ? 'TITLE' : 'STORY_TEXT',
          'text': text.replaceAll('{title}', '').trim()
        });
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

  static Uint8List _addWavHeader(Uint8List pcmData, int sampleRate, int channels, int bitDepth) {
    int byteRate = sampleRate * channels * (bitDepth ~/ 8);
    int dataSize = pcmData.length;
    int fileSize = dataSize + 36;
    
    final header = Uint8List(44);
    final bdata = ByteData.view(header.buffer);
    
    // "RIFF"
    header.setRange(0, 4, [82, 73, 70, 70]);
    bdata.setUint32(4, fileSize, Endian.little);
    // "WAVE"
    header.setRange(8, 12, [87, 65, 86, 69]);
    // "fmt "
    header.setRange(12, 16, [102, 109, 116, 32]);
    bdata.setUint32(16, 16, Endian.little); // subchunk1size (16 for PCM)
    bdata.setUint16(20, 1, Endian.little); // audioFormat (1 for PCM)
    bdata.setUint16(22, channels, Endian.little); // numChannels
    bdata.setUint32(24, sampleRate, Endian.little); // sampleRate
    bdata.setUint32(28, byteRate, Endian.little); // byteRate
    bdata.setUint16(32, channels * (bitDepth ~/ 8), Endian.little); // blockAlign
    bdata.setUint16(34, bitDepth, Endian.little); // bitsPerSample
    // "data"
    header.setRange(36, 40, [100, 97, 116, 97]);
    bdata.setUint32(40, dataSize, Endian.little);
    
    final result = BytesBuilder();
    result.add(header);
    result.add(pcmData);
    return result.toBytes();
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
        sentences.add(text + '...'); // TITLE 後停頓縮短
      } else {
        // 將故事文本依據標點符號切分成句子
        final splitted = text.split(RegExp(r'(?<=[。！？!?\n]+)'));
        sentences.addAll(splitted.where((s) => s.trim().isNotEmpty));
      }
      // 書脊處(或不同區塊交界處)的停頓
      if (i < blocks.length - 1) {
        sentences.add('...'); // 停頓縮短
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
            final base64Data = part['inlineData']['data'] as String;
            final audioBytes = base64Decode(base64Data);
            
            // 轉換 RAW PCM 為 WAV
            final wavBytes = _addWavHeader(audioBytes, 24000, 1, 16);
            onAudioReceived(wavBytes, 'audio/wav');
            
            // JIT Buffer 模擬播放等待，確保不會過快發送請求
            double estDuration = audioBytes.length / (24000.0 * 2.0);
            if (estDuration < 2.0) estDuration = 2.0;
            
            if (processedCount < sentences.length) {
              double sleepTime = estDuration - 2.0;
              if (sleepTime > 0) {
                onLog?.call('⏳ [JIT Buffer] 模擬播放中，等待 ${sleepTime.toStringAsFixed(2)} 秒後啟動下一個 Chunk...');
                await Future.delayed(Duration(milliseconds: (sleepTime * 1000).toInt()));
              }
            }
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
