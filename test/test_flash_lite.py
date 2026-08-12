import sys
import os
import time
import base64
import json
import urllib.request
import urllib.error

# 引入剛寫好的混合式 Deskew
from precise_deskew import precise_deskew

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODEL = "gemini-3.5-flash-lite"

def test_flash_lite_ocr(image_path):
    print(f"\n--- 測試 {MODEL} (修改參數版) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    # 使用者要求：移除「被裁切的半頁文字請直接忽略不讀。」
    prompt = "你是一個嚴格的光學字元辨識(OCR)引擎。請精確提取圖中完整那一頁的文字。"
    
    # 使用者要求：移除 temperature=0.0 與 topK=1 的極端限制，改採預設
    payload = {
        "contents": [
            {
                "role": "user",
                "parts": [
                    {"text": prompt.strip()},
                    {
                        "inlineData": {
                            "mimeType": "image/jpeg",
                            "data": base64_img
                        }
                    }
                ]
            }
        ]
        # generationConfig 被移除，使用系統預設
    }
    
    print(f"🚀 發送請求給 {MODEL} (使用預設溫度與參數)...")
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={API_KEY}"
    req = urllib.request.Request(url, method="POST")
    req.add_header('Content-Type', 'application/json')
    data = json.dumps(payload).encode('utf-8')

    start_time = time.time()
    try:
        with urllib.request.urlopen(req, data=data) as response:
            elapsed = (time.time() - start_time) * 1000
            result = json.loads(response.read().decode('utf-8'))
            text = result['candidates'][0]['content']['parts'][0]['text']
            print(f"✅ 成功 (耗時: {elapsed:.0f}ms)")
            print("--- OCR 結果 ---")
            print(text)
            print("----------------\n")
    except urllib.error.URLError as e:
        elapsed = (time.time() - start_time) * 1000
        print(f"❌ 失敗 (耗時: {elapsed:.0f}ms)")
        try:
            print(e.read().decode('utf-8'))
        except:
            print(e)

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python test_flash_lite.py <image1> <image2> ...")
        sys.exit(1)
        
    for input_image in sys.argv[1:]:
        print(f"\n========== 處理圖片: {os.path.basename(input_image)} ==========")
        output_image = os.path.join(os.path.dirname(input_image), "lite_deskewed_" + os.path.basename(input_image))
        
        # 1. 執行高精度轉正
        processed_path = precise_deskew(input_image, output_image)
        
        # 2. 測試 Flash-Lite
        if processed_path:
            test_flash_lite_ocr(processed_path)
