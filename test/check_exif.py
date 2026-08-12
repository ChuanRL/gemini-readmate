import cv2
from PIL import Image, ExifTags

IMAGE_PATH = r"C:\Users\drago\.gemini\antigravity\brain\ee64efe8-1caa-4904-a7b9-e12ce8f04b7f\.user_uploaded\media_1786429744077.jpg"

def check_exif():
    try:
        img = Image.open(IMAGE_PATH)
        exif = img._getexif()
        if exif is not None:
            for orientation in ExifTags.TAGS.keys():
                if ExifTags.TAGS[orientation] == 'Orientation':
                    break
            
            exif_orientation = exif.get(orientation, 1)
            print(f"EXIF Orientation Tag: {exif_orientation}")
            
            # 1: Normal, 3: 180, 6: 90 CW, 8: 270 CW
            if exif_orientation == 3:
                print("Image is rotated 180 degrees.")
            elif exif_orientation == 6:
                print("Image is rotated 90 degrees clockwise.")
            elif exif_orientation == 8:
                print("Image is rotated 90 degrees counter-clockwise.")
            else:
                print("Image has no rotation in EXIF.")
        else:
            print("No EXIF data found.")
    except Exception as e:
        print(f"Error checking EXIF: {e}")

if __name__ == "__main__":
    check_exif()
