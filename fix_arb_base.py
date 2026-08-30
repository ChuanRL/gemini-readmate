import os
import shutil

L10N_DIR = os.path.join("lib", "l10n")

for file in os.listdir(L10N_DIR):
    if file.endswith(".arb") and file.startswith("app_"):
        # e.g., app_en_US.arb
        name_parts = file.replace("app_", "").replace(".arb", "").split("_")
        if len(name_parts) == 2:
            base_lang = name_parts[0]
            base_file = os.path.join(L10N_DIR, f"app_{base_lang}.arb")
            # If base doesn't exist, create it by copying the regional one
            if not os.path.exists(base_file):
                print(f"Creating base locale: {base_file} from {file}")
                shutil.copy(os.path.join(L10N_DIR, file), base_file)
