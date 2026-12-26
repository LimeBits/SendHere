import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/update_checker.dart';

void main() {
  test('build number constant matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match =
        RegExp(r'^version:\s*([0-9.]+)\+(\d+)\s*$', multiLine: true)
            .firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml needs version: X.Y.Z+N');
    expect(match!.group(1), sendHereVersion);
    expect(int.parse(match.group(2)!), sendHereBuildNumber);
  });

  test('parses build number from release tag', () {
    expect(UpdateChecker.parseBuildNumber('v0.1.0-build50'), 50);
    expect(UpdateChecker.parseBuildNumber('v0.1.0-build9'), 9);
  });

  test('returns null for tags without a build number', () {
    expect(UpdateChecker.parseBuildNumber('latest'), isNull);
    expect(UpdateChecker.parseBuildNumber(''), isNull);
  });
}
