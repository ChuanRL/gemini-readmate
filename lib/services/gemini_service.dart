import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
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
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 120),
    ));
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

  static String _processImageChunk(img.Image rotatedImage, List<int> box) {
    int padding = 25;
    int ymin = (box[0] - padding).clamp(0, rotatedImage.height);
    int xmin = (box[1] - padding).clamp(0, rotatedImage.width);
    int ymax = (box[2] + padding).clamp(0, rotatedImage.height);
    int xmax = (box[3] + padding).clamp(0, rotatedImage.width);

    int w = xmax - xmin;
    int h = ymax - ymin;
    if (w <= 0 || h <= 0) return ""; 

    // 1. 裁切 (直接從已轉正的影像裁切)
    img.Image cropped = img.copyCrop(rotatedImage, x: xmin, y: ymin, width: w, height: h);

    // 2. 限制最大邊長 1920 (保留高畫質以利精準 OCR)
    const int maxDimension = 1920;
    if (cropped.width > maxDimension || cropped.height > maxDimension) {
      if (cropped.width > cropped.height) {
        cropped = img.copyResize(cropped, width: maxDimension);
      } else {
        cropped = img.copyResize(cropped, height: maxDimension);
      }
    }

    // 3. 神級影像前處理 (Adobe Scan 等級 + OCR 斷筆救星)
    
    // 3-1. HSV 降噪與【暗部保護】(去除高飽和度插圖，保護邊緣色散)
    for (var p in cropped) {
      num r = p.r;
      num g = p.g;
      num b = p.b;
      num maxC = math.max(r, math.max(g, b));
      num minC = math.min(r, math.min(g, b));
      double s = maxC == 0 ? 0 : (maxC - minC) / maxC;
      num v = maxC; // HSV 的 V 即為 RGB 的最大值
      
      // 飽和度高且不是暗色的才當作插圖漂白
      if (s > 0.35 && v > 120) {
        p.setRgb(255, 255, 255); 
      }
    }

    // 3-2. 灰階化
    var grayImage = img.grayscale(cropped);

    // 3-3. 快速背景估計 (降採樣 -> 模糊 -> 升採樣)
    int smallWidth = grayImage.width ~/ 4;
    if (smallWidth == 0) smallWidth = 1;
    var smallImage = img.copyResize(grayImage, width: smallWidth);
    var bgSmall = img.gaussianBlur(smallImage, radius: 4);
    var backgroundMap = img.copyResize(bgSmall, width: grayImage.width, height: grayImage.height);

    // 3-4. 背景除法與【柔和截斷】
    for (int y = 0; y < grayImage.height; y++) {
      for (int x = 0; x < grayImage.width; x++) {
        num orig = grayImage.getPixel(x, y).r;
        
        // 提亮背景，防止光暈反噬吃掉細筆劃
        num bg = backgroundMap.getPixel(x, y).r + 30; 
        if (bg > 255) bg = 255;
        if (bg == 0) bg = 1; 
        
        num result = (orig / bg) * 255.0;
        
        // 放寬截斷條件，保留過渡邊緣
        if (result > 190) { 
          result = 255;
        } else if (result < 120) { 
          result = 0;
        }
        
        grayImage.setPixelRgba(x, y, result, result, result, 255);
      }
    }

    // 3-5. 【關鍵 OCR 救星】：字體加粗 (黑點擴張 / 最小值濾波 / Erosion)
    var finalImage = grayImage.clone();
    for (int y = 1; y < grayImage.height - 1; y++) {
      for (int x = 1; x < grayImage.width - 1; x++) {
        // 只要當前像素不是純白，我們就檢查它周圍
        if (grayImage.getPixel(x, y).r > 0) {
          // 取得周圍十字形 4 個像素的值
          num top = grayImage.getPixel(x, y - 1).r;
          num bottom = grayImage.getPixel(x, y + 1).r;
          num left = grayImage.getPixel(x - 1, y).r;
          num right = grayImage.getPixel(x + 1, y).r;
          
          // 如果周圍有任何一個像素是純黑色 (0)，就把當前像素也染黑
          if (top == 0 || bottom == 0 || left == 0 || right == 0) {
             finalImage.setPixelRgba(x, y, 0, 0, 0, 255);
          }
        }
      }
    }

    final bytes = img.encodeJpg(finalImage, quality: 90);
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
      'You are an expert OCR and document layout parser. Analyze this raw camera photo of a book spread.\n'
      'BEFORE extracting coordinates, you must analyze the layout, language, and binding direction.\n'
      'For English, Horizontal Chinese: Read Left-to-Right (Binding: Left-to-Right). First page is Left.\n'
      'For Vertical Chinese, Japanese: Read Top-to-Bottom, Right-to-Left (Binding: Right-to-Left). First page is Right.\n'
      'For Arabic, Hebrew: Read Right-to-Left (Binding: Right-to-Left). First page is Right.\n'
      'You MUST return the pages array STRICTLY ordered by the human reading sequence (Page 1 first, Page 2 second). Within each page, text_blocks MUST be ordered in the exact sequence a human would read them.\n'
      'Return EXACTLY this JSON structure:\n'
      '{\n'
      '  "model_max_x": 1000, "model_max_y": 1000, "model_min_x": 0, "model_min_y": 0, // MUST return the absolute min/max coordinate values your model uses for bounding boxes\n'
      '  "layout_analysis": {\n'
      '    "dominant_language": "string",\n'
      '    "text_direction": "horizontal-ltr | horizontal-rtl | vertical-rtl",\n'
      '    "book_binding_direction": "left-to-right | right-to-left",\n'
      '    "first_page_position_in_image": "left_side | right_side"\n'
      '  },\n'
      '  "text_upward_edge": "top | bottom | left | right", // CRITICAL: Look at the text in the image. Which edge of the original image does the TOP of the text point towards?\n'
      '  "pages": [\n'
      '    {\n'
      '      "reading_order": 1,\n'
      '      "position_in_image": "left_side | right_side",\n'
      '      "box": [ymin, xmin, ymax, xmax],\n'
      '      "text_blocks": [\n'
      '        {\n'
      '          "block_sequence": 1,\n'
      '          "box": [ymin, xmin, ymax, xmax]\n'
      '        }\n'
      '        // CRITICAL: Return MULTIPLE tight bounding boxes per page if necessary.\n'
      '        // Enclose ONLY the text paragraphs or titles. ABSOLUTELY DO NOT enclose illustrations.\n'
      '      ]\n'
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

    String textUpwardEdge = layoutJson['text_upward_edge']?.toString().toLowerCase() ?? 'top';
    int rotation = 0;
    if (textUpwardEdge == 'bottom') rotation = 180;
    else if (textUpwardEdge == 'right') rotation = 270;
    else if (textUpwardEdge == 'left') rotation = 90;

    int modelMaxX = layoutJson['model_max_x'] ?? 1000;
    int modelMaxY = layoutJson['model_max_y'] ?? 1000;
    int modelMinX = layoutJson['model_min_x'] ?? 0;
    int modelMinY = layoutJson['model_min_y'] ?? 0;
    
    List<dynamic> pages = layoutJson['pages'] ?? [];

    onLog?.call('🔄 [Phase 2] 本機準備裁切... (文字朝向邊緣: $textUpwardEdge, 將旋轉 $rotation 度)');

    final Uint8List imageBytes = base64Decode(base64Jpeg);
    img.Image? decodedImage = img.decodeImage(imageBytes);
    if (decodedImage == null) return;
    
    // 不轉正！使用相機最原始的解析度
    int origH = decodedImage.height;
    int origW = decodedImage.width;
    
    double scaleX = origW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
    double scaleY = origH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

    // 解析頁面並找出最大面積
    double maxPageArea = 0;
    for (var p in pages) {
      if (p['box'] != null && p['box'].length == 4) {
        var b = p['box'];
        double area = ((b[2] - b[0]) * (b[3] - b[1])).toDouble();
        if (area > maxPageArea) maxPageArea = area;
      }
    }
    
    // 依據 reading_order 排序頁面
    pages.sort((a, b) {
      int orderA = a['reading_order'] ?? 0;
      int orderB = b['reading_order'] ?? 0;
      return orderA.compareTo(orderB);
    });

    List<List<int>> modelTextBoxes = [];
    
    for (var p in pages) {
      if (p['box'] != null && p['box'].length == 4) {
        var b = p['box'];
        double area = ((b[2] - b[0]) * (b[3] - b[1])).toDouble();
        if (area >= maxPageArea * 0.7) {
          // 這是有效頁面，提取 text_blocks
          List<dynamic> blocks = p['text_blocks'] ?? [];
          // 依據 block_sequence 排序文字區塊
          blocks.sort((a, b) {
            int seqA = a['block_sequence'] ?? 0;
            int seqB = b['block_sequence'] ?? 0;
            return seqA.compareTo(seqB);
          });
          
          for (var tb in blocks) {
            if (tb['box'] != null && tb['box'].length == 4) {
              modelTextBoxes.add(List<int>.from(tb['box']));
            }
          }
        }
      }
    }
    
    if (modelTextBoxes.isEmpty) {
        onLog?.call('⚠️ 尋標完全失敗，保留全圖');
        modelTextBoxes.add([modelMinY, modelMinX, modelMaxY, modelMaxX]);
    }
    
    // 實體圖片旋轉
    img.Image rotatedImage = rotation != 0 ? img.copyRotate(decodedImage, angle: rotation) : decodedImage;
    int rotW = rotatedImage.width;
    int rotH = rotatedImage.height;

    double rad = rotation * math.pi / 180.0;
    double cosA = math.cos(rad);
    double sinA = math.sin(rad);
    
    double cxOrig = origW / 2.0;
    double cyOrig = origH / 2.0;
    double cxRot = rotW / 2.0;
    double cyRot = rotH / 2.0;

    List<int> transformAndRotateBox(List<int> box) {
      // 1. 映射回原始真實像素
      int ymin = ((box[0] - modelMinY) * scaleY).toInt();
      int xmin = ((box[1] - modelMinX) * scaleX).toInt();
      int ymax = ((box[2] - modelMinY) * scaleY).toInt();
      int xmax = ((box[3] - modelMinX) * scaleX).toInt();
      
      if (rotation == 0) return [ymin, xmin, ymax, xmax];

      // 2. 繞中心點旋轉座標
      List<math.Point<double>> corners = [
        math.Point<double>(xmin.toDouble(), ymin.toDouble()),
        math.Point<double>(xmax.toDouble(), ymin.toDouble()),
        math.Point<double>(xmax.toDouble(), ymax.toDouble()),
        math.Point<double>(xmin.toDouble(), ymax.toDouble()),
      ];
      
      double minX = double.infinity, minY = double.infinity;
      double maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      
      for (var p in corners) {
        double dx = p.x - cxOrig;
        double dy = p.y - cyOrig;
        double nx = dx * cosA - dy * sinA;
        double ny = dx * sinA + dy * cosA;
        double finalX = nx + cxRot;
        double finalY = ny + cyRot;
        
        if (finalX < minX) minX = finalX;
        if (finalX > maxX) maxX = finalX;
        if (finalY < minY) minY = finalY;
        if (finalY > maxY) maxY = finalY;
      }
      return [minY.toInt(), minX.toInt(), maxY.toInt(), maxX.toInt()];
    }
    
    List<List<int>> finalTextBoxes = modelTextBoxes.map(transformAndRotateBox).toList();

    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${finalTextBoxes.length} 塊');
    
    final String systemInstruction = '你是嚴格的OCR，只將文字、標點符號辨識出來，如果是標題請用{title}標記。沒有文字請輸出「沒有找到文字喔」。';

    for (int i = 0; i < finalTextBoxes.length; i++) {
      if (i > 0) {
        onLog?.call('⏳ 節流保護 (Rate Limiting)，等待 5 秒...');
        await Future.delayed(const Duration(seconds: 5));
      }

      onLog?.call('▶️ 處理 Chunk ${i + 1} / ${finalTextBoxes.length}');
      
      String chunkBase64 = _processImageChunk(rotatedImage, finalTextBoxes[i]);
      if (chunkBase64.isEmpty) continue;

      // --- 偵錯用：將送給 OCR 的圖片儲存到 Download/unupload ---
      try {
        final dir = Directory('/storage/emulated/0/Download/unupload');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final file = File('${dir.path}/ocr_chunk_${DateTime.now().millisecondsSinceEpoch}_$i.jpg');
        await file.writeAsBytes(base64Decode(chunkBase64));
        onLog?.call('📁 已儲存 OCR 裁切圖: ${file.path}');
      } catch (e) {
        onLog?.call('⚠️ 無法儲存裁切圖: $e');
      }
      // --------------------------------------------------------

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

  /// TTS: 單純將文字轉為語音 (由外部控制分段與 JIT)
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
    
    // 1. 組合這一個 Chunk 的文字
    List<String> sentences = [];
    for (int i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final text = block['text'] as String? ?? '';
      if (text.isEmpty || text.contains('讀取失敗')) continue;
      sentences.add(text);
      if (block['block_type'] == 'TITLE' || i < blocks.length - 1) {
        sentences.add('...'); // 停頓標記
      }
    }

    if (sentences.isEmpty) return;
    String chunkText = sentences.join(' ');
    if (chunkText.trim().replaceAll('.', '').isEmpty) return;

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

    bool chunkSuccess = false;
    final baseUrl = _getBaseUrl();
    
    for (int m = 0; m < topModels.length; m++) {
      final modelName = topModels[m];
      try {
        final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
        final response = await dio.post(url.toString(), cancelToken: _cancelToken, data: requestPayload);
        
        final data = response.data as Map<String, dynamic>;
        final candidates = data['candidates'] as List<dynamic>?;
        if (candidates == null || candidates.isEmpty) throw Exception('API 回傳格式錯誤 (candidates 為空)');
        
        final content = candidates[0]['content'];
        if (content == null) {
          final finishReason = candidates[0]['finishReason'];
          throw Exception('被 API 拒絕生成 (FinishReason: $finishReason)');
        }
        
        final parts = content['parts'] as List<dynamic>?;
        if (parts == null || parts.isEmpty) throw Exception('API 回傳格式錯誤 (parts 為空)');

        bool audioFound = false;
        for (var part in parts) {
          if (part['inlineData'] != null && part['inlineData']['data'] != null) {
            final base64Data = part['inlineData']['data'] as String;
            final audioBytes = base64Decode(base64Data);
            
            // 轉換 RAW PCM 為 WAV
            final wavBytes = _addWavHeader(audioBytes, 24000, 1, 16);
            onAudioReceived(wavBytes, 'audio/wav');
            audioFound = true;
            break;
          }
        }
        
        if (!audioFound) {
          throw Exception('API 沒有回傳音訊，可能是回傳了純文字。');
        }
        
        chunkSuccess = true;
        break; // 成功，跳出模型降級迴圈
      } catch (e) {
        onLog?.call('⚠️ 模型 $modelName 語音生成失敗: $e');
        if (m < topModels.length - 1) {
          onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[m + 1]}');
        }
      }
    }
    
    if (!chunkSuccess) {
      onLog?.call('❌ TTS 所有可用模型皆失敗');
    }
  }

  static void cancelRequest() {
    _cancelToken?.cancel('使用者取消');
    _cancelToken = null;
  }
}
