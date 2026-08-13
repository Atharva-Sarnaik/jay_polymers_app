import 'dart:io';

void main() async {
  final dir = Directory('c:\\Users\\Atharva Sarnaik\\Desktop\\POLYMERS APP\\jay_polymers_app\\lib');
  final entities = await dir.list(recursive: true).toList();

  int updatedCount = 0;

  for (final entity in entities) {
    if (entity is File && entity.path.endsWith('.dart')) {
      if (entity.path.endsWith('app_theme.dart')) continue;

      String content = await entity.readAsString();
      String newContent = content;

      // Theme variable replacements
      newContent = newContent.replaceAll('AppTheme.primaryNavyLight', 'AppTheme.surfaceElevated');
      newContent = newContent.replaceAll('AppTheme.primaryNavy', 'AppTheme.pageBackground');
      newContent = newContent.replaceAll('AppTheme.surfaceDark', 'AppTheme.surfacePrimary');
      newContent = newContent.replaceAll('AppTheme.surfaceCardHover', 'AppTheme.surfaceHover');
      newContent = newContent.replaceAll('AppTheme.surfaceCard', 'AppTheme.surfacePrimary');
      newContent = newContent.replaceAll('AppTheme.accentAmberLight', 'AppTheme.accentSecondary');
      newContent = newContent.replaceAll('AppTheme.accentAmber', 'AppTheme.accentPrimary');

      // Specific hardcoded fixes in catalog_import_screen
      if (entity.path.endsWith('catalog_import_screen.dart')) {
        newContent = newContent.replaceAll('Colors.red', 'AppTheme.errorRed');
        newContent = newContent.replaceAll('Colors.green', 'AppTheme.successGreen');
        newContent = newContent.replaceAll('Colors.blueAccent', 'AppTheme.statusSubmitted');
        newContent = newContent.replaceAll('Colors.grey[700]', 'AppTheme.textSecondary');
        newContent = newContent.replaceAll('Colors.blue', 'AppTheme.statusSubmitted');
      }

      // Badge text color fix
      newContent = newContent.replaceAll('color: Colors.white, fontSize: 11', 'color: AppTheme.accentText, fontSize: 11');

      if (content != newContent) {
        await entity.writeAsString(newContent);
        print('Updated: ${entity.path}');
        updatedCount++;
      }
    }
  }

  print('Migration complete. Updated $updatedCount files.');
}
