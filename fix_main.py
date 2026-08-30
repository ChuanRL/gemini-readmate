import os

filepath = r"lib\main.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

code = code.replace("final key = await StorageService.getApiKey();", "final keys = await StorageService.getValidApiKeys();\n    final key = keys.isNotEmpty ? keys.first : null;")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
