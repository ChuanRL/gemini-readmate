import urllib.request
import json
import urllib.error

API_KEY = "AQ.Ab8RN6IMDVcIx1EOzQTtubhX95JI93axVD_pdKL3bbS57vJ74Q"
url = f"https://generativelanguage.googleapis.com/v1beta/models?key={API_KEY}"

try:
    with urllib.request.urlopen(url) as response:
        data = json.loads(response.read().decode())
        for model in data.get('models', []):
            name = model.get('name', '')
            if 'lite' in name.lower() or '3.6' in name.lower():
                print(name)
except urllib.error.URLError as e:
    print(e.read().decode())
