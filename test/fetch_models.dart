import 'dart:convert';
import 'dart:io';

void main() async {
  final file = File('noupload/api_key.txt');
  if (!file.existsSync()) {
    print('Key file not found');
    return;
  }
  final apiKey = file.readAsStringSync().trim();
  
  final url = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models?key=\$apiKey');
  final request = await HttpClient().getUrl(url);
  final response = await request.close();
  final responseBody = await response.transform(utf8.decoder).join();
  
  try {
    final data = jsonDecode(responseBody);
    final models = data['models'] as List<dynamic>? ?? [];
    
    print('=== RAW MODELS FROM API ===');
    for (var m in models) {
      print(m['name']);
    }
  } catch(e) {
    print('Error decoding: \$e');
    print(responseBody);
  }
}
