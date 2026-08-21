import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:async';
import 'package:image/image.dart' as img;

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class CropService {
  static FutureOr<R> Function() _createTask<T, R>(T payload, R Function(T) handler) {
    return () => handler(payload);
  }

  static Map<String, dynamic> _isolatePhase15(Map<String, dynamic> args) {
    final String imagePath = args['imagePath'];
    final int rotation = args['rotation'];
    
    final bytes = File(imagePath).readAsBytesSync();
    var decoded = img.decodeImage(bytes);
    if (decoded == null) return {'base64': '', 'w': 1000, 'h': 1000};
    
    if (rotation != 0) {
      decoded = img.copyRotate(decoded, angle: rotation);
    }
    
    int origW = decoded.width;
    int origH = decoded.height;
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
    
    var proxy = img.copyResize(decoded, width: targetW, height: targetH);
    final proxyJpg = img.encodeJpg(proxy, quality: 85);
    return {
      'base64': base64Encode(proxyJpg),
      'w': origW,
      'h': origH,
    };
  }

  static List<String> _isolatePhase25(Map<String, dynamic> args) {
    final String imagePath = args['imagePath'];
    final List<List<int>> modelTextBoxes = args['modelTextBoxes'];
    final int rotOrigH = args['rotOrigH'];
    final int rotOrigW = args['rotOrigW'];
    final int rotation = args['rotation'];

    final bytes = File(imagePath).readAsBytesSync();
    var decoded = img.decodeImage(bytes);
    if (decoded == null) return [];
    
    if (rotation != 0) {
      decoded = img.copyRotate(decoded, angle: rotation);
    }
    
    int modelMaxX = 1000;
    int modelMinX = 0;
    int modelMaxY = 1000;
    int modelMinY = 0;
    
    double scaleX = rotOrigW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
    double scaleY = rotOrigH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

    List<String> chunks = [];
    
    for (var box in modelTextBoxes) {
       int yminRot = ((box[0] - modelMinY) * scaleY).toInt();
       int xminRot = ((box[1] - modelMinX) * scaleX).toInt();
       int ymaxRot = ((box[2] - modelMinY) * scaleY).toInt();
       int xmaxRot = ((box[3] - modelMinX) * scaleX).toInt();
       
       int padY = (rotOrigH * 0.05).toInt();
       int padX = (rotOrigW * 0.05).toInt();
       
       yminRot = (yminRot - padY).clamp(0, rotOrigH);
       xminRot = (xminRot - padX).clamp(0, rotOrigW);
       ymaxRot = (ymaxRot + padY).clamp(0, rotOrigH);
       xmaxRot = (xmaxRot + padX).clamp(0, rotOrigW);
       
       int cropW = xmaxRot - xminRot;
       int cropH = ymaxRot - yminRot;
       if (cropW <= 0 || cropH <= 0) continue;
       
       var cropped = img.copyCrop(decoded, x: xminRot, y: yminRot, width: cropW, height: cropH);
       chunks.add(base64Encode(img.encodeJpg(cropped, quality: 90)));
    }
    return chunks;
  }

  static Future<CropResult> performLayoutAndCrop({
    required String imagePath,
    required RotationResult rotationResult,
    required String apiKey,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async {
    onLog?.call('🔄 [Phase 1.5] 大方讀入整圖並生成 Proxy Image (旋轉 ${rotationResult.degrees} 度)...');
    
    final Map<String, dynamic> proxyData = await Isolate.run(_createTask({
      'imagePath': imagePath,
      'rotation': rotationResult.degrees,
    }, _isolatePhase15));
    
    final String rotatedBase64 = proxyData['base64'];
    final int rotOrigW = proxyData['w'];
    final int rotOrigH = proxyData['h'];

    if (rotatedBase64.isEmpty) {
      throw Exception('Phase 1.5 圖片解碼失敗');
    }

    onLog?.call('🔄 [Phase 2] OCR Layout: 取得精細的段落資訊...');
    
    final String phase2InstructionText = '''Task: Document Layout Analysis & Text Block Extraction

Act as an expert OCR layout engine like Adobe Scan or Microsoft OneNote. Identify all structural text blocks on this image and determine their correct reading order.

[Layout Analysis Rules]
1. Simple Grouping: Merge headings and titles into the exact same bounding box as their corresponding body paragraphs. Keep all related text unified in one large block.
2. Generous Boundaries: Draw spacious boxes that wrap the whole text area. Include nearby illustrations inside the box to keep the text block simple and whole.
3. Logical Slicing: Draw distinct bounding boxes only when text is separated by distinct columns, wide gaps, or large illustrations.
4. Reading Sequence: Order the text blocks to follow the natural reading flow. Rely on visible printed page numbers to decide the sequence, starting from the lowest page number.
5. Language Agnostic: The text could be any language, orientation (horizontal/vertical), or reading direction (left-to-right, right-to-left). Adapt your layout logic to the inherent flow of the detected script.
6. Complete Paragraphs Only: Draw bounding boxes exclusively for fully visible, complete paragraphs.

[Output Format]
Respond ONLY with JSON using coordinate ranges 0 to 1000.
{
  "layout_analysis": { "detected_language_layout": "<direction>" },
  "text_clusters": [
    {
      "cluster_sequence": 1,
      "box": [ymin, xmin, ymax, xmax],
      "reason": "<explain your reasoning>"
    }
  ]
}''';

    final dio = GeminiApiClient.createDio(onLog: onLog);
    final p2Response = await GeminiApiClient.executeWithFallback(
      dio: dio,
      topModels: topModels,
      apiKey: apiKey,
      data: {
        "contents": [
          {
            "role": "user",
            "parts": [
              {"text": phase2InstructionText},
              {"inlineData": {"mimeType": "image/jpeg", "data": rotatedBase64}}
            ]
          }
        ],
        "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
      },
      onLog: onLog,
    );

    final text = p2Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
    onLog?.call('🔍 [DEBUG Phase 2 JSON]: $text'); // 新增 Debug 輸出
    final layoutJson = jsonDecode(text);
    final clusters = layoutJson['text_clusters'] as List<dynamic>? ?? [];
    final direction = layoutJson['layout_analysis']?['detected_language_layout'] ?? 'unknown';

    clusters.sort((a, b) {
      int seqA = (a['cluster_sequence'] as num?)?.toInt() ?? 999;
      int seqB = (b['cluster_sequence'] as num?)?.toInt() ?? 999;
      return seqA.compareTo(seqB);
    });

    List<List<int>> modelTextBoxes = [];
    for (var cluster in clusters) {
      if (cluster['box'] != null) {
        List<dynamic> b = cluster['box'];
        if (b.length == 4) {
          modelTextBoxes.add([
            (b[0] as num).toInt(),
            (b[1] as num).toInt(),
            (b[2] as num).toInt(),
            (b[3] as num).toInt()
          ]);
        }
      }
    }

    if (modelTextBoxes.isEmpty) {
      onLog?.call('⚠️ Layout 模型未回傳任何區塊，預設全圖裁切');
      modelTextBoxes.add([0, 0, 1000, 1000]);
    } else {
      onLog?.call('✅ Layout 解析完成，共切出 ${modelTextBoxes.length} 個區塊。');
      for (int i = 0; i < modelTextBoxes.length; i++) {
        onLog?.call('   - Box ${i + 1}: ${modelTextBoxes[i]}');
      }
    }

    onLog?.call('🔄 [Phase 2.5] 進行 ${modelTextBoxes.length} 個區塊的高解析度原圖裁切...');
    
    final List<String> processedChunks = await Isolate.run(_createTask({
      'imagePath': imagePath,
      'modelTextBoxes': modelTextBoxes,
      'rotOrigH': rotOrigH,
      'rotOrigW': rotOrigW,
      'rotation': rotationResult.degrees,
    }, _isolatePhase25));

    if (processedChunks.isEmpty) {
      throw Exception('Phase 2.5 裁切失敗');
    }
    
    return CropResult(chunkBase64List: processedChunks);
  }
}
