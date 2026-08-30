import os
import json

L10N_DIR = os.path.join("lib", "l10n")

for file in os.listdir(L10N_DIR):
    if file.endswith(".arb") and file.startswith("app_"):
        # e.g., app_en_US.arb
        name_parts = file.replace("app_", "").replace(".arb", "").split("_")
        if len(name_parts) == 2:
            base_lang = name_parts[0]
            base_file = os.path.join(L10N_DIR, f"app_{base_lang}.arb")
            # If base doesn't exist, create it by copying the regional one and updating @@locale
            if not os.path.exists(base_file):
                print(f"Creating base locale: {base_file} from {file}")
                with open(os.path.join(L10N_DIR, file), "r", encoding="utf-8") as f:
                    data = json.load(f)
                
                # Update the locale key
                data["@@locale"] = base_lang
                
                with open(base_file, "w", encoding="utf-8") as f:
                    json.dump(data, f, ensure_ascii=False, indent=2)
