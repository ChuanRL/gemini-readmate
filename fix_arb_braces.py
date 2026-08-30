import os
import json
import glob

arb_files = glob.glob(r"lib\l10n\*.arb")

for filepath in arb_files:
    with open(filepath, "r", encoding="utf-8") as f:
        data = json.load(f)
    
    # Replace {num} with [num] in the backup hint string
    if "settings_api_key_hint_backup" in data:
        data["settings_api_key_hint_backup"] = data["settings_api_key_hint_backup"].replace("{num}", "[num]")
        
    if "@settings_api_key_hint_backup" in data:
        desc = data["@settings_api_key_hint_backup"].get("description", "")
        data["@settings_api_key_hint_backup"]["description"] = desc.replace("{num}", "[num]")
        
    with open(filepath, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)

print("Replaced {num} with [num] in all ARB files to prevent gen-l10n from parsing it as a placeholder.")
