import os
import re

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

# Fix the broken braces around getValidApiKeys
broken_block = """      StorageService.getValidApiKeys().then((keys) {
      if (keys.isNotEmpty) _prefetchNextChunks(keys.first);
    });
        
      });"""

fixed_block = """      StorageService.getValidApiKeys().then((keys) {
        if (keys.isNotEmpty) _prefetchNextChunks();
      });"""

code = code.replace(broken_block, fixed_block)

# There's another error:
# Error: Not found: 'package:flutter_gen/gen_l10n/app_localizations.dart'
# This is likely because pub get failed or gen-l10n failed earlier, which prevented flutter_gen from existing. 
# But let's make sure the syntax error is gone.

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
