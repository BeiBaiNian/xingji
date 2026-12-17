import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Cross-platform equivalent of `tool/collect_notices.ps1`.
/// Generates `docs/THIRD_PARTY_NOTICES.txt` from `.dart_tool/package_config.json`.
void main() {
  final root = Directory.current.path;
  collectNotices(root);
}

void collectNotices(String projectRoot) {
  final dartToolDir = p.join(projectRoot, '.dart_tool');
  final configFile = File(p.join(dartToolDir, 'package_config.json'));
  if (!configFile.existsSync()) {
    stderr.writeln(
      'Missing .dart_tool/package_config.json. Run `flutter pub get` first.',
    );
    exitCode = 1;
    return;
  }

  final config = jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
  final packages = (config['packages'] as List<dynamic>)
      .cast<Map<String, dynamic>>()
      .toList()
    ..sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

  final notices = <String>[
    '星记第三方组件声明\n'
        'Generated from the resolved dependency licenses. Application source is '
        'supplied separately; component licenses apply to their respective components.',
  ];

  for (final pkg in packages) {
    final name = pkg['name'] as String;
    if (name == 'xingji') continue;
    final rootUri = pkg['rootUri'] as String;
    final pkgDir = rootUri.startsWith('file:')
        ? Uri.parse(rootUri).toFilePath()
        : p.normalize(p.join(dartToolDir, Uri.decodeFull(rootUri)));
    for (final candidate in const ['LICENSE', 'LICENSE.txt', 'COPYING']) {
      final file = File(p.join(pkgDir, candidate));
      if (file.existsSync()) {
        notices.add(
          '\n========================================\n'
          '$name\n'
          '========================================\n'
          '${file.readAsStringSync()}',
        );
        break;
      }
    }
  }

  final sodiumDir = Directory(p.join(dartToolDir, 'hooks_runner', 'shared', 'sodium'));
  if (sodiumDir.existsSync()) {
    File? nativeLicense;
    for (final entity in sodiumDir.listSync(recursive: true)) {
      if (entity is File &&
          p.basename(entity.path) == 'LICENSE' &&
          p.basename(entity.parent.path) == 'libsodium-stable') {
        nativeLicense = entity;
        break;
      }
    }
    if (nativeLicense != null) {
      notices.add(
        '\n========================================\n'
        'libsodium native library\n'
        '========================================\n'
        '${nativeLicense.readAsStringSync()}',
      );
    }
  }

  notices.add(
    '\nSQLite native library: https://www.sqlite.org/copyright.html\n'
    'Microsoft Visual C++ runtime components (Windows only): https://visualstudio.microsoft.com/license-terms/\n'
    "Flutter engine and bundled component notices are also available in the application's open-source licenses page "
    '(Android: Settings > Appearance and information; Windows: Settings > Diagnostics).',
  );

  final out = File(p.join(projectRoot, 'docs', 'THIRD_PARTY_NOTICES.txt'));
  out.writeAsStringSync(notices.join('\n').replaceAll('\r\n', '\n'));
}
