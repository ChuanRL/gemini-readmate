import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

# 1. getApiKey() -> getValidApiKeys()
code = code.replace("final apiKey = await StorageService.getApiKey();", "final validKeys = await StorageService.getValidApiKeys();\n    final apiKey = validKeys.isNotEmpty ? validKeys.first : null;")
code = code.replace("StorageService.getApiKey().then((apiKey) {", "StorageService.getValidApiKeys().then((keys) {\n      if (keys.isNotEmpty) _prefetchNextChunks(keys.first);\n    });")
code = code.replace("if (apiKey != null) _prefetchNextChunks(apiKey);", "") # Clean up the old line if it was left
code = code.replace("StorageService.getValidApiKeys().then((keys) {\n      if (keys.isNotEmpty) _prefetchNextChunks(keys.first);\n    });\n        });", "StorageService.getValidApiKeys().then((keys) {\n      if (keys.isNotEmpty) _prefetchNextChunks();\n    });")

# 2. _executeProcess calls GeminiService.extractTextFromImageStream without apiKey
code = code.replace("apiKey: apiKey!,", "")
code = code.replace("apiKey: apiKey,", "")

# 3. _prefetchNextChunks doesn't need apiKey anymore
code = code.replace("void _prefetchNextChunks(String apiKey) {", "void _prefetchNextChunks() {")
code = code.replace("_prefetchNextChunks(apiKey)", "_prefetchNextChunks()")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)

print("Updated camera_reader_screen.dart signatures")
