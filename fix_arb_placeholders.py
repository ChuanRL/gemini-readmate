import os
import json
import glob

arb_files = glob.glob(r"lib\l10n\*.arb")

for filepath in arb_files:
    with open(filepath, "r", encoding="utf-8") as f:
        data = json.load(f)
    
    if "@settings_api_key_hint_backup" in data:
        data["@settings_api_key_hint_backup"]["placeholders"] = {
            "num": {
                "type": "int"
            }
        }
        
    with open(filepath, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)

print("Fixed placeholders in all ARB files.")
