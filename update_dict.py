import json

with open('l10n_source_dict.json', 'r', encoding='utf-8') as f:
    data = json.load(f)

# Delete old string
if 'settings_btn_reenter_key' in data:
    del data['settings_btn_reenter_key']

# Add new strings
data['settings_api_keys_title'] = {
    "text": "API Keys 設定 (最多 5 組)",
    "context": "設定頁中，API Keys 輸入區塊的標題"
}
data['settings_api_key_hint_main'] = {
    "text": "API Key 1 (主要)",
    "context": "設定頁中，第一個 API Key 輸入框的預設提示文字"
}
data['settings_api_key_hint_backup'] = {
    "text": "API Key {num} (備用)",
    "context": "設定頁中，第2到第5個 API Key 輸入框的預設提示文字。請保留 {num} 作為數字替換變數。"
}
data['settings_quota_exceeded'] = {
    "text": "配額已達上限，請更換或新增 API Key 再次嘗試",
    "context": "當所有的 API Key 額度都用完時，顯示給使用者的嚴重錯誤警告。"
}

with open('l10n_source_dict.json', 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)

print("Updated l10n_source_dict.json")
