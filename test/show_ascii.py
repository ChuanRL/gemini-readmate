import cv2
import numpy as np

IMAGE_PATH = r"C:\Users\drago\.gemini\antigravity\brain\ee64efe8-1caa-4904-a7b9-e12ce8f04b7f\.user_uploaded\media_1786429744077.jpg"

def image_to_ascii(image_path, width=80):
    img = cv2.imread(image_path)
    if img is None:
        print("Could not read image.")
        return
        
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    
    # 計算等比例縮放的高度
    aspect_ratio = gray.shape[0] / gray.shape[1]
    # 因為終端機字元的高寬比大約是 2:1，所以高度要除以 2 才會視覺上正確
    height = int(width * aspect_ratio * 0.5)
    
    resized = cv2.resize(gray, (width, height))
    
    # 定義 ASCII 字元集，從亮到暗
    chars = "@%#*+=-:. "
    
    ascii_image = ""
    for y in range(height):
        for x in range(width):
            # 取得像素值 (0-255)
            pixel = resized[y, x]
            # 映射到 chars 陣列索引 (0-9)
            idx = int((pixel / 255) * (len(chars) - 1))
            ascii_image += chars[idx]
        ascii_image += "\n"
        
    print(ascii_image)

if __name__ == "__main__":
    image_to_ascii(IMAGE_PATH, width=60)
