import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

/// 頁級背景 Isolate 影像工作器：
/// 單頁僅解碼原圖 1 次、清除 EXIF 1 次、就地旋轉 1 次（0 度零旋轉拷貝），
/// 並直接從記憶體高解析度轉正圖進行 Phase 2.5 裁切。
/// 所有指令皆有 try/catch 結構化錯誤回傳與 onError / onExit 監聽，防範主執行緒懸掛。
class PageImageWorker {
  Isolate? _isolate;
  SendPort? _commandPort;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  final Map<int, Completer<dynamic>> _pending = {};
  Completer<SendPort>? _readyCompleter;
  int _nextId = 1;
  bool _disposed = false;

  Future<void> _ensureStarted() async {
    if (_disposed) {
      throw StateError('PageImageWorker has already been disposed');
    }
    if (_commandPort != null) return;
    if (_readyCompleter != null) {
      _commandPort = await _readyCompleter!.future;
      return;
    }

    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final readyCompleter = Completer<SendPort>();

    _receivePort = receivePort;
    _errorPort = errorPort;
    _exitPort = exitPort;
    _readyCompleter = readyCompleter;

    receivePort.listen((dynamic message) {
      if (message is SendPort) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
        return;
      }
      if (message is Map) {
        final int? id = message['id'] as int?;
        if (id == null) return;
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (message['ok'] == true) {
          completer.complete(message['result']);
        } else {
          completer.completeError(
            Exception(message['error']?.toString() ?? 'PageImageWorker error'),
          );
        }
      }
    });

    errorPort.listen((dynamic err) {
      _failAllPending(StateError('PageImageWorker isolate error: $err'));
    });

    exitPort.listen((_) {
      if (!_disposed) {
        _failAllPending(StateError('PageImageWorker isolate exited unexpectedly'));
      }
    });

    try {
      _isolate = await Isolate.spawn<SendPort>(
        _workerMain,
        receivePort.sendPort,
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      );
      _commandPort = await readyCompleter.future;
    } catch (e) {
      await dispose();
      rethrow;
    }
  }

  void _failAllPending(Object error) {
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.completeError(error);
    }
    final pendingList = _pending.values.toList();
    _pending.clear();
    for (final c in pendingList) {
      if (!c.isCompleted) {
        c.completeError(error);
      }
    }
  }

  Future<dynamic> _send(Map<String, dynamic> payload) async {
    await _ensureStarted();
    if (_disposed || _commandPort == null) {
      throw StateError('PageImageWorker is not available');
    }
    final int id = _nextId++;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    try {
      _commandPort!.send({...payload, 'id': id});
    } catch (e) {
      _pending.remove(id);
      if (!completer.isCompleted) {
        completer.completeError(e);
      }
    }
    return completer.future;
  }

  Future<Map<String, dynamic>> initAndThumb(Uint8List imageBytes) async {
    final transferable = TransferableTypedData.fromList([imageBytes]);
    final res = await _send({
      'cmd': 'initAndThumb',
      'bytes': transferable,
    });
    return Map<String, dynamic>.from(res as Map);
  }

  Future<Map<String, dynamic>> rotateAndProxy(int degrees) async {
    final res = await _send({
      'cmd': 'rotateAndProxy',
      'degrees': degrees,
    });
    return Map<String, dynamic>.from(res as Map);
  }

  Future<List<String>> cropBoxes(List<List<int>> modelTextBoxes) async {
    final res = await _send({
      'cmd': 'cropBoxes',
      'boxes': modelTextBoxes,
    });
    return (res as List<dynamic>).cast<String>();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      _commandPort?.send({'cmd': 'dispose', 'id': -1});
    } catch (_) {
      // 忽略已關閉 port
    } finally {
      _failAllPending(StateError('PageImageWorker disposed'));
      _receivePort?.close();
      _errorPort?.close();
      _exitPort?.close();
      _isolate?.kill(priority: Isolate.immediate);
      _receivePort = null;
      _errorPort = null;
      _exitPort = null;
      _isolate = null;
      _commandPort = null;
      _readyCompleter = null;
    }
  }

  static void _workerMain(SendPort mainPort) {
    final commandPort = ReceivePort();
    mainPort.send(commandPort.sendPort);

    img.Image? origImage;
    img.Image? rotatedImage;

    commandPort.listen((dynamic rawMessage) {
      if (rawMessage is! Map) return;
      final int id = (rawMessage['id'] as int?) ?? -1;
      final String cmd = (rawMessage['cmd'] ?? '').toString();

      if (cmd == 'dispose') {
        origImage = null;
        rotatedImage = null;
        commandPort.close();
        return;
      }

      try {
        switch (cmd) {
          case 'initAndThumb':
            final transferable = rawMessage['bytes'] as TransferableTypedData;
            final bytes = transferable.materialize().asUint8List();
            final decoded = img.decodeImage(bytes);
            if (decoded == null) {
              mainPort.send({'id': id, 'ok': true, 'result': {'base64': '', 'w': 0, 'h': 0}});
              return;
            }
            // 清除 EXIF 方向中繼資料，避免模型被相機方向標籤誤導
            decoded.exif.clear();
            origImage = decoded;
            rotatedImage = null;

            final int origW = decoded.width;
            final int origH = decoded.height;
            int targetW = origW;
            int targetH = origH;
            if (origW > 1024 || origH > 1024) {
              if (origW > origH) {
                targetW = 1024;
                targetH = (origH * (1024 / origW)).toInt();
              } else {
                targetH = 1024;
                targetW = (origW * (1024 / origH)).toInt();
              }
            }
            final thumb = (targetW == origW && targetH == origH)
                ? decoded
                : img.copyResize(decoded, width: targetW, height: targetH);
            final thumbJpg = img.encodeJpg(thumb, quality: 80);
            mainPort.send({
              'id': id,
              'ok': true,
              'result': {
                'base64': base64Encode(thumbJpg),
                'w': origW,
                'h': origH,
              },
            });
            break;

          case 'rotateAndProxy':
            final base = origImage;
            if (base == null) {
              mainPort.send({'id': id, 'ok': true, 'result': {'base64': '', 'w': 0, 'h': 0}});
              return;
            }
            final int degrees = (rawMessage['degrees'] as num?)?.toInt() ?? 0;
            // 0 度零旋轉拷貝；非 0 度就地旋轉後立刻釋放原圖參考降低峰值記憶體
            rotatedImage = degrees == 0 ? base : img.copyRotate(base, angle: degrees);
            origImage = null;

            final rot = rotatedImage!;
            final int rotW = rot.width;
            final int rotH = rot.height;
            int targetW = rotW;
            int targetH = rotH;
            if (rotW > 1920 || rotH > 1920) {
              if (rotW > rotH) {
                targetW = 1920;
                targetH = (rotH * (1920 / rotW)).toInt();
              } else {
                targetH = 1920;
                targetW = (rotW * (1920 / rotH)).toInt();
              }
            }
            final proxy = (targetW == rotW && targetH == rotH)
                ? rot
                : img.copyResize(rot, width: targetW, height: targetH);
            final proxyJpg = img.encodeJpg(proxy, quality: 85);
            mainPort.send({
              'id': id,
              'ok': true,
              'result': {
                'base64': base64Encode(proxyJpg),
                'w': rotW,
                'h': rotH,
              },
            });
            break;

          case 'cropBoxes':
            final rot = rotatedImage;
            if (rot == null) {
              mainPort.send({'id': id, 'ok': true, 'result': <String>[]});
              return;
            }
            final rawBoxes = rawMessage['boxes'] as List<dynamic>? ?? const [];
            final int rotOrigW = rot.width;
            final int rotOrigH = rot.height;
            final double scaleX = rotOrigW / 1000.0;
            final double scaleY = rotOrigH / 1000.0;
            final int padY = (rotOrigH * 0.02).toInt();
            final int padX = (rotOrigW * 0.02).toInt();

            final List<String> chunks = [];
            for (final rawBox in rawBoxes) {
              final box = (rawBox as List<dynamic>).cast<num>();
              if (box.length != 4) continue;
              int yminRot = (box[0] * scaleY).toInt();
              int xminRot = (box[1] * scaleX).toInt();
              int ymaxRot = (box[2] * scaleY).toInt();
              int xmaxRot = (box[3] * scaleX).toInt();

              yminRot = (yminRot - padY).clamp(0, rotOrigH);
              xminRot = (xminRot - padX).clamp(0, rotOrigW);
              ymaxRot = (ymaxRot + padY).clamp(0, rotOrigH);
              xmaxRot = (xmaxRot + padX).clamp(0, rotOrigW);

              final int cropW = xmaxRot - xminRot;
              final int cropH = ymaxRot - yminRot;
              if (cropW <= 0 || cropH <= 0) continue;

              var cropped = img.copyCrop(
                rot,
                x: xminRot,
                y: yminRot,
                width: cropW,
                height: cropH,
              );
              if (cropped.width > 1920 || cropped.height > 1920) {
                if (cropped.width > cropped.height) {
                  cropped = img.copyResize(cropped, width: 1920);
                } else {
                  cropped = img.copyResize(cropped, height: 1920);
                }
              }
              chunks.add(base64Encode(img.encodeJpg(cropped, quality: 80)));
            }
            mainPort.send({'id': id, 'ok': true, 'result': chunks});
            break;

          default:
            mainPort.send({'id': id, 'ok': false, 'error': 'Unknown command: $cmd'});
        }
      } catch (e, st) {
        mainPort.send({'id': id, 'ok': false, 'error': '$e\n$st'});
      }
    });
  }
}

class RotationService {
  static Future<RotationResult> detectRotation({
    required Uint8List imageBytes,
    required List<String> topModels,
    PageImageWorker? worker,
    void Function(String)? onLog,
  }) async {
    onLog?.call('?? [Phase 0] 產生分析用縮圖...');

    final PageImageWorker activeWorker = worker ?? PageImageWorker();
    final bool ownsWorker = worker == null;
    final Map<String, dynamic> thumbData;
    try {
      thumbData = await activeWorker.initAndThumb(imageBytes);
    } finally {
      if (ownsWorker) {
        await activeWorker.dispose();
      }
    }

    final base64Jpeg = (thumbData['base64'] ?? '') as String;
    if (base64Jpeg.isEmpty) {
      throw Exception('縮圖產生失敗');
    }

    onLog?.call('? [Phase 1] Pre-Rotation: 偵測旋轉...');

    final phase1Instruction =
        'Analyze the image to determine the exact rotation needed for a human to read the text comfortably.\n'
        '1. Check if the image contains readable text. Set "is_document" to true if it does.\n'
        '2. Ignore the position or orientation of any illustrations or pictures. Your rotation judgment must be based SOLELY on the readable text characters.\n'
        '3. Focus on the individual characters. Note that text can be arranged horizontally or vertically. Rotate the image so the tops of the characters face the top of the image, regardless of how the text lines or illustrations are laid out.\n'
        '4. Calculate the clockwise rotation in degrees (0 to 359) required to make the characters perfectly right-side up.\n'
        'Output JSON exactly like this: {"is_document": true, "rotation_needed_degrees": <integer>}';

    int detectedRotation = 0;
    try {
      final p1Response = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: topModels,
        preferredThinkingLevel: 'LOW',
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
          "generationConfig": {"responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p1Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      onLog?.call('🔍 [DEBUG Phase 1 JSON]: $text'); // 新增 Debug 輸出
      final layoutJson = jsonDecode(text);

      bool isDoc = layoutJson['is_document'] ?? true;
      if (!isDoc) {
        throw Exception('NOT_A_BOOK');
      }

      detectedRotation = (layoutJson['rotation_needed_degrees'] as num?)?.round() ?? 0;
      detectedRotation = (detectedRotation + 360) % 360;

      onLog?.call('✅ 解析完成 -> 原圖大小: ${thumbData['w']}x${thumbData['h']}, 最終旋轉 $detectedRotation 度');
    } catch (e) {
      if (e is DioException &&
          (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel)) {
        rethrow;
      }
      final errMsg = e.toString();
      if (errMsg.contains('QUOTA_EXCEEDED') ||
          errMsg.contains('API_KEYS_EMPTY') ||
          errMsg.contains('NOT_A_BOOK')) {
        rethrow; // 將取消、額度耗盡、缺少金鑰與非書本錯誤往上拋，避免白跑後續階段
      }
      onLog?.call('⚠️ [Phase 1] 測量角度失敗，預設不旋轉: $e');
    }

    return RotationResult(
      degrees: detectedRotation,
      proxyBase64: base64Jpeg,
      proxyW: thumbData['w'] as int,
      proxyH: thumbData['h'] as int,
    );
  }
}
