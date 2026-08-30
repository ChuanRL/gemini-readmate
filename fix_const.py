import os

filepath = r"lib\ui\screens\camera_reader_screen.dart"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

# Fix the const Center(
broken_block = """            Container(
              color: Colors.black45,
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: Colors.white),
                    SizedBox(height: 16),
                    Text(AppLocalizations.of(context)!.camera_communicating, style: const TextStyle(color: Colors.white, fontSize: 18)),
                  ],
                ),
              ),
            ),"""

fixed_block = """            Container(
              color: Colors.black45,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 16),
                    Text(AppLocalizations.of(context)!.camera_communicating, style: const TextStyle(color: Colors.white, fontSize: 18)),
                  ],
                ),
              ),
            ),"""

code = code.replace(broken_block, fixed_block)

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
