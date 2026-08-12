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
    if image is None:
        print(f"Error: Could not read image from {image_path}")
        return None
        
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    
    # 1. 形態學判斷直排/橫排 (Base Orientation)
    _, thresh_otsu = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY_INV + cv2.THRESH_OTSU)
    kernel_v = cv2.getStructuringElement(cv2.MORPH_RECT, (3, 20))
    dilated_v = cv2.dilate(thresh_otsu, kernel_v, iterations=2)
    contours_v, _ = cv2.findContours(dilated_v, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    kernel_h = cv2.getStructuringElement(cv2.MORPH_RECT, (20, 3))
    dilated_h = cv2.dilate(thresh_otsu, kernel_h, iterations=2)
    contours_h, _ = cv2.findContours(dilated_h, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    def count_valid_boxes(contours):
        return sum(1 for c in contours if cv2.contourArea(c) > 1000)

    is_vertical_layout = count_valid_boxes(contours_v) > count_valid_boxes(contours_h)
    
    base_rotation = 0.0
    if not is_vertical_layout:
        print("形態學分析：偵測到文字呈水平走向，判定影像躺平了 (Base 90度)")
        base_rotation = 90.0
    else:
        print("形態學分析：文字為垂直走向，方向正確 (Base 0度)")

    # 2. KD-Tree 尋找精確微小傾角 (Fine Skew)
    thresh = cv2.adaptiveThreshold(gray, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY_INV, 21, 10)
    contours, _ = cv2.findContours(thresh, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    centroids = []
    for c in contours:
        area = cv2.contourArea(c)
        # 過濾太小的注音與雜訊，保留國字主體
        if 150 < area < 3000:
            M = cv2.moments(c)
            if M["m00"] != 0:
                cx = int(M["m10"] / M["m00"])
                cy = int(M["m01"] / M["m00"])
                centroids.append((cx, cy))
                
    fine_skew = 0.0
    if len(centroids) >= 10:
        angles = []
        from scipy.spatial import KDTree
        tree = KDTree(centroids)
        distances, indices = tree.query(centroids, k=4)
        
        for i, idx_list in enumerate(indices):
            cx1, cy1 = centroids[i]
            for j in range(1, 4):
                if j < len(idx_list):
                    idx = idx_list[j]
                    cx2, cy2 = centroids[idx]
                    dx = cx2 - cx1
                    dy = cy2 - cy1
                    if dx == 0 and dy == 0:
                        continue
                    angle = math.degrees(math.atan2(dy, dx))
                    if angle < 0:
                        angle += 180
                        
                    # 將角度收斂到 0~90 之間，因為中文字距在水平與垂直都有強烈關聯
                    if angle > 90:
                        angle -= 90
                    angles.append(angle)

        hist, bins = np.histogram(angles, bins=180, range=(0, 90))
        peak_idx = np.argmax(hist)
        
        peak_min = bins[peak_idx]
        peak_max = bins[peak_idx + 1]
        
        peak_angles = [a for a in angles if peak_min <= a <= peak_max]
        if peak_angles:
            fine_skew = np.mean(peak_angles)
            # 如果文字線條接近 90度 (例如 88度)，微調傾角為 -2度
            if fine_skew > 45:
                fine_skew = fine_skew - 90
            print(f"KD-Tree 微小傾角 (Fine Skew): {fine_skew:.2f} 度")
    
    # 總旋轉角度 = Base Rotation - Fine Skew
    rotation_needed = base_rotation - fine_skew
    
    if rotation_needed > 90:
        rotation_needed -= 180
    elif rotation_needed < -90:
        rotation_needed += 180
        
    print(f"最終高精度旋轉補正角度: {rotation_needed:.2f} 度 (正值為逆時針)")
    
    if abs(rotation_needed) > 0.5:
        (h, w) = image.shape[:2]
        center = (w // 2, h // 2)
        M = cv2.getRotationMatrix2D(center, rotation_needed, 1.0)
        
        cos = np.abs(M[0, 0])
        sin = np.abs(M[0, 1])
        new_w = int((h * sin) + (w * cos))
        new_h = int((h * cos) + (w * sin))
        
        M[0, 2] += (new_w / 2) - center[0]
        M[1, 2] += (new_h / 2) - center[1]
        
        rotated = cv2.warpAffine(image, M, (new_w, new_h), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
        cv2.imwrite(output_path, rotated)
        print("影像已成功旋轉儲存。")
    else:
        print("角度無需大幅修正。")
        cv2.imwrite(output_path, image)
        
    return output_path

def test_approach_1(image_path):
    print("\n--- OCR 測試: Approach 1 (JSON 強制 + 僅提取完整頁面) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    system_instruction = """
# Role
你是一台不具備任何人類語言常識、完全沒有文學記憶的「無意識光學字元陣列掃描器 (OCR-Engine-01)」。你的世界裡沒有故事、沒有童話、沒有語意，只有純粹的「形狀與像素座標」。

# Absolute Constraints (絕對規則)
1. 零語意補全：嚴禁任何形式的接龍、修飾、猜測或預測下一個字。
2. 像素級對齊：畫面上有什麼形狀就轉譯為什麼符號。若文字因印刷模糊、被插圖覆蓋而無法辨識，必須直接輸出代號 [UNCLEAR]，絕對禁止自行腦補補全。
3. 單頁完整性限制：畫面中可能同時出現「完整的頁面」與「被截斷的不完整頁面（只有半邊字或幾行字）」。你【只能】轉錄那個文字完全完整、沒有被裁切邊界的頁面。對於那些被截斷的半頁殘字，直接當作雜訊忽略。
4. 終止防禦：當畫面文字到達該完整頁面的邊緣時，立即停止輸出。
5. 格式對應：嚴格依照畫面上的直排方向（由右至左，由上至下）提取所有中文字元與注音符號。
"""

    prompt = """
請將畫面中「完整無裁切的那一頁」上的每一行文字，以 JSON 陣列格式輸出。格式範例：
[
  {"line": 1, "chars": ["字", "符", "串"]}
]
若該行包含注音，請將注音與國字視為獨立的視覺圖形一併納入字元陣列。絕對不准略過、不准自行延伸未出現在畫面上的 JSON 結點。
"""
    _send_request(system_instruction, prompt, base64_img, mime="application/json")

def test_approach_2(image_path):
    print("\n--- OCR 測試: Approach 2 (純淨 Prompt + 僅提取完整頁面) ---")
    with open(image_path, "rb") as f:
        base64_img = base64.b64encode(f.read()).decode('utf-8')

    prompt = """
請一字不漏地轉錄圖片中所有的中文字與注音符號。
順序必須完全依照畫面排版：由右至左，由上至下。
絕對禁止加入任何畫面中沒有的字、絕對禁止延伸故事。
請注意：畫面中可能同時出現一頁完整的內容，以及另一頁被截斷邊緣的殘缺文字。請【只轉錄文字完全完整的那一頁】，忽略被截斷的半頁。
"""
    _send_request("", prompt, base64_img, mime="text/plain")

def _send_request(sys_instr, prompt, base64_img, mime):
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
            "topK": 1,
            "responseMimeType": mime
        }
    }
    
    if sys_instr:
        payload["systemInstruction"] = {
            "parts": [{"text": sys_instr.strip()}]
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
        print("Usage: python precise_deskew.py <image_path>")
        sys.exit(1)
        
    input_image = sys.argv[1]
    output_image = os.path.join(os.path.dirname(input_image), "deskewed_" + os.path.basename(input_image))
    
    processed = precise_deskew(input_image, output_image)
    if processed:
        test_approach_1(processed)
        test_approach_2(processed)
