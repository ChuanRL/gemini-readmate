import os
import json
import time
import requests

# 讀取 API Key
API_KEY_PATH = r"C:\MyProject\Read for Kids by Gemini\noupload\api_key.txt"
with open(API_KEY_PATH, "r", encoding="utf-8") as f:
    API_KEY = f.read().strip()

SOURCE_DICT_PATH = "l10n_source_dict.json"
OUTPUT_DIR = "lib/l10n"

# 建立輸出目錄
os.makedirs(OUTPUT_DIR, exist_ok=True)

with open(SOURCE_DICT_PATH, "r", encoding="utf-8") as f:
    source_dict = json.load(f)

# 28 個精選的目標語系 (包含原有的 24 個、邦交國 4 個，加上加拿大 2 個，總共 30 個)
target_locales = [
    # 華語圈
    {"code": "zh_TW", "desc": "Traditional Chinese (Taiwan) 繁體中文(台灣)"},
    {"code": "zh_HK", "desc": "Traditional Chinese (Hong Kong) 繁體中文(香港)"},
    {"code": "zh_CN", "desc": "Simplified Chinese (China) 簡體中文(中國大陸)"},
    {"code": "zh_MY", "desc": "Simplified Chinese (Malaysia) 簡體中文(馬來西亞)"},
    # 英語圈
    {"code": "en_US", "desc": "English (United States)"},
    {"code": "en_GB", "desc": "English (United Kingdom)"},
    {"code": "en_AU", "desc": "English (Australia)"},
    {"code": "en_IN", "desc": "English (India)"},
    {"code": "en_CA", "desc": "English (Canada)"},
    # 亞洲
    {"code": "ja_JP", "desc": "Japanese (Japan) 日本語"},
    {"code": "ko_KR", "desc": "Korean (South Korea) 한국어"},
    {"code": "id_ID", "desc": "Indonesian (Indonesia) Bahasa Indonesia"},
    {"code": "vi_VN", "desc": "Vietnamese (Vietnam) Tiếng Việt"},
    {"code": "th_TH", "desc": "Thai (Thailand) ไทย"},
    {"code": "hi_IN", "desc": "Hindi (India) हिन्दी"},
    {"code": "bn_BD", "desc": "Bengali (Bangladesh) বাংলা"},
    # 歐洲與加拿大法語
    {"code": "es_ES", "desc": "Spanish (Spain) Español"},
    {"code": "fr_FR", "desc": "French (France) Français"},
    {"code": "fr_CA", "desc": "French (Canada) Français canadien"},
    {"code": "de_DE", "desc": "German (Germany) Deutsch"},
    {"code": "pt_PT", "desc": "Portuguese (Portugal) Português"},
    {"code": "it_IT", "desc": "Italian (Vatican/Italy) Italiano"},
    # 中南美洲與非洲
    {"code": "es_MX", "desc": "Spanish (Mexico/Latin America)"},
    {"code": "pt_BR", "desc": "Portuguese (Brazil)"},
    {"code": "ar_SA", "desc": "Arabic (Saudi Arabia) العربية"},
    {"code": "sw_KE", "desc": "Swahili (Kenya/Tanzania) Kiswahili"},
    # 台灣邦交國特化
    {"code": "es_GT", "desc": "Spanish (Guatemala)"},
    {"code": "es_PY", "desc": "Spanish (Paraguay)"},
    {"code": "fr_HT", "desc": "French (Haiti)"},
    {"code": "ht_HT", "desc": "Haitian Creole (Haiti)"}
]

def build_schema(keys):
    properties = {k: {"type": "STRING"} for k in keys}
    return {
        "type": "OBJECT",
        "properties": properties,
        "required": keys
    }

def translate_batch(target_desc, keys_to_translate, is_retry=False):
    models = ["gemini-3.7-flash", "gemini-3.6-flash", "gemini-3.5-flash"]
    
    prompt = f"""You are a professional localizer for a philanthropic children's reading app (helps children and dyslexic students).
Target Locale: {target_desc}
Translate the following JSON dictionary perfectly into the target locale.
Maintain a warm, child-friendly tone.

Source Strings with Context/Rules:
"""
    for k in keys_to_translate:
        prompt += f'Key: {k}\nOriginal: {source_dict[k]["text"]}\nContext: {source_dict[k]["context"]}\n'
        if "special_rule" in source_dict[k]:
            prompt += f'Rule: {source_dict[k]["special_rule"]}\n'
        prompt += "---\n"
        
    schema = build_schema(keys_to_translate)
    
    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": schema
        }
    }

    for model in models:
        for attempt in range(2):
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={API_KEY}"
            try:
                print(f"  -> Sending to {model} (Attempt {attempt+1}) for {len(keys_to_translate)} keys...".encode('utf-8', 'ignore').decode('utf-8'))
                resp = requests.post(url, json=payload, timeout=60)
                if resp.status_code == 200:
                    data = resp.json()
                    text = data["candidates"][0]["content"]["parts"][0]["text"]
                    result_json = json.loads(text)
                    return result_json
                else:
                    print(f"  -> Error {resp.status_code}: {resp.text}")
            except Exception as e:
                print(f"  -> Exception: {e}")
            time.sleep(2) # brief pause before retry
    return None

def main():
    print(f"Total locales to process: {len(target_locales)}")
    all_keys = list(source_dict.keys())
    
    for locale in target_locales:
        code = locale["code"]
        desc = locale["desc"]
        
        arb_path = os.path.join(OUTPUT_DIR, f"app_{code}.arb")
        if os.path.exists(arb_path):
            print(f"[{code}] Already exists, skipping...")
            continue
            
        print(f"\n[{code}] Translating into {desc}...".encode('utf-8', 'ignore').decode('utf-8'))
        
        # 1. 第一次嘗試翻譯所有 keys
        result = translate_batch(desc, all_keys)
        if not result:
            print(f"[{code}] Failed completely after all retries and fallbacks. Skipping.")
            continue
            
        # 2. 驗證是否有漏掉 (防幻覺機制)
        missing_keys = [k for k in all_keys if k not in result or not result[k]]
        if missing_keys:
            print(f"[{code}] Found {len(missing_keys)} missing keys. Retrying ONLY missing keys...")
            retry_result = translate_batch(desc, missing_keys, is_retry=True)
            if retry_result:
                result.update(retry_result)
                
        # 3. 再次驗證
        final_missing = [k for k in all_keys if k not in result or not result[k]]
        if final_missing:
            print(f"[{code}] WARNING: Still missing keys after retry: {final_missing}")
            
        # 4. 存檔 (ARB format)
        arb_content = {"@@locale": code}
        for k in all_keys:
            if k in result:
                arb_content[k] = result[k]
                
        with open(arb_path, "w", encoding="utf-8") as f:
            json.dump(arb_content, f, ensure_ascii=False, indent=2)
            
        print(f"[{code}] Saved perfectly. Cooling down 4.5 seconds...")
        time.sleep(4.5)

if __name__ == "__main__":
    main()
