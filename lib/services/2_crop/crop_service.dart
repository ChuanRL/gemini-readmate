import 'dart:typed_data';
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
    final Uint8List bytes = args['imageBytes'];
    final int rotation = args['rotation'];
    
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
    final Uint8List bytes = args['imageBytes'];
    final List<List<int>> modelTextBoxes = args['modelTextBoxes'];
    final int rotOrigH = args['rotOrigH'];
    final int rotOrigW = args['rotOrigW'];
    final int rotation = args['rotation'];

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
       
       int padY = (rotOrigH * 0.02).toInt();
       int padX = (rotOrigW * 0.02).toInt();
       
       yminRot = (yminRot - padY).clamp(0, rotOrigH);
       xminRot = (xminRot - padX).clamp(0, rotOrigW);
       ymaxRot = (ymaxRot + padY).clamp(0, rotOrigH);
       xmaxRot = (xmaxRot + padX).clamp(0, rotOrigW);
       
       int cropW = xmaxRot - xminRot;
       int cropH = ymaxRot - yminRot;
       if (cropW <= 0 || cropH <= 0) continue;
       
       var cropped = img.copyCrop(decoded, x: xminRot, y: yminRot, width: cropW, height: cropH);
       
       if (cropped.width > 1920 || cropped.height > 1920) {
         if (cropped.width > cropped.height) {
           cropped = img.copyResize(cropped, width: 1920);
         } else {
           cropped = img.copyResize(cropped, height: 1920);
         }
       }
       
       chunks.add(base64Encode(img.encodeJpg(cropped, quality: 80)));
    }
    return chunks;
  }

  static Future<CropResult> performLayoutAndCrop({
    required Uint8List imageBytes,
    required RotationResult rotationResult,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async {
    onLog?.call('⏳ [Phase 1.5] 產生 Proxy Image (轉 ${rotationResult.degrees} 度)...');
    
    final Map<String, dynamic> proxyData = await Isolate.run(_createTask({
      'imageBytes': imageBytes,
      'rotation': rotationResult.degrees,
    }, _isolatePhase15));
    
    final String rotatedBase64 = proxyData['base64'];
    final int rotOrigW = proxyData['w'];
    final int rotOrigH = proxyData['h'];

    if (rotatedBase64.isEmpty) {
      throw Exception('Phase 1.5 影像解碼失敗');
    }

    onLog?.call('⏳ [Phase 2] OCR Layout: 取得排版資訊...');
    
    final String phase2InstructionText = '''Role: Expert OCR Layout Engine
Task: Extract bounding boxes for text blocks and sort them by correct reading sequence.

[Execution Rules]
1. Establish Boundaries: Pay attention to column direction. Treat distinct columns as completely separate regions. Stop expanding boxes at column gaps or illustrations.
2. Group Text: Within the same column, merge adjacent text into a single bounding box.
3. Absorb Titles: Always merge a title and its body text into one single bounding box.
4. Ignore Noise: Strictly ignore page numbers. Do NOT create bounding boxes for them.
5. Sequence: Order the boxes according to the natural reading flow.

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

    final p2Response = await GeminiApiClient.executeVisionTask(
      topModels: topModels,
      maxRetries: 1, // Layout 模型如果失敗 (如 503)，不再重試 3 次浪費時間，直接切換到下一個順位模型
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
      onLog?.call('⚠️ Layout 模型回傳空陣列，預設全圖');
      modelTextBoxes.add([0, 0, 1000, 1000]);
    } else {
      // --- [新增防護：雙重防護演算法 (Merge & Clip)] ---
      if (modelTextBoxes.length > 1) {
        bool changed = true;
        while (changed) {
          changed = false;
          List<List<int>> newBoxes = [];
          List<bool> merged = List.filled(modelTextBoxes.length, false);
          
          for (int i = 0; i < modelTextBoxes.length; i++) {
            if (merged[i]) continue;
            
            bool thisMerged = false;
            for (int j = i + 1; j < modelTextBoxes.length; j++) {
              if (merged[j]) continue;
              
              final b1 = modelTextBoxes[i];
              final b2 = modelTextBoxes[j];
              
              int area1 = (b1[2] - b1[0]).abs() * (b1[3] - b1[1]).abs();
              int area2 = (b2[2] - b2[0]).abs() * (b2[3] - b2[1]).abs();
              
              int interYMin = b1[0] > b2[0] ? b1[0] : b2[0];
              int interXMin = b1[1] > b2[1] ? b1[1] : b2[1];
              int interYMax = b1[2] < b2[2] ? b1[2] : b2[2];
              int interXMax = b1[3] < b2[3] ? b1[3] : b2[3];
              
              int interArea = 0;
              if (interYMax > interYMin && interXMax > interXMin) {
                interArea = (interYMax - interYMin) * (interXMax - interXMin);
              }
              
              if (interArea > 0) {
                bool is1Small = area1 < area2 * 0.3;
                bool is2Small = area2 < area1 * 0.3;
                
                if ((is1Small && interArea > area1 * 0.4) || (is2Small && interArea > area2 * 0.4)) {
                  // 防護一：標題聯集合併
                  newBoxes.add([
                    b1[0] < b2[0] ? b1[0] : b2[0],
                    b1[1] < b2[1] ? b1[1] : b2[1],
                    b1[2] > b2[2] ? b1[2] : b2[2],
                    b1[3] > b2[3] ? b1[3] : b2[3]
                  ]);
                  merged[i] = true;
                  merged[j] = true;
                  thisMerged = true;
                  changed = true;
                  onLog?.call('🛠️ [防護機制] 觸發標題聯集合併！');
                  break;
                } else {
                  // 防護二：相鄰大框去重疊 (Clipping)
                  bool isB1Right = b1[1] > b2[1];
                  if (isB1Right) {
                     if (b2[3] > b1[1]) {
                       b2[3] = b1[1]; 
                       onLog?.call('✂️ [防護機制] 去重疊裁切：退縮左框 (Box ${j+1}) 右邊界');
                     }
                  } else {
                     if (b1[3] > b2[1]) {
                       b1[3] = b2[1]; 
                       onLog?.call('✂️ [防護機制] 去重疊裁切：退縮左框 (Box ${i+1}) 右邊界');
                     }
                  }
                }
              }
            }
            if (!thisMerged && !merged[i]) {
              newBoxes.add(modelTextBoxes[i]);
            }
          }
          if (changed) {
            modelTextBoxes = newBoxes;
          }
        }
      }
      // --- [新增防護結束] ---

      onLog?.call('✅ Layout 解析完成，共 ${modelTextBoxes.length} 個區塊。');
      for (int i = 0; i < modelTextBoxes.length; i++) {
        onLog?.call('   - Box ${i + 1}: ${modelTextBoxes[i]}');
      }
    }

    onLog?.call('🔄 [Phase 2.5] 進行 ${modelTextBoxes.length} 個區塊實體裁切與縮放...');
    
    final List<String> processedChunks = await Isolate.run(_createTask({
      'imageBytes': imageBytes,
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
