import 'dart:async';

import 'package:flutter/services.dart';

/// 來自 Android 原生 Share（`ACTION_SEND` / `ACTION_PROCESS_TEXT`）的不可變任務負載。
class IncomingSharePayload {
  const IncomingSharePayload({
    required this.id,
    required this.kind,
    this.text,
    this.subject,
    this.filePath,
    this.mimeType,
    this.errorCode,
  });

  /// 每筆分享事件唯一識別碼，供 `didUpdateWidget` 精準去重與區分熱啟動新任務。
  final String id;

  /// `'text'` | `'file'` | `'error'`
  final String kind;
  final String? text;
  final String? subject;
  final String? filePath;
  final String? mimeType;
  final String? errorCode;

  static IncomingSharePayload? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final kind = raw['kind']?.toString().trim() ?? '';
    if (id.isEmpty || kind.isEmpty) return null;
    return IncomingSharePayload(
      id: id,
      kind: kind,
      text: raw['text']?.toString(),
      subject: raw['subject']?.toString(),
      filePath: raw['path']?.toString(),
      mimeType: raw['mimeType']?.toString(),
      errorCode: raw['errorCode']?.toString(),
    );
  }
}

/// 零插件 Android 原生分享橋接層（搭配 `MainActivity.kt` 之 MethodChannel / EventChannel）。
class AndroidShareBridge {
  static const MethodChannel _methodChannel =
      MethodChannel('com.chuanrl.gemini_readmate/share');
  static const EventChannel _eventChannel =
      EventChannel('com.chuanrl.gemini_readmate/share_events');

  /// 讀取冷啟動暫存分享任務（原生端取走後立即清空，避免旋轉／重回頁面重複觸發）。
  static Future<IncomingSharePayload?> getInitialShare() async {
    try {
      final raw = await _methodChannel.invokeMethod<dynamic>('getInitialShare');
      return IncomingSharePayload.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 監聽熱啟動（`singleTask` `onNewIntent`）進來的新分享任務。
  static Stream<IncomingSharePayload> get shareStream {
    return _eventChannel
        .receiveBroadcastStream()
        .map(IncomingSharePayload.fromMap)
        .where((payload) => payload != null)
        .cast<IncomingSharePayload>();
  }

  /// 通知原生端安全刪除已消費完畢的 `cacheDir/shared_incoming/` 暫存檔。
  static Future<void> cleanupSharedFile(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'cleanupSharedFile',
        <String, String>{'path': path},
      );
    } on MissingPluginException {
      // 非 Android 平台或測試環境忽略
    } on PlatformException {
      // 忽略清理失敗，下次冷啟動會自動清掃
    }
  }
}
