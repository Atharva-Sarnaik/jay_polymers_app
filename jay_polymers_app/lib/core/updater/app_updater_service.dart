import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config/app_config.dart';
import '../theme/app_theme.dart';

class AppReleaseManifest {
  final int buildNumber;
  final String versionName;
  final String apkUrl;
  final String releaseNotes;

  const AppReleaseManifest({
    required this.buildNumber,
    required this.versionName,
    required this.apkUrl,
    this.releaseNotes = '',
  });

  factory AppReleaseManifest.fromJson(Map<String, dynamic> json) {
    final rawBuild = json['build_number'];
    final build = rawBuild is int
        ? rawBuild
        : int.tryParse(rawBuild?.toString() ?? '') ?? 0;

    return AppReleaseManifest(
      buildNumber: build,
      versionName: (json['version_name'] as String?)?.trim() ?? '',
      apkUrl: (json['apk_url'] as String?)?.trim() ?? '',
      releaseNotes: (json['release_notes'] as String?)?.trim() ?? '',
    );
  }

  bool isNewerThan(int currentBuildNumber) {
    return buildNumber > currentBuildNumber && apkUrl.isNotEmpty;
  }
}

class AppUpdaterService {
  AppUpdaterService._();

  static const MethodChannel _channel = MethodChannel(
    'com.jaypolymers.jay_polymers_app/updater',
  );

  static bool _checkedThisSession = false;

  static Future<void> checkForUpdateOnStartup(
    GlobalKey<NavigatorState> navigatorKey,
  ) async {
    if (kIsWeb || !Platform.isAndroid || _checkedThisSession) return;
    _checkedThisSession = true;

    await Future<void>.delayed(const Duration(milliseconds: 1500));

    try {
      final versionMap = await _channel.invokeMapMethod<String, dynamic>(
        'getAppVersion',
      );
      if (versionMap == null) return;

      final currentBuild = (versionMap['versionCode'] as int?) ?? 0;
      final currentVersion = (versionMap['versionName'] as String?) ?? '1.0.0';

      final manifestUri = Uri.parse(
        '${AppConfig.latestReleaseManifestUrl}?t=${DateTime.now().millisecondsSinceEpoch}',
      );
      final resp = await http
          .get(manifestUri)
          .timeout(const Duration(seconds: 6));

      if (resp.statusCode != 200) return;

      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) return;

      final manifest = AppReleaseManifest.fromJson(decoded);
      if (!manifest.isNewerThan(currentBuild)) return;

      final ctx = navigatorKey.currentContext;
      if (ctx == null || !ctx.mounted) return;

      await showDialog<void>(
        context: ctx,
        barrierDismissible: false,
        builder: (_) => _AppUpdateDialog(
          currentVersion: currentVersion,
          currentBuild: currentBuild,
          manifest: manifest,
        ),
      );
    } catch (_) {
      // Fail silently offline or when no release manifest exists yet.
    }
  }

  static Future<bool> _canRequestPackageInstalls() async {
    final res = await _channel.invokeMethod<bool>('canRequestPackageInstalls');
    return res ?? false;
  }

  static Future<void> _openInstallSettings() async {
    await _channel.invokeMethod<void>('openInstallUnknownAppsSettings');
  }

  static Future<void> _installApk(String filePath) async {
    await _channel.invokeMethod<void>('installApk', {'filePath': filePath});
  }
}

class _AppUpdateDialog extends StatefulWidget {
  final String currentVersion;
  final int currentBuild;
  final AppReleaseManifest manifest;

  const _AppUpdateDialog({
    required this.currentVersion,
    required this.currentBuild,
    required this.manifest,
  });

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  bool _downloading = false;
  double? _progress;
  String? _statusText;
  String? _errorText;
  bool _needsPermission = false;

  Future<void> _startUpdate() async {
    setState(() {
      _errorText = null;
      _needsPermission = false;
    });

    try {
      final canInstall = await AppUpdaterService._canRequestPackageInstalls();
      if (!canInstall) {
        setState(() {
          _needsPermission = true;
          _statusText =
              'Allow "Install unknown apps" for Jay Polymers OMS, then return and tap Update Now.';
        });
        await AppUpdaterService._openInstallSettings();
        return;
      }

      setState(() {
        _downloading = true;
        _progress = 0;
        _statusText = 'Downloading update...';
      });

      final client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(widget.manifest.apkUrl));
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 30));

        if (response.statusCode != 200) {
          throw Exception('Download failed (HTTP ${response.statusCode})');
        }

        final tempDir = await getTemporaryDirectory();
        final apkPath = p.join(tempDir.path, 'jay_polymers_oms_update.apk');
        final file = File(apkPath);
        if (await file.exists()) {
          await file.delete();
        }

        final sink = file.openWrite();
        final totalBytes = response.contentLength ?? 0;
        int receivedBytes = 0;

        await for (final chunk in response.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (mounted && totalBytes > 0) {
            setState(() {
              _progress = (receivedBytes / totalBytes).clamp(0.0, 1.0);
              final pct = ((_progress ?? 0) * 100).round();
              _statusText = 'Downloading update... $pct%';
            });
          }
        }
        await sink.flush();
        await sink.close();

        if (!mounted) return;
        setState(() => _statusText = 'Opening Android installer...');
        await AppUpdaterService._installApk(apkPath);
        if (mounted) Navigator.of(context).pop();
      } finally {
        client.close();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = null;
        _errorText = 'Could not complete update: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final targetLabel = widget.manifest.versionName.isNotEmpty
        ? 'v${widget.manifest.versionName} (Build ${widget.manifest.buildNumber})'
        : 'Build ${widget.manifest.buildNumber}';

    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: const Row(
        children: [
          Icon(Icons.system_update, color: AppTheme.accentPrimary),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'App Update Available',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Installed: v${widget.currentVersion} (Build ${widget.currentBuild})\n'
              'New version: $targetLabel',
              style: const TextStyle(
                fontSize: 13,
                color: AppTheme.textSecondary,
                height: 1.5,
              ),
            ),
            if (widget.manifest.releaseNotes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.pageBackground,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  widget.manifest.releaseNotes,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
            ],
            if (_downloading) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: _progress,
                backgroundColor: AppTheme.pageBackground,
                color: AppTheme.accentPrimary,
                minHeight: 6,
                borderRadius: BorderRadius.circular(4),
              ),
            ],
            if (_statusText != null) ...[
              const SizedBox(height: 10),
              Text(
                _statusText!,
                style: TextStyle(
                  fontSize: 12.5,
                  color: _needsPermission
                      ? AppTheme.statusPending
                      : AppTheme.textSecondary,
                ),
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorText!,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.statusPending,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_downloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(
              'Later',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
        ElevatedButton(
          onPressed: _downloading ? null : _startUpdate,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.accentPrimary,
            foregroundColor: AppTheme.accentText,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: Text(_downloading ? 'Updating...' : 'Update Now'),
        ),
      ],
    );
  }
}
