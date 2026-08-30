import os

filepath = r".github\workflows\build.yml"
with open(filepath, "r", encoding="utf-8") as f:
    code = f.read()

code = code.replace("sed 's/+/\./g'", "cut -d '+' -f 1")

with open(filepath, "w", encoding="utf-8") as f:
    f.write(code)
