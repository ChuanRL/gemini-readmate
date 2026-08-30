import os
import re
import json

def extract_chinese_strings():
    results = []
    root_dir = "lib"
    # Matches strings enclosed in single or double quotes containing Chinese characters
    string_pattern = re.compile(r'(["\'])(.*?[\u4e00-\u9fff]+.*?)\1')
    
    for subdir, _, files in os.walk(root_dir):
        for file in files:
            if file.endswith('.dart'):
                filepath = os.path.join(subdir, file)
                with open(filepath, 'r', encoding='utf-8') as f:
                    for i, line in enumerate(f):
                        line = line.strip()
                        # Skip if it's a comment
                        if line.startswith('//') or line.startswith('/*') or line.startswith('*'):
                            continue
                        
                        matches = string_pattern.findall(line)
                        for match in matches:
                            text = match[1]
                            results.append({
                                'file': filepath.replace('\\', '/'),
                                'line': i + 1,
                                'text': text
                            })
                            
    # Group by file
    grouped = {}
    for r in results:
        f = r['file']
        if f not in grouped:
            grouped[f] = []
        grouped[f].append(f"Line {r['line']}: {r['text']}")
        
    with open('chinese_literals.md', 'w', encoding='utf-8') as f:
        f.write("# App 中文字串列表\n\n")
        for filepath, strings in grouped.items():
            f.write(f"## {filepath}\n")
            for s in strings:
                f.write(f"- {s}\n")
            f.write("\n")

extract_chinese_strings()
