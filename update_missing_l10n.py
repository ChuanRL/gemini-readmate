import json
import os
import requests
import time

API_KEY_PATH = r"C:\MyProject\Read for Kids by Gemini\noupload\api_key.txt"
with open(API_KEY_PATH, "r", encoding="utf-8") as f:
    API_KEY = f.read().strip()

MODELS = ['gemini-3.7-flash', 'gemini-3.6-flash', 'gemini-3.5-flash']

with open('l10n_source_dict.json', 'r', encoding='utf-8') as f:
    source_dict = json.load(f)

# Locales from the previous run
LOCALES = {
    "zh_TW": "繁體中文 (台灣用語與口吻)",
    "zh_HK": "繁體中文 (香港粵語用語與口吻)",
    "zh_CN": "簡體中文 (中國大陸用語與口吻)",
    "zh_MY": "簡體中文 (馬來西亞華語用語與口吻)",
    "en_US": "English (US vocabulary)",
    "en_GB": "English (British vocabulary)",
    "en_AU": "English (Australian vocabulary)",
    "en_IN": "English (Indian vocabulary)",
    "en_CA": "English (Canadian vocabulary)",
    "ja_JP": "日本語 (自然な表現)",
    "ko_KR": "한국어 (자연스러운 표현)",
    "id_ID": "Bahasa Indonesia",
    "vi_VN": "Tiếng Việt",
    "th_TH": "ภาษาไทย",
    "hi_IN": "हिन्दी",
    "bn_BD": "বাংলা",
    "es_ES": "Español (España)",
    "fr_FR": "Français (France)",
    "fr_CA": "Français (Canada)",
    "de_DE": "Deutsch",
    "pt_PT": "Português (Portugal)",
    "it_IT": "Italiano",
    "es_MX": "Español (México)",
    "pt_BR": "Português (Brasil)",
    "ar_SA": "العربية",
    "sw_KE": "Kiswahili",
    "es_GT": "Español (Guatemala)",
    "es_PY": "Español (Paraguay)",
    "fr_HT": "Français (Haiti)",
    "ht_HT": "Kreyòl Ayisyen"
}

def translate_missing(desc, keys_to_translate):
    system_instruction = f"""
    You are a professional localizer. Translate the following UI text into {desc}.
    Return a pure JSON object mapping the key to the translated string.
    DO NOT wrap in markdown blocks, just raw JSON.
    """
    
    prompt = {}
    for k in keys_to_translate:
        prompt[k] = source_dict[k]
        
    for model in MODELS:
        url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={API_KEY}"
        payload = {
            "system_instruction": {"parts": [{"text": system_instruction}]},
            "contents": [{"role": "user", "parts": [{"text": json.dumps(prompt, ensure_ascii=False)}]}],
            "generationConfig": {
                "temperature": 0.0,
                "responseMimeType": "application/json"
            }
        }
        
        try:
            resp = requests.post(url, json=payload, timeout=60)
            if resp.status_code == 200:
                data = resp.json()
                text = data['candidates'][0]['content']['parts'][0]['text']
                return json.loads(text)
            elif resp.status_code == 429:
                print(f"  [429] Rate limit hit for {model}, trying next...")
                continue
            else:
                print(f"  [{resp.status_code}] Error with {model}: {resp.text[:100]}")
        except Exception as e:
            print(f"  [Exception] {model}: {e}")
            
    return None

for code, desc in LOCALES.items():
    arb_path = os.path.join("lib", "l10n", f"app_{code}.arb")
    
    current_arb = {}
    if os.path.exists(arb_path):
        with open(arb_path, "r", encoding="utf-8") as f:
            current_arb = json.load(f)
            
    # Find missing keys and keys to delete
    missing_keys = []
    for k in source_dict.keys():
        if k not in current_arb:
            missing_keys.append(k)
            
    keys_to_delete = []
    for k in current_arb.keys():
        if not k.startswith("@") and k != "@@locale" and k not in source_dict:
            keys_to_delete.append(k)
            
    if not missing_keys and not keys_to_delete:
        print(f"[{code}] Up to date.")
        continue
        
    print(f"[{code}] Updating {len(missing_keys)} missing keys, deleting {len(keys_to_delete)} keys...")
    
    for k in keys_to_delete:
        del current_arb[k]
        if f"@{k}" in current_arb:
            del current_arb[f"@{k}"]
            
    if missing_keys:
        translations = translate_missing(desc, missing_keys)
        if translations:
            for k, v in translations.items():
                current_arb[k] = v
                current_arb[f"@{k}"] = {"description": source_dict[k]["context"]}
        else:
            print(f"  Failed to translate for {code}")
            continue
            
    with open(arb_path, "w", encoding="utf-8") as f:
        json.dump(current_arb, f, ensure_ascii=False, indent=2)
    
    # 2 seconds delay between API calls to prevent 429
    time.sleep(2)
