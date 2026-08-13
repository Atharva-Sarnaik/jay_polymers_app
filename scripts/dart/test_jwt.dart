import 'dart:convert';

void main() {
  final header = base64UrlEncode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payloadStr = '{"sub":"1234567890","name":"John Doe","iat":1516239022,"app_role":"customer"}';
  final payload = base64UrlEncode(utf8.encode(payloadStr)).replaceAll('=', '');
  final signature = 'dummy_signature';
  
  final token = '$header.$payload.$signature';
  
  print('Token: $token');
  
  try {
    final parts = token.split('.');
    if (parts.length != 3) {
      print('Not 3 parts');
      return;
    }
    final payloadPart = parts[1];
    print('Payload part: $payloadPart');
    final normalized = base64Url.normalize(payloadPart);
    print('Normalized: $normalized');
    final decoded = utf8.decode(base64Url.decode(normalized));
    print('Decoded: $decoded');
    final Map<String, dynamic> map = jsonDecode(decoded);
    print('app_role: ${map['app_role']}');
  } catch (e) {
    print('Error: $e');
  }
}
