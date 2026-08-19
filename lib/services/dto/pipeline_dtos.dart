class RotationResult {
  final int degrees;
  final String proxyBase64;
  final int proxyW;
  final int proxyH;
  
  RotationResult({
    required this.degrees,
    required this.proxyBase64,
    required this.proxyW,
    required this.proxyH,
  });
}

class LayoutResult {
  final List<List<int>> modelTextBoxes;
  final String layoutDirection;

  LayoutResult({
    required this.modelTextBoxes,
    required this.layoutDirection,
  });
}

class CropResult {
  final List<String> chunkBase64List;

  CropResult({required this.chunkBase64List});
}

class OcrResult {
  final bool isBook;
  final String text;

  OcrResult({
    required this.isBook,
    required this.text,
  });
}
