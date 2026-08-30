import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

code = code.replace("AppLocalizations.of(context)!.api_key_quota_exhausted", "AppLocalizations.of(context)!.settings_quota_exceeded")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
print("Fixed api_key_quota_exhausted to settings_quota_exceeded")
