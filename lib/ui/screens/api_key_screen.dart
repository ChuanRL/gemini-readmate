import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gemini_readmate/l10n/generated/app_localizations.dart';
import '../../services/core/gemini_api_client.dart';
import '../../services/share/android_share_bridge.dart';
import '../../services/storage_service.dart';
import 'camera_reader_screen.dart';

class ApiKeyScreen extends StatefulWidget {
  const ApiKeyScreen({
    super.key,
    this.initialShare,
    this.onKeySaved,
  });

  final IncomingSharePayload? initialShare;
  final VoidCallback? onKeySaved;

  @override
  State<ApiKeyScreen> createState() => _ApiKeyScreenState();
}

class _ApiKeyScreenState extends State<ApiKeyScreen> {
  final _keyController = TextEditingController();
  bool _isObscured = true;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  void _saveAndContinue() async {
    final key = _keyController.text.trim();
    if (key.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.api_key_error_empty)),
      );
      return;
    }
    final keys = await StorageService.getApiKeys();
    keys[0] = key;
    await StorageService.saveApiKeys(keys);
    GeminiApiClient.resetKeyCursors(clearModelCache: true);
    if (mounted) {
      if (widget.onKeySaved != null) {
        widget.onKeySaved!();
      } else {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => CameraReaderScreen(initialShare: widget.initialShare),
          ),
        );
      }
    }
  }

  void _openApiKeyPage() async {
    const url = 'https://aistudio.google.com/apikey';
    await Clipboard.setData(const ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.api_key_copied)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: const Color(0xFFF9F5F0),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 48),
              const Icon(Icons.auto_stories_rounded, size: 80, color: Colors.brown),
              const SizedBox(height: 24),
              Text(
                l10n.api_key_welcome,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.brown),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.api_key_instruction,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16, color: Colors.black54, height: 1.5),
              ),
              const SizedBox(height: 32),
              TextField(
                controller: _keyController,
                obscureText: _isObscured,
                autocorrect: false,
                enableSuggestions: false,
                enableInteractiveSelection: true,
                decoration: InputDecoration(
                  labelText: l10n.api_key_hint,
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(_isObscured ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _isObscured = !_isObscured),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _saveAndContinue,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  backgroundColor: Colors.brown,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: Text(l10n.api_key_btn_start, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: _openApiKeyPage,
                icon: const Icon(Icons.open_in_new, size: 18),
                label: Text(l10n.api_key_btn_apply),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  foregroundColor: Colors.blueGrey,
                  side: const BorderSide(color: Colors.blueGrey),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'https://aistudio.google.com/apikey',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.blueGrey, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
