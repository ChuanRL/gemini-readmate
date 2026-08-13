import 'dart:io';
import 'dart:math' as math;
import 'package:image/image.dart' as img;

void main() {
  var image = img.Image(width: 10, height: 10);
  image.setPixelRgb(9, 0, 255, 0, 0); // Top-right pixel is red (x=9, y=0)
  
  var rotated = img.copyRotate(image, angle: 90);
  // Find where the red pixel went
  for (int y = 0; y < rotated.height; y++) {
    for (int x = 0; x < rotated.width; x++) {
      var p = rotated.getPixel(x, y);
      if (p.r == 255) {
        print("copyRotate(90) moved (9,0) to ($x, $y)");
      }
    }
  }
}
