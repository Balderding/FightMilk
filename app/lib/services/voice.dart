import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';

/// One voice the phone's speech app offers.
class VoiceInfo {
  final String name;
  final String lang; // BCP 47, e.g. "en-GB"
  final bool network; // needs the internet to speak: never used
  final bool installed;
  final int quality;
  const VoiceInfo(this.name, this.lang, {this.network = false, this.installed = true, this.quality = 300});

  factory VoiceInfo.fromMap(Map m) => VoiceInfo('${m['name']}', '${m['lang']}', network: m['network'] == true, installed: m['installed'] != false, quality: (m['quality'] as num?)?.toInt() ?? 0);
}

/// The voice for the cues: English (the cue texts are English), offline only, installed.
/// The phone's own region first ("en-GB" on a British phone), then any English, best quality first.
VoiceInfo? pickVoice(List<VoiceInfo> all, {String region = ''}) {
  final ok = [for (final v in all) if (!v.network && v.installed && v.lang.toLowerCase().startsWith('en')) v];
  if (ok.isEmpty) return null;
  final want = 'en-${region.toLowerCase()}';
  ok.sort((a, b) {
    final ra = a.lang.toLowerCase() == want ? 0 : 1, rb = b.lang.toLowerCase() == want ? 0 : 1;
    return ra != rb ? ra - rb : b.quality - a.quality;
  });
  return ok.first;
}

/// Says the cues through the phone's speech app (Kotlin: MainActivity "voices"/"say"). The words go
/// to that app on the phone; this app sends nothing anywhere. With no offline English voice it
/// stays silent and [problem] says why.
class Speaker {
  static const _ch = MethodChannel('workout/system');
  String region = '';
  VoiceInfo? _voice;
  bool _looked = false;
  String? problem;
  final List<String> said = []; // tests and the AI log read what was said

  /// Finds a voice once (starting the speech app). True when there is one.
  Future<bool> ready() async {
    if (_looked) return _voice != null;
    _looked = true;
    if (region.isEmpty) region = PlatformDispatcher.instance.locale.countryCode ?? '';
    try {
      final l = await _ch.invokeMethod<List<Object?>>('voices');
      if (l == null) {
        problem = 'The phone has no speech app working, so the cues stay silent.';
        return false;
      }
      _voice = pickVoice([for (final x in l) if (x is Map) VoiceInfo.fromMap(x)], region: region);
      problem = _voice == null ? 'No English voice that works offline is on this phone. Add one in Android Settings → Text-to-speech; until then the cues stay silent.' : null;
    } catch (_) {
      problem = 'The phone\'s speech app could not be started, so the cues stay silent.';
    }
    return _voice != null;
  }

  Future<void> say(String text) async {
    said.add(text);
    if (said.length > 50) said.removeAt(0);
    if (!await ready()) return;
    try {
      await _ch.invokeMethod('say', {'text': text, 'voice': _voice!.name});
    } catch (_) {
      // a cue that is not said never stops a workout
    }
  }

  Future<void> quiet() async {
    if (_voice == null) return;
    try {
      await _ch.invokeMethod('quiet');
    } catch (_) {}
  }

  /// Look again (after the person installs a voice).
  void reset() {
    _looked = false;
    _voice = null;
    problem = null;
  }
}
