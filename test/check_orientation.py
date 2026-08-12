import sys
import base64
import json
import urllib.request

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODEL = "gemini-3.6-flash"

def check_image(image_path):
    print(f"\n--- Checking {image_path} ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    prompt = "請仔細觀察這張圖片。裡面的中文字體是正的（直立的），還是倒的，或者是向左/向右躺平旋轉了90度？請簡短回答。"
    
    payload = {
        "contents": [
            {
                "role": "user",
                "parts": [
                    {"text": prompt},
                    {
                        "inlineData": {
                            "mimeType": "image/jpeg",
                            "data": base64_img
                        }
                    }
                ]
            }
        ],
        "generationConfig": {"temperature": 0.0}
    }
    
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={API_KEY}"
    req = urllib.request.Request(url, method="POST", headers={'Content-Type': 'application/json'}, data=json.dumps(payload).encode('utf-8'))

    try:
        with urllib.request.urlopen(req) as response:
            result = json.loads(response.read().decode('utf-8'))
            print("Original Image:", result['candidates'][0]['content']['parts'][0]['text'])
    except Exception as e:
        print("Error:", e)

    # Now check the deskewed one
    deskewed_path = image_path.replace("media_", "lite_deskewed_media_")
    import os
    if os.path.exists(deskewed_path):
        with open(deskewed_path, "rb") as f:
            base64_img_d = base64.b64encode(f.read()).decode('utf-8')
        payload["contents"][0]["parts"][1]["inlineData"]["data"] = base64_img_d
        req = urllib.request.Request(url, method="POST", headers={'Content-Type': 'application/json'}, data=json.dumps(payload).encode('utf-8'))
        try:
            with urllib.request.urlopen(req) as response:
                result = json.loads(response.read().decode('utf-8'))
                print("Deskewed Image:", result['candidates'][0]['content']['parts'][0]['text'])
        except Exception as e:
            print("Error:", e)


if __name__ == "__main__":
    check_image(sys.argv[1])
