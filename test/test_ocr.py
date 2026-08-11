import base64
import json
import time
import urllib.request
import urllib.error

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
IMAGE_PATH = r"C:\Users\drago\.gemini\antigravity\brain\ee64efe8-1caa-4904-a7b9-e12ce8f04b7f\.user_uploaded\media_1786425009959.jpg"
MODEL = "gemini-3.6-flash"
URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={API_KEY}"

with open(IMAGE_PATH, "rb") as f:
    base64_img = base64.b64encode(f.read()).decode('utf-8')

prompt = """
請你將這張圖片的文字一字不漏地轉錄出來。
這是一本直排的童書，請由右至左、由上而下閱讀。
如果遇到標題，請在前面加上 {標題}，例如：{標題}大獅子和小蚊子
絕對不要自己發明文字，圖片上到哪裡就停在哪裡！
"""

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
        "temperature": 0.0,
        "responseMimeType": "text/plain"
    }
}










req = urllib.request.Request(URL, method="POST")
req.add_header('Content-Type', 'application/json')
data = json.dumps(payload).encode('utf-8')

print(f"🚀 開始測試 Gemini OCR ({MODEL})...")
start_time = time.time()

try:
    with urllib.request.urlopen(req, data=data) as response:
        elapsed = (time.time() - start_time) * 1000
        result = json.loads(response.read().decode('utf-8'))
        usage = result.get('usageMetadata', {})
        text = result['candidates'][0]['content']['parts'][0]['text']
        
        print(f"✅ 成功 (耗時: {elapsed:.0f}ms)")
        print(f"📊 Token 消耗: Input {usage.get('promptTokenCount')} | Output {usage.get('candidatesTokenCount')} | Total {usage.get('totalTokenCount')}")
        print("--- 回傳結果 ---")
        print(text)
        print("----------------")
except urllib.error.URLError as e:
    elapsed = (time.time() - start_time) * 1000
    print(f"❌ 失敗 (耗時: {elapsed:.0f}ms)")
    print(e.read().decode('utf-8') if hasattr(e, 'read') else e)
