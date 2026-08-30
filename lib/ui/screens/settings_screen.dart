import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_gen/gen_l10n/app_localizations.dart';
import '../../services/storage_service.dart';
import 'api_key_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _promptController = TextEditingController();
  final _urlController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _promptController.text = StorageService.getPrompt();
    _urlController.text = StorageService.getBaseUrl();
  }

  void _saveSettings() async {
    await StorageService.savePrompt(_promptController.text);
    await StorageService.saveBaseUrl(_urlController.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.settings_saved), duration: const Duration(seconds: 1)),
      );
      Navigator.pop(context);
    }
  }

  void _resetApiKey() async {
    await StorageService.saveApiKey('');
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const ApiKeyScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settings_title),
        backgroundColor: const Color(0xFFF9F5F0),
        foregroundColor: Colors.brown,
      ),
      backgroundColor: const Color(0xFFF9F5F0),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          // ── 個性化 Prompt ──
          Text(l10n.settings_prompt_title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 8),
          Text(
            l10n.settings_prompt_example,
            style: const TextStyle(color: Colors.black54),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _promptController,
            maxLines: 5,
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              hintText: l10n.settings_prompt_hint,
            ),
          ),
          const SizedBox(height: 24),

          // ── 自訂伺服器 ──
          Text(l10n.settings_baseurl_title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 8),
          TextField(
            controller: _urlController,
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              hintText: l10n.settings_baseurl_hint,
            ),
          ),
          const SizedBox(height: 32),

          // ── 儲存按鈕 ──
          ElevatedButton(
            onPressed: _saveSettings,
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: Colors.brown,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(l10n.settings_btn_save, style: const TextStyle(fontSize: 18)),
          ),
          const SizedBox(height: 24),

          // ── 重設 API Key ──
          TextButton(
            onPressed: _resetApiKey,
            child: Text(l10n.settings_btn_reenter_key, style: const TextStyle(color: Colors.red, fontSize: 16)),
          ),
        ],
      ),
    );
  }
}
