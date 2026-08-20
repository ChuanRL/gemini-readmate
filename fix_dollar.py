import os, glob
for d, _, _ in os.walk('lib/services'):
    for f in glob.glob(os.path.join(d, '*.dart')):
        with open(f, 'r', encoding='utf-8') as file:
            content = file.read()
        if r'\$' in content:
            new_content = content.replace(r'\$', '$')
            with open(f, 'w', encoding='utf-8') as file:
                file.write(new_content)
