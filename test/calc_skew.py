import cv2
import numpy as np

IMAGE_PATH = r"C:\Users\drago\.gemini\antigravity\brain\ee64efe8-1caa-4904-a7b9-e12ce8f04b7f\.user_uploaded\media_1786429744077.jpg"

def get_text_skew_angle(image_path):
    image = cv2.imread(image_path)
    if image is None:
        return
        
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    # 影像二值化，將文字提取出來
    _, thresh = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY_INV + cv2.THRESH_OTSU)
    
    # 膨脹文字，讓文字連成區塊 (因為是直排，我們在 Y 方向給予較大的 kernel)
    # 如果影像是橫向的，我們會抓錯，所以我們同時使用兩個方向的 kernel 看看哪一個連出來的長條比較多
    
    # 假設是直排文字 (Vertical text)
    kernel_v = cv2.getStructuringElement(cv2.MORPH_RECT, (2, 20))
    dilated_v = cv2.dilate(thresh, kernel_v, iterations=2)
    contours_v, _ = cv2.findContours(dilated_v, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    # 假設是橫排文字 (Horizontal text)
    kernel_h = cv2.getStructuringElement(cv2.MORPH_RECT, (20, 2))
    dilated_h = cv2.dilate(thresh, kernel_h, iterations=2)
    contours_h, _ = cv2.findContours(dilated_h, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    # 比較兩個方向哪個產生的有效文字方塊更多，決定文字的排版方向
    def get_valid_boxes(contours):
        boxes = []
        for c in contours:
            area = cv2.contourArea(c)
            if area > 1000:  # 忽略太小的區塊
                rect = cv2.minAreaRect(c)
                boxes.append(rect)
        return boxes

    boxes_v = get_valid_boxes(contours_v)
    boxes_h = get_valid_boxes(contours_h)
    
    print(f"Detected {len(boxes_v)} vertical-like blocks and {len(boxes_h)} horizontal-like blocks.")
    
    # 選擇區塊數較多的那個方向作為主要排版方向
    is_vertical = len(boxes_v) > len(boxes_h)
    boxes = boxes_v if is_vertical else boxes_h
    print("Detected orientation:", "VERTICAL" if is_vertical else "HORIZONTAL")
    
    angles = []
    for rect in boxes:
        # rect 格式: (center(x,y), (width, height), angle)
        # cv2.minAreaRect 的 angle 範圍是 [0, 90) 或者 [-90, 0)
        angle = rect[2]
        width, height = rect[1]
        
        # 調整角度
        # 如果 width < height，表示這是直長的方塊 (直排文字的一行)
        if width < height:
            angle = angle + 90
            
        # 將角度轉化到 -45 到 45 之間表示傾斜度
        if angle > 45:
            angle -= 90
        elif angle < -45:
            angle += 90
            
        angles.append(angle)

    if angles:
        # 取中位數
        skew_angle = np.median(angles)
        print(f"Calculated Text Skew Angle from bounding boxes: {skew_angle:.2f} degrees")
    else:
        print("No valid text blocks found.")

if __name__ == "__main__":
    get_text_skew_angle(IMAGE_PATH)
