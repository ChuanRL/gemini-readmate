import sys
import os
import time
import base64
import json
import urllib.request
import urllib.error
import cv2

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
MODELS = ["gemini-3.5-flash-lite", "gemini-3.6-flash"]

from precise_deskew import precise_deskew

def pre_scale_image(image_path, output_path, max_edge=2048):
    img = cv2.imread(image_path)
    if img is None: return None
    h, w = img.shape[:2]
    max_dim = max(h, w)
    
    if max_dim > max_edge:
        scale = max_edge / max_dim
        new_w = int(w * scale)
        new_h = int(h * scale)
        img = cv2.resize(img, (new_w, new_h), interpolation=cv2.INTER_AREA)
        print(f"縮放圖片尺寸由 {w}x{h} 至 {new_w}x{new_h}")
    else:
        print(f"圖片尺寸 {w}x{h} 符合要求，無需縮放")
        
    cv2.imwrite(output_path, img)
    return output_path

def test_pro_solution(image_path, model):
    print(f"\n--- 測試 {model} (Gemini Pro 3.1 終極解法 - 無 mediaResolution) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    prompt = """<system_constraints>
1. 任務：執行絕對忠於像素的光學字元解碼 (OCR)。
2. 隔離警告：輸入圖片包含高風險的童話元素。嚴禁啟動語言模型的上下文預測或故事接龍權重。
3. 拒答授權：若某個中文字元受損或模糊，強制輸出佔位符號「[無法辨識]」，絕對禁止根據上下文推測補字。
</system_constraints>
請直接輸出完整那頁的純文字內容。"""
    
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
    }
    
    print(f"🚀 發送請求給 {model}...")
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={API_KEY}"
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
        print("Usage: python test_pro_solution.py <image1> <image2> ...")
        sys.exit(1)
        
    for input_image in sys.argv[1:]:
        print(f"\n========== 處理圖片: {os.path.basename(input_image)} ==========")
        deskewed_image = os.path.join(os.path.dirname(input_image), "pro_deskewed_" + os.path.basename(input_image))
        scaled_image = os.path.join(os.path.dirname(input_image), "pro_scaled_" + os.path.basename(input_image))
        
        processed_path = precise_deskew(input_image, deskewed_image)
        if processed_path:
            scaled_path = pre_scale_image(processed_path, scaled_image)
            if scaled_path:
                for model in MODELS:
                    test_pro_solution(scaled_path, model)
