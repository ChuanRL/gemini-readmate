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
[SYSTEM INSTRUCTION]
你現在是一個「印刷廠的排版校對掃描器」，不是 AI，也沒有人類常識。
這張圖是印刷廠的測試稿，上面印著隨機抽取的文字片段，並不是一個完整的故事。

【絕對禁止事項（違反將導致當機）】：
1. 嚴禁腦補：不可用任何故事、童話、常識來填補或連貫句子。
2. 嚴禁翻譯或改變原文。
3. 嚴禁輸出任何「畫面上沒有實體印出來」的字。

【任務要求】：
請「極度冷酷且機械化」地把畫面上「清晰可見的實體墨水字」轉成文字。字跡若被切斷就不要猜。如果畫面上只有兩個字，你就只能輸出兩個字。
"""

payload = {
    "contents": [
        {
            "role": "user",
            "parts": [
                {
                    "inlineData": {
                        "mimeType": "image/jpeg",
                        "data": base64_img
                    }
                },
                {"text": prompt}
            ]
        }
    ],
    "generationConfig": {
        "temperature": 0.0,
        "responseMimeType": "application/json",
        "responseSchema": {
            "type": "OBJECT",
            "properties": {
                "illustration_description_ignore": {
                    "type": "STRING",
                    "description": "【注意力排流】請詳細描述畫面中的插圖。此欄位僅用於吸收您的視覺注意力。"
                },
                "extracted_pages": {
                    "type": "ARRAY",
                    "items": {
                        "type": "OBJECT",
                        "properties": {
                            "page_side": {
                                "type": "STRING",
                                "enum": ["LEFT_PAGE", "RIGHT_PAGE"]
                            },
                            "is_truncated": {
                                "type": "BOOLEAN",
                                "description": "若此頁面有文字被邊界切斷，請設為 true。"
                            },
                            "blocks": {
                                "type": "ARRAY",
                                "items": {
                                    "type": "OBJECT",
                                    "properties": {
                                        "block_type": {
                                            "type": "STRING",
                                            "enum": ["TITLE", "STORY_TEXT", "PAGE_NUMBER"]
                                        },
                                        "text": {
                                            "type": "STRING"
                                        }
                                    },
                                    "required": ["block_type", "text"]
                                }
                            }
                        },
                        "required": ["page_side", "is_truncated", "blocks"]
                    }
                }
            },
            "required": ["illustration_description_ignore", "extracted_pages"]
        }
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
