import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

# Add a variable to track quota exception
code = code.replace("bool isBook = true;", "bool isBook = true;\n      bool isQuotaExceeded = false;")
code = code.replace("if (data['isBook'] == false) {\n          isBook = false;\n        }", "if (data['isBook'] == false) {\n          isBook = false;\n          if (data['error'] == 'QUOTA_EXCEEDED') isQuotaExceeded = true;\n        }")

# Show the new error
replacement = """
      if (isQuotaExceeded) {
        _addDebugLog('❌ Quota Exceeded across all keys');
        _showErrorDialog(AppLocalizations.of(context)!.api_key_quota_exhausted);
        setState(() => _isConnecting = false);
        return;
      }

      if (!isBook || outOfOrderBlocks.isEmpty || outOfOrderBlocks.every((b) => b == null || b.isEmpty)) {
"""
code = code.replace("if (!isBook || outOfOrderBlocks.isEmpty || outOfOrderBlocks.every((b) => b == null || b.isEmpty)) {", replacement.strip())

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)

print("Updated camera_reader_screen.dart quota handling")
