import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gemini_readmate/l10n/generated/app_localizations.dart';
import '../../services/core/gemini_api_client.dart';
import '../../services/storage_service.dart';
import '../../services/prompt_generator.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _promptController = TextEditingController();
  final _urlController = TextEditingController();
  
  final List<TextEditingController> _apiKeyControllers = List.generate(5, (_) => TextEditingController());
  final List<bool> _isApiKeyObscured = List.generate(5, (_) => true);

  @override
  void initState() {
    super.initState();
    _urlController.text = StorageService.getBaseUrl();
    _loadApiKeys();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 取得儲存的 prompt，若為空則套用當前語系的預設說明
    final savedPrompt = StorageService.getPrompt();
    if (_promptController.text.isEmpty) {
       _promptController.text = savedPrompt.isNotEmpty 
           ? savedPrompt 
           : DynamicPromptService.getDefaultPromptForContext(context);
    }
  }
  
  void _loadApiKeys() async {
    final keys = await StorageService.getApiKeys();
    for (int i = 0; i < 5; i++) {
      _apiKeyControllers[i].text = keys[i];
    }
  }

  @override
  void dispose() {
    _promptController.dispose();
    _urlController.dispose();
    for (final c in _apiKeyControllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _saveSettings() async {
    final rawPrompt = _promptController.text.trim();
    final currentDefault = DynamicPromptService.getDefaultPromptForContext(context).trim();
    await StorageService.savePrompt(rawPrompt == currentDefault ? '' : rawPrompt);
    await StorageService.saveBaseUrl(_urlController.text);
    
    final keysToSave = _apiKeyControllers.map((c) => c.text).toList();
    await StorageService.saveApiKeys(keysToSave);
    GeminiApiClient.resetKeyCursors(clearModelCache: true);
    
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.settings_saved), duration: const Duration(seconds: 1)),
      );
      Navigator.pop(context);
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
          // ── API Keys ──
          Text(l10n.settings_api_keys_title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 16),
          for (int i = 0; i < 5; i++) ...[
            TextField(
              controller: _apiKeyControllers[i],
              obscureText: _isApiKeyObscured[i],
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                hintText: i == 0 
                    ? l10n.settings_api_key_hint_main 
                    : l10n.settings_api_key_hint_backup.replaceAll('[num]', '${i + 1}'),
                suffixIcon: IconButton(
                  icon: Icon(_isApiKeyObscured[i] ? Icons.visibility_off : Icons.visibility),
                  onPressed: () {
                    setState(() {
                      _isApiKeyObscured[i] = !_isApiKeyObscured[i];
                    });
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 24),

          // ── 個性化 Prompt ──
          Text(l10n.settings_prompt_title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 8),
          Text(
            DynamicPromptService.getDefaultPrompt(Localizations.localeOf(context)),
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
        ],
      ),
    );
  }
}
