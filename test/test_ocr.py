import base64
import json
import time
import urllib.request
import urllib.error

DESKEWED_IMAGE_PATH = r"C:\MyProject\Read for Kids by Gemini\test\deskewed.jpg"
API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODEL = "gemini-3.6-flash"

def test_ocr(image_path):
    print("\n--- Approach 1 補測: 轉正圖片 + 網頁版防護 (JSON 強制) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    system_instruction = """
# Role
你是一台不具備任何人類語言常識、完全沒有文學記憶的「無意識光學字元陣列掃描器 (OCR-Engine-01)」。你的世界裡沒有故事、沒有童話、沒有語意，只有純粹的「形狀與像素座標」。

# Absolute Constraints (絕對規則)
1. 零語意補全：嚴禁任何形式的接龍、修飾、猜測或預測下一個字。
2. 像素級對齊：畫面上有什麼形狀就轉譯為什麼符號。若文字因印刷模糊、被插圖覆蓋而無法辨識，必須直接輸出代號 [UNCLEAR]，絕對禁止自行腦補補全。
3. 終止防禦：當畫面文字到達頁面邊緣或故事段落中斷時，立即停止輸出。嚴禁因「故事沒講完」而自行延伸續寫下一句。
4. 格式對應：嚴格依照畫面上的直排方向（由右至左，由上至下）提取所有中文字元與注音符號。
"""

    prompt = """
請將畫面上的每一行文字，以 JSON 陣列格式輸出。格式範例：
[
  {"line": 1, "chars": ["字", "符", "串"]}
]
若該行包含注音，請將注音與國字視為獨立的視覺圖形一併納入字元陣列。絕對不准略過、不准自行延伸未出現在畫面上的 JSON 結點。
"""

    payload = {
        "systemInstruction": {
            "parts": [{"text": system_instruction.strip()}]
        },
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
            "topK": 1,
            "responseMimeType": "application/json"
        }
    }

    print(f"🚀 發送請求給 {MODEL}...")
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={API_KEY}"
    req = urllib.request.Request(url, method="POST")
    req.add_header('Content-Type', 'application/json')
    data = json.dumps(payload).encode('utf-8')

    start_time = time.time()
    try:
        with urllib.request.urlopen(req, data=data) as response:
            elapsed = (time.time() - start_time) * 1000
            result = json.loads(response.read().decode('utf-8'))
            usage = result.get('usageMetadata', {})
            text = result['candidates'][0]['content']['parts'][0]['text']
            
            print(f"✅ 成功 (耗時: {elapsed:.0f}ms)")
            print(f"📊 Token: In {usage.get('promptTokenCount')} | Out {usage.get('candidatesTokenCount')}")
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
    test_ocr(DESKEWED_IMAGE_PATH)
