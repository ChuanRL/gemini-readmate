import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

# Fix _processNewBlocks signature and calls
code = code.replace("void _processNewBlocks(List<Map<String, dynamic>> newBlocks, String apiKey, {required bool isLast}) {", "void _processNewBlocks(List<Map<String, dynamic>> newBlocks, {required bool isLast}) {")
code = code.replace("_processNewBlocks(outOfOrderBlocks[lastProcessedIndex]!, apiKey, isLast: false);", "_processNewBlocks(outOfOrderBlocks[lastProcessedIndex]!, isLast: false);")
code = code.replace("_processNewBlocks([], apiKey, isLast: true);", "_processNewBlocks([], isLast: true);")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)

print("Updated camera_reader_screen.dart processNewBlocks signature")
