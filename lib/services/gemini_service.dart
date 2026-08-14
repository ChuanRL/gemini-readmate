import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_native_image/flutter_native_image.dart';
import 'dart:io';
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

  static List<String> _processAllChunksInIsolate(Map<String, dynamic> args) {
    final Uint8List imageBytes = args['imageBytes']; // This is already the rotated high-res image
    final List<List<int>> boxes = args['boxes'];
    final int modelMinY = args['modelMinY'];
    final int modelMinX = args['modelMinX'];
    final int modelMaxY = args['modelMaxY'];
    final int modelMaxX = args['modelMaxX'];

    img.Image? decodedImage = img.decodeImage(imageBytes);
    if (decodedImage == null) return [];

    int origW = decodedImage.width;
    int origH = decodedImage.height;
    
    double scaleX = origW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
    double scaleY = origH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

    List<String> chunkBase64List = [];

    for (var box in boxes) {
      // 因為圖片已經轉正，Gemini 給的座標就是基於轉正後的圖片，直接依比例映射即可
      int yminOrig = ((box[0] - modelMinY) * scaleY).toInt();
      int xminOrig = ((box[1] - modelMinX) * scaleX).toInt();
      int ymaxOrig = ((box[2] - modelMinY) * scaleY).toInt();
      int xmaxOrig = ((box[3] - modelMinX) * scaleX).toInt();
      
      int padding = 25;
      yminOrig = (yminOrig - padding).clamp(0, origH);
      xminOrig = (xminOrig - padding).clamp(0, origW);
      ymaxOrig = (ymaxOrig + padding).clamp(0, origH);
      xmaxOrig = (xmaxOrig + padding).clamp(0, origW);

      int w = xmaxOrig - xminOrig;
      int h = ymaxOrig - yminOrig;
      if (w <= 0 || h <= 0) continue;

      img.Image cropped = img.copyCrop(decodedImage, x: xminOrig, y: yminOrig, width: w, height: h);

      // 6. Bradley-Roth 局部自適應二值化 (解決反光與保留注音)
      
      // 6-1. 轉灰階
      var grayImage = img.grayscale(cropped.clone());
      int cropWidth = grayImage.width;
      int cropHeight = grayImage.height;

      // 6-2. 建立積分圖 (Integral Image)
      List<int> integral = List<int>.filled(cropWidth * cropHeight, 0);
      
      for (int y = 0; y < cropHeight; y++) {
        int sum = 0;
        for (int x = 0; x < cropWidth; x++) {
          int pixelValue = grayImage.getPixel(x, y).r.toInt();
          sum += pixelValue;
          if (y == 0) {
            integral[y * cropWidth + x] = sum;
          } else {
            integral[y * cropWidth + x] = integral[(y - 1) * cropWidth + x] + sum;
          }
        }
      }

      // 6-3. Bradley-Roth 判定
      int s = cropWidth ~/ 8; 
      int s2 = s ~/ 2;
      double t = 0.12; 

      for (int y = 0; y < cropHeight; y++) {
        for (int x = 0; x < cropWidth; x++) {
          int x1 = (x - s2).clamp(0, cropWidth - 1);
          int x2 = (x + s2).clamp(0, cropWidth - 1);
          int y1 = (y - s2).clamp(0, cropHeight - 1);
          int y2 = (y + s2).clamp(0, cropHeight - 1);

          int count = (x2 - x1 + 1) * (y2 - y1 + 1);
          
          int sum = integral[y2 * cropWidth + x2];
          if (x1 > 0 && y1 > 0) sum += integral[(y1 - 1) * cropWidth + (x1 - 1)];
          if (y1 > 0) sum -= integral[(y1 - 1) * cropWidth + x2];
          if (x1 > 0) sum -= integral[y2 * cropWidth + (x1 - 1)];

          int mean = sum ~/ count;
          int pixelValue = grayImage.getPixel(x, y).r.toInt();

          if (pixelValue < (mean * (1.0 - t))) {
            grayImage.setPixelRgba(x, y, 0, 0, 0, 255);
          } else {
            grayImage.setPixelRgba(x, y, 255, 255, 255, 255);
          }
        }
      }
      var finalImage = grayImage;

      final bytes = img.encodeJpg(finalImage, quality: 90);
      chunkBase64List.add(base64Encode(bytes));
    }
    
    return chunkBase64List;
  }

  static Stream<Map<String, dynamic>> extractTextFromImageStream({
    required String apiKey,
    required String imagePath,
    bool isFullPage = true,
    void Function(String)? onLog,
  }) async* {
    final topModels = await _discoverFlashModel(apiKey, onLog: onLog);
    _cancelToken = CancelToken();
    final dio = _createDio(onLog: onLog);

    onLog?.call('🔄 [Phase 1] Pre-Rotation: 偵測圖片旋轉角度...');
    
    final phase1Instruction = 
      'Analyze this image of a book page. Determine the exact clockwise rotation needed to make the text perfectly upright and readable. Output a JSON with a single key `rotation_degrees` (integer 0-359).';

    int rotation = 0;
    try {
      final p1Response = await _executeWithFallback(
        dio: dio,
        topModels: ['models/gemini-3.5-flash-lite', ...topModels],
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
      final layoutJson = jsonDecode(text);
      rotation = layoutJson['rotation_degrees'] ?? 0;
    } catch (e) {
      onLog?.call('⚠️ [Phase 1] 測量角度失敗，預設不旋轉: $e');
    }

    onLog?.call('🔄 [Phase 1.5] 原生 Proxy Image 降維轉正中... (旋轉 $rotation 度)');
    
    // 透過原生的 FlutterNativeImage 生成 Proxy，不載入 Dart RAM
    ImageProperties properties = await FlutterNativeImage.getImageProperties(imagePath);
    int origW = properties.width ?? 1000;
    int origH = properties.height ?? 1000;
    
    // 計算縮放以確保最大邊長不超過 1920
    int targetW = origW;
    int targetH = origH;
    if (origW > 1920 || origH > 1920) {
      if (origW > origH) {
        targetW = 1920;
        targetH = (origH * (1920 / origW)).toInt();
      } else {
        targetH = 1920;
        targetW = (origW * (1920 / origH)).toInt();
      }
    }
    
    File proxyFile = await FlutterNativeImage.compressImage(
      imagePath, 
      quality: 85,
      targetWidth: targetW,
      targetHeight: targetH
    );
    
    // 將 Proxy Image 轉正 (1920 尺寸在 Dart 中轉正大約只佔 14MB，安全不會 OOM)
    final Uint8List proxyBytes = await proxyFile.readAsBytes();
    final String rotatedBase64 = await Isolate.run(() {
       img.Image? decoded = img.decodeImage(proxyBytes);
       if (decoded == null) return base64Encode(proxyBytes);
       if (rotation != 0) {
         decoded = img.copyRotate(decoded, angle: rotation);
       }
       return base64Encode(img.encodeJpg(decoded, quality: 85));
    });

    onLog?.call('🔄 [Phase 2] OCR Layout: 精準分析排版與框選...');
    // --- 這裡會送出 phase2Instruction --- 
    Map<String, dynamic> layoutJson = {};
    try {
      final p2Response = await _executeWithFallback(
        dio: dio,
        topModels: topModels,
        apiKey: apiKey,
        data: {
          "contents": [
            {
              "role": "user",
              "parts": [
                {"text": phase2Instruction},
                {"inlineData": {"mimeType": "image/jpeg", "data": rotatedBase64}}
              ]
            }
          ],
          "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p2Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      layoutJson = jsonDecode(text);
    } catch (e) {
      onLog?.call('⚠️ [Phase 2] Layout 失敗: $e');
      yield {'isBook': false, 'text': ''};
      return;
    }

    String bindingDirection = layoutJson['layout_analysis']?['binding_direction']?.toString().toLowerCase() ?? 'ltr';

    int modelMaxX = layoutJson['model_max_x'] ?? 1000;
    int modelMaxY = layoutJson['model_max_y'] ?? 1000;
    int modelMinX = layoutJson['model_min_x'] ?? 0;
    int modelMinY = layoutJson['model_min_y'] ?? 0;
    
    List<dynamic> pages = layoutJson['pages'] ?? [];

    double maxPageArea = 0;
    for (var p in pages) {
      if (p['box'] != null && p['box'].length == 4) {
        var b = p['box'];
        double area = ((b[2] - b[0]) * (b[3] - b[1])).toDouble();
        if (area > maxPageArea) maxPageArea = area;
      }
    }
    
    pages.sort((a, b) {
      double getCenterX(dynamic page) {
        if (page['box'] != null && page['box'].length == 4) {
          return (page['box'][1] + page['box'][3]) / 2.0;
        }
        return 0;
      }
      double cxA = getCenterX(a);
      double cxB = getCenterX(b);
      
      if (bindingDirection == 'rtl') {
        return cxB.compareTo(cxA); 
      } else {
        return cxA.compareTo(cxB);
      }
    });

    List<List<int>> modelTextBoxes = [];
    
    for (var p in pages) {
      if (p['box'] != null && p['box'].length == 4) {
        var b = p['box'];
        double area = ((b[2] - b[0]) * (b[3] - b[1])).toDouble();
        if (area >= maxPageArea * 0.7) {
          List<dynamic> blocks = p['text_blocks'] ?? [];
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

    onLog?.call('🔄 [Phase 2.5] 座標反向映射與原生高解析裁切中 (Zero-Copy 磁碟裁切)...');
    
    // 計算虛擬轉正後的 4K 解析度 (Rotated Orig)
    int rotOrigW = origW;
    int rotOrigH = origH;
    if (rotation == 90 || rotation == 270) {
       rotOrigW = origH;
       rotOrigH = origW;
    }
    
    double scaleX = rotOrigW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
    double scaleY = rotOrigH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

    List<String> processedChunks = [];
    
    for (var box in modelTextBoxes) {
       // 1. 將 Gemini 的 0~1000 比例，投射到「轉正後的 4K 解析度」
       int yminRot = ((box[0] - modelMinY) * scaleY).toInt();
       int xminRot = ((box[1] - modelMinX) * scaleX).toInt();
       int ymaxRot = ((box[2] - modelMinY) * scaleY).toInt();
       int xmaxRot = ((box[3] - modelMinX) * scaleX).toInt();
       
       int padding = 50; // 原圖大，留多一點邊緣
       yminRot = (yminRot - padding).clamp(0, rotOrigH);
       xminRot = (xminRot - padding).clamp(0, rotOrigW);
       ymaxRot = (ymaxRot + padding).clamp(0, rotOrigH);
       xmaxRot = (xmaxRot + padding).clamp(0, rotOrigW);
       
       // 2. 將「轉正後的 4K 解析度」座標，反推回「原始未旋轉 4K 解析度」的絕對座標
       int xminOrig = 0, yminOrig = 0, xmaxOrig = 0, ymaxOrig = 0;
       
       if (rotation == 0) {
          xminOrig = xminRot; yminOrig = yminRot;
          xmaxOrig = xmaxRot; ymaxOrig = ymaxRot;
       } else if (rotation == 90) {
          yminOrig = xminRot;
          ymaxOrig = xmaxRot;
          xminOrig = rotOrigH - ymaxRot;
          xmaxOrig = rotOrigH - yminRot;
       } else if (rotation == 180) {
          xminOrig = rotOrigW - xmaxRot;
          xmaxOrig = rotOrigW - xminRot;
          yminOrig = rotOrigH - ymaxRot;
          ymaxOrig = rotOrigH - yminRot;
       } else if (rotation == 270) {
          xminOrig = yminRot;
          xmaxOrig = ymaxRot;
          yminOrig = rotOrigW - xmaxRot;
          ymaxOrig = rotOrigW - xminRot;
       }
       
       // 3. 原生層局部裁切 (Native Crop) 避開 Dart OOM
       int cropW = xmaxOrig - xminOrig;
       int cropH = ymaxOrig - yminOrig;
       if (cropW <= 0 || cropH <= 0) continue;
       
       File croppedFile = await FlutterNativeImage.cropImage(
         imagePath, 
         xminOrig, yminOrig, cropW, cropH
       );
       
       final Uint8List croppedBytes = await croppedFile.readAsBytes();
       
       // 4. 將小塊高解析圖傳入 Isolate 進行轉正、USM、Sauvola 與閉運算
       final processedBase64 = await Isolate.run(() => _processSmallChunkInIsolate({
          'imageBytes': croppedBytes,
          'rotation': rotation
       }));
       if (processedBase64.isNotEmpty) {
          processedChunks.add(processedBase64);
       }
       
       // 刪除暫存裁切檔
       if (await croppedFile.exists()) {
           await croppedFile.delete();
       }
    }

    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列 啟動異步 OCR 佇列 啟動異步 OCR 佇列，共 ${processedChunks.length} 塊');
    
    final String systemInstruction = 
      '你是一個精準的文字轉錄 OCR 引擎。\\n\\n'
      '【執行規則】\\n'
      '1. 【只】辨識主要正文與標點符號。\\n'
      '2. 【只】對標題加上標籤：{title}標題內容{title}。\\n'
      '3. 【只】輸出肉眼可見的字符，嚴禁腦補、修復、翻譯或總結。\\n\\n'
      '【強制忽略（直接視為空白）】\\n'
      '* 所有發音輔助標記（如中文注音/拼音、英文音標/上標、阿拉伯文 Harakat/動符/變音符號）。\\n'
      '* 所有非文字元素（插圖、花紋、頁碼、框線）。';

    for (int i = 0; i < processedChunks.length; i++) {
      if (i > 0) {
        onLog?.call('⏳ 節流保護 (Rate Limiting)，等待 5 秒...');
        await Future.delayed(const Duration(seconds: 5));
      }

      onLog?.call('▶️ 處理 Chunk ${i + 1} / ${processedChunks.length}');
      
      String chunkBase64 = processedChunks[i];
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
            "system_instruction": {
              "parts": [
                {"text": systemInstruction}
              ]
            },
            "contents": [
              {
                "role": "user",
                "parts": [
                  {"inlineData": {"mimeType": "image/jpeg", "data": chunkBase64}}
                ]
              }
            ],
            "generationConfig": {
              "temperature": 0.0,
              "topP": 1.0,
              "topK": 1,
              "responseMimeType": "text/plain"
            }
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
          'totalChunks': processedChunks.length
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
      int retries = 0;
      bool modelSuccess = false;
      
      while (retries < 2 && !modelSuccess) {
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
          modelSuccess = true;
          break; // 成功，跳出 retry 迴圈
        } catch (e) {
          if (e.toString().contains('429') && retries == 0) {
            onLog?.call('⚠️ 模型 $modelName 遭遇 429 Rate Limit，等待 5 秒後重試...');
            await Future.delayed(const Duration(seconds: 5));
            retries++;
            continue;
          }
          onLog?.call('⚠️ 模型 $modelName 語音生成失敗: $e');
          break; // 失敗，跳出 retry 迴圈
        }
      }
      
      if (chunkSuccess) break; // 成功，跳出模型降級迴圈
      
      if (m < topModels.length - 1) {
        onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[m + 1]}');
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
