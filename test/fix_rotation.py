import cv2
import numpy as np

IMAGE_PATH = r"C:\Users\drago\.gemini\antigravity\brain\ee64efe8-1caa-4904-a7b9-e12ce8f04b7f\.user_uploaded\media_1786429744077.jpg"
DESKEWED_IMAGE_PATH = r"C:\MyProject\Read for Kids by Gemini\test\deskewed.jpg"

def fix_rotation_and_skew(image_path, output_path):
    image = cv2.imread(image_path)
    if image is None:
        print("Error: Could not read image.")
        return None
        
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    _, thresh = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY_INV + cv2.THRESH_OTSU)
    
    # 測試垂直與水平膨脹，看哪個方向連出來的區塊比較像文字行
    kernel_v = cv2.getStructuringElement(cv2.MORPH_RECT, (2, 20))
    dilated_v = cv2.dilate(thresh, kernel_v, iterations=2)
    contours_v, _ = cv2.findContours(dilated_v, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    kernel_h = cv2.getStructuringElement(cv2.MORPH_RECT, (20, 2))
    dilated_h = cv2.dilate(thresh, kernel_h, iterations=2)
    contours_h, _ = cv2.findContours(dilated_h, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    def get_valid_boxes(contours):
        boxes = []
        for c in contours:
            if cv2.contourArea(c) > 1000:
                boxes.append(cv2.minAreaRect(c))
        return boxes

    boxes_v = get_valid_boxes(contours_v)
    boxes_h = get_valid_boxes(contours_h)
    
    is_vertical_layout = len(boxes_v) > len(boxes_h)
    
    # 童書直排文字在圖片裡應該要被偵測為垂直 (is_vertical_layout == True)
    # 如果它被偵測為水平，代表圖片轉了 90 度躺著
    
    rotation_needed = 0.0
    boxes_to_use = boxes_v if is_vertical_layout else boxes_h
    
    if not is_vertical_layout:
        # 影像躺平了 (90度順時針)，需要逆時針轉 90 度
        print("警告：偵測到文字呈水平走向，判定影像躺平了，預備補正 90 度！")
        rotation_needed = 90.0
    else:
        print("影像文字為垂直走向，方向正確。")
        
    # 計算微小傾斜度
    angles = []
    for rect in boxes_to_use:
        angle = rect[2]
        width, height = rect[1]
        
        # 轉化角度使其代表與主軸的夾角
        if width < height:
            angle = angle + 90
            
        if angle > 45:
            angle -= 90
        elif angle < -45:
            angle += 90
            
        angles.append(angle)
        
    if angles:
        skew = np.median(angles)
        print(f"微小傾斜度 (Skew): {skew:.2f} 度")
        # 修正：如果原本就是躺平的，轉正 90 度後還要減去 skew
        rotation_needed -= skew
    
    print(f"最終旋轉補正角度: {rotation_needed:.2f} 度 (正值為逆時針)")
    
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
        print("角度無需修正，直接儲存原圖。")
        cv2.imwrite(output_path, image)
        
if __name__ == "__main__":
    fix_rotation_and_skew(IMAGE_PATH, DESKEWED_IMAGE_PATH)
