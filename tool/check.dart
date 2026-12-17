import 'dart:io';

import 'package:path/path.dart' as p;

import 'collect_notices.dart';

/// Cross-platform verification and Android build entry point for contributors
/// on Linux, macOS, and Windows (no PowerShell dependency).
///
/// Usage:
///   dart run tool/check.dart
///   dart run tool/check.dart --skip-tests --notices --build-android
Future<void> main(List<String> args) async {
  final skipTests = args.contains('--skip-tests');
  final writeNotices = args.contains('--notices');
  final buildAndroid = args.contains('--build-android');
  final root = Directory.current.path;

  final pubspec = File(p.join(root, 'pubspec.yaml')).readAsStringSync();
  final match = RegExp(
    r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$',
    multiLine: true,
  ).firstMatch(pubspec);
  if (match == null) {
    stderr.writeln("pubspec.yaml has no valid 'version: x.y.z+n' line.");
    exit(1);
  }
  final appVersion = match.group(1)!;
  final androidBuild = File(
    p.join(root, 'tool', 'android_build_number.txt'),
  ).readAsStringSync().trim();
  if (!RegExp(r'^\d+$').hasMatch(androidBuild)) {
    stderr.writeln('tool/android_build_number.txt must contain one integer.');
    exit(1);
  }

  await _run('flutter', ['pub', 'get']);
  await _run('flutter', ['analyze', '--no-pub']);
  if (!skipTests) {
    await _run('flutter', ['test', '--no-pub', '--concurrency=1']);
  }
  if (writeNotices || buildAndroid) {
    collectNotices(root);
  }
  if (buildAndroid) {
    await _run('flutter', [
      'build',
      'apk',
      '--release',
      '--no-pub',
      '--target=lib/main.dart',
      '--build-number=$androidBuild',
    ]);
    final built = File(
      p.join(root, 'build', 'app', 'outputs', 'flutter-apk', 'app-release.apk'),
    );
    final outDir = Directory(p.join(root, 'dist', 'android'))
      ..createSync(recursive: true);
    final target = p.join(outDir.path, 'XingJi-$appVersion-Android.apk');
    built.copySync(target);
    stdout.writeln('Built Android APK: $target (build $androidBuild)');
  }
}

Future<void> _run(String executable, List<String> arguments) async {
  stdout.writeln('> $executable ${arguments.join(' ')}');
  final process = await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.inheritStdio,
    runInShell: Platform.isWindows,
  );
  final code = await process.exitCode;
  if (code != 0) exit(code);
}
