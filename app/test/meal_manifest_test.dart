// The meal camera must not cost a permission: no CAMERA, no location, in the app's own
// manifests or in any Android plugin manifest that Gradle merges into the app.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const forbidden = [
  'android.permission.CAMERA',
  'android.permission.ACCESS_FINE_LOCATION',
  'android.permission.ACCESS_COARSE_LOCATION',
  'android.permission.ACCESS_BACKGROUND_LOCATION',
  'android.permission.ACCESS_MEDIA_LOCATION',
];

/// Permission names a manifest asks for (uses-permission and uses-permission-sdk-23).
List<String> permissionsIn(String xml) => [
      for (final m in RegExp(r'<uses-permission(?:-sdk-23)?\b[^>]*android:name\s*=\s*"([^"]+)"', dotAll: true).allMatches(xml)) m.group(1)!
    ];

void main() {
  test('the app manifests ask for no camera or location', () {
    final files = [for (final v in ['main', 'debug', 'profile']) File('android/app/src/$v/AndroidManifest.xml')].where((f) => f.existsSync()).toList();
    expect(files, isNotEmpty);
    for (final f in files) {
      final perms = permissionsIn(f.readAsStringSync());
      for (final p in forbidden) {
        expect(perms, isNot(contains(p)), reason: '${f.path} asks for $p');
      }
    }
  });

  test('no Android plugin (image_picker included) adds camera or location to the merged manifest', () {
    final deps = File('.flutter-plugins-dependencies');
    expect(deps.existsSync(), isTrue, reason: 'run flutter pub get first');
    final j = jsonDecode(deps.readAsStringSync()) as Map<String, dynamic>;
    final android = ((j['plugins'] as Map)['android'] as List).cast<Map>();
    final names = [for (final p in android) p['name'] as String];
    expect(names, contains('image_picker_android'), reason: 'the camera picker must be among the checked plugins');
    var checked = 0;
    for (final p in android) {
      final dir = p['path'] as String;
      final f = File('$dir${dir.endsWith('/') || dir.endsWith(r'\') ? '' : '/'}android/src/main/AndroidManifest.xml');
      if (!f.existsSync()) continue;
      checked++;
      final perms = permissionsIn(f.readAsStringSync());
      for (final x in forbidden) {
        expect(perms, isNot(contains(x)), reason: '${p['name']} adds $x');
      }
    }
    expect(checked, greaterThan(0));
  });

  test('the permission reader finds both spellings', () {
    const xml = '<manifest><uses-permission android:name="android.permission.CAMERA"/>\n'
        '<uses-permission-sdk-23\n  android:name="android.permission.ACCESS_FINE_LOCATION" /></manifest>';
    expect(permissionsIn(xml), ['android.permission.CAMERA', 'android.permission.ACCESS_FINE_LOCATION']);
  });
}
