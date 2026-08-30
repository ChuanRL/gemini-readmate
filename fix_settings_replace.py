import os

filepath = r"lib\ui\screens\settings_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

code = code.replace("replaceAll('{num}', '${i + 1}')", "replaceAll('[num]', '${i + 1}')")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
print("Fixed settings_screen.dart")
