import json
import time
import urllib.request
import urllib.error
import sys

API_KEY = sys.argv[1] if len(sys.argv) > 1 else "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODEL = "gemini-3.6-flash"
URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={API_KEY}"

prompt = "測試語音能力，請念出：你好，這是一段測試音檔。"

payload = {
    "contents": [
        {
            "role": "user",
            "parts": [
                {"text": prompt}
            ]
        }
    ],
    "generationConfig": {
        "responseModalities": ["AUDIO"],
        "speechConfig": {
            "voiceConfig": {
                "prebuiltVoiceConfig": {
                    "voiceName": "Aoede"
                }
            }
        }
    }
}

req = urllib.request.Request(URL, method="POST")
req.add_header('Content-Type', 'application/json')
data = json.dumps(payload).encode('utf-8')

print(f"🚀 開始測試 Gemini TTS ({MODEL})...")
start_time = time.time()

try:
    with urllib.request.urlopen(req, data=data) as response:
        elapsed = (time.time() - start_time) * 1000
        result = json.loads(response.read().decode('utf-8'))
        
        print(f"✅ 成功 (耗時: {elapsed:.0f}ms)")
        
        has_audio = False
        parts = result['candidates'][0]['content']['parts']
        for part in parts:
            if 'inlineData' in part:
                mime = part['inlineData']['mimeType']
                print(f"🎵 成功取得音訊! (MimeType: {mime})")
                has_audio = True
            elif 'text' in part:
                print(f"📝 收到文字: {part['text'][:50]}...")
                
        if not has_audio:
            print(f"⚠️ 警告：API 回傳 200，但沒有包含 inlineData (音訊)！")
            
except urllib.error.URLError as e:
    elapsed = (time.time() - start_time) * 1000
    print(f"❌ 失敗 (耗時: {elapsed:.0f}ms)")
    print(e.read().decode('utf-8') if hasattr(e, 'read') else e)
