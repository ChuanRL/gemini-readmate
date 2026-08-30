import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

code = code.replace("Future<void> _prefetchNextChunks(String apiKey) async {", "Future<void> _prefetchNextChunks() async {")

# Also there's a leftover in _captureAndSend:
# final apiKey = validKeys.isNotEmpty ? validKeys.first : null;
# This doesn't cause a syntax error but we can clean it if we want. It's fine.

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
