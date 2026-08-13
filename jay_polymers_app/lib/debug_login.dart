import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/supabase/supabase_client.dart';
import 'core/auth/auth_provider.dart';
import 'dart:convert';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: 'YOUR_URL_HERE', // Replaced by actual app
    anonKey: 'YOUR_ANON_KEY',
  );
  runApp(const ProviderScope(child: TestApp()));
}

class TestApp extends ConsumerWidget {
  const TestApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async {
              try {
                final res = await supabase.auth.signInWithPassword(
                  email: 'customer2@test.com',
                  password: 'password123',
                );
                final session = res.session!;
                print('--- DEBUG INFO ---');
                print('appMetadata: ${session.user.appMetadata}');
                print('userMetadata: ${session.user.userMetadata}');
                
                final token = session.accessToken;
                final parts = token.split('.');
                final normalized = base64Url.normalize(parts[1]);
                final decoded = utf8.decode(base64Url.decode(normalized));
                print('JWT Payload: $decoded');
                
              } catch (e) {
                print('Error: $e');
              }
            },
            child: const Text('Test Login'),
          ),
        ),
      ),
    );
  }
}
