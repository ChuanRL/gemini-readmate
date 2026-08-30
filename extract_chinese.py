import os
import re
import json

def extract_chinese():
    results = []
    root_dir = "lib"
    chinese_pattern = re.compile(r'[\u4e00-\u9fff]+')
    
    for subdir, _, files in os.walk(root_dir):
        for file in files:
            if file.endswith('.dart'):
                filepath = os.path.join(subdir, file)
                with open(filepath, 'r', encoding='utf-8') as f:
                    for i, line in enumerate(f):
                        line = line.strip()
                        if chinese_pattern.search(line):
                            results.append({
                                'file': filepath,
                                'line': i + 1,
                                'text': line
                            })
    with open('chinese_strings.json', 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=2)

extract_chinese()
