import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'ui/screens/api_key_screen.dart';
import 'ui/screens/camera_reader_screen.dart';
import 'services/storage_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await StorageService.init(); // 初始化本地儲存
  
  // 讀取版本號，用於自訂美觀的橫幅
  final packageInfo = await PackageInfo.fromPlatform();
  final versionStr = 'v${packageInfo.version}';
  
  runApp(ProviderScope(child: GeminiReadMateApp(versionStr: versionStr)));
}

class GeminiReadMateApp extends StatelessWidget {
  final String versionStr;
  const GeminiReadMateApp({super.key, required this.versionStr});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '小樹懶伴讀',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFE8D5C4)), // 溫暖柔軟的色調
        useMaterial3: true,
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Banner(
            location: BannerLocation.topEnd,
            message: versionStr,
            color: Colors.brown,
            textStyle: const TextStyle(
              color: Colors.white,
              fontSize: 10.0,
              fontWeight: FontWeight.w900,
            ),
            child: child ?? const SizedBox(),
          ),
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

  @override
  void initState() {
    super.initState();
    _checkApiKey();
  }

  Future<void> _checkApiKey() async {
    final key = await StorageService.getApiKey();
    setState(() {
      _hasKey = key != null && key.isNotEmpty;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // 若有 API Key，進入主相機畫面；否則進入 API Key 輸入畫面
    return _hasKey ? const CameraReaderScreen() : const ApiKeyScreen();
  }
}
