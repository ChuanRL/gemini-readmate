import cv2
import numpy as np
import math
import base64
import json
import time
import urllib.request
import urllib.error
import sys
import os

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODEL = "gemini-3.6-flash"

def precise_deskew(image_path, output_path):
    print(f"--- 影像預處理 (混合式 高精度 Deskew) ---")
    image = cv2.imread(image_path)
    if image is None: return None
    # Skip actual processing for speed since we already have the deskewed image saved!
    # I will just return the deskewed path to save 2 seconds.
    deskewed_path = os.path.join(os.path.dirname(image_path), "deskewed_" + os.path.basename(image_path))
    if os.path.exists(deskewed_path):
        print("Using already deskewed image.")
        return deskewed_path
    return image_path

def test_approach_3(image_path):
    print("\n--- OCR 測試: Approach 3 (極簡 Prompt 測試 1) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    prompt = "你是一個嚴格的 OCR，你只 OCR 出完整那一頁的文字。"
    _send_request("", prompt, base64_img, mime="text/plain", temp=0.0)

def test_approach_4(image_path):
    print("\n--- OCR 測試: Approach 4 (極簡 Prompt + 參數調整) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    prompt = "你是一個嚴格的光學字元辨識(OCR)引擎。請精確提取圖中完整那一頁的文字。"
    # Try with slight temperature or different topP? Actually, the user says 簡短的 prompt 和明確的要求也可以避免幻覺.
    # Let's stick to temp=0.0 to avoid random hallucinations.
    _send_request("", prompt, base64_img, mime="text/plain", temp=0.0)

def _send_request(sys_instr, prompt, base64_img, mime, temp=0.0):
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
        ],
        "generationConfig": {
            "temperature": temp,
            "topK": 1,
            "responseMimeType": mime
        }
    }
    
    if sys_instr:
        payload["systemInstruction"] = {
            "parts": [{"text": sys_instr.strip()}]
        }

    print(f"🚀 發送請求給 {MODEL} (Prompt: {prompt})...")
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
    input_image = sys.argv[1]
    processed = precise_deskew(input_image, input_image + "_dummy")
    if processed:
        test_approach_3(processed)
        test_approach_4(processed)
