import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:gemini_readmate/l10n/generated/app_localizations.dart';
import 'ui/screens/api_key_screen.dart';
import 'ui/screens/camera_reader_screen.dart';
import 'services/share/android_share_bridge.dart';
import 'services/storage_service.dart';
import 'services/core/rpd_cache_service.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await StorageService.init(); // 初始化本地儲存
  await RpdCacheService.init(); // 初始化 RPD 冷卻快取（依賴 SharedPreferences）
  
  // 讀取版本號，用於自訂美觀的橫幅
  final packageInfo = await PackageInfo.fromPlatform();
  final versionStr = 'V${packageInfo.version}.${packageInfo.buildNumber}';
  
  runApp(ProviderScope(child: GeminiReadMateApp(versionStr: versionStr)));
}

class GeminiReadMateApp extends StatelessWidget {
  final String versionStr;
  const GeminiReadMateApp({super.key, required this.versionStr});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      onGenerateTitle: (context) => AppLocalizations.of(context)?.app_title ?? '小樹懶伴讀',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFE8D5C4)), // 溫暖柔軟的色調
        useMaterial3: true,
      ),
      builder: (context, child) {
        return Stack(
          children: [
            if (child != null) child,
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.brown.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        versionStr,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
      home: const InitialRouteHandler(),
    );
  }
}

class InitialRouteHandler extends StatefulWidget {
  const InitialRouteHandler({super.key});

  @override
  State<InitialRouteHandler> createState() => _InitialRouteHandlerState();
}

class _InitialRouteHandlerState extends State<InitialRouteHandler> {
  bool _isLoading = true;
  bool _hasKey = false;
  IncomingSharePayload? _pendingShare;
  StreamSubscription<IncomingSharePayload>? _shareSubscription;

  @override
  void initState() {
    super.initState();
    _bootstrap();
    _shareSubscription = AndroidShareBridge.shareStream.listen(_onHotShare);
  }

  @override
  void dispose() {
    _shareSubscription?.cancel();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final keys = await StorageService.getValidApiKeys();
    final initialShare = await AndroidShareBridge.getInitialShare();
    if (!mounted) return;
    setState(() {
      _hasKey = keys.isNotEmpty;
      _pendingShare = initialShare;
      _isLoading = false;
    });
  }

  Future<void> _onHotShare(IncomingSharePayload payload) async {
    final keys = await StorageService.getValidApiKeys();
    if (!mounted) return;
    // 若設定頁等子路由正遮擋主畫面，先安全退回 root，讓 CameraReaderScreen 透過 didUpdateWidget 接手新分享
    rootNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _hasKey = keys.isNotEmpty;
      _pendingShare = payload;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // 若有 API Key，進入主畫面（含分享任務）；否則進入 API Key 頁面並保留 pendingShare
    return _hasKey
        ? CameraReaderScreen(initialShare: _pendingShare)
        : ApiKeyScreen(
            initialShare: _pendingShare,
            onKeySaved: () {
              if (!mounted) return;
              setState(() => _hasKey = true);
            },
          );
  }
}
