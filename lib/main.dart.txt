/// Shadow Protocol - app bootstrap, procedural audio, menus and touch HUD.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'iso_missions.dart';
import 'iso_world.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  SaveData.instance.load();
  unawaited(Sfx.instance.init());
  runApp(const ShadowProtocolApp());
}

// ─────────────────────────── Procedural audio ───────────────────────────

/// Synthesizes every sound as 16-bit mono PCM WAV data at runtime.
class PcmSynth {
  static const int rate = 22050;

  static Uint8List wav(List<double> samples) {
    final data = ByteData(44 + samples.length * 2);
    void tag(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    data.setUint32(4, 36 + samples.length * 2, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    data.setUint32(40, samples.length * 2, Endian.little);
    for (var i = 0; i < samples.length; i++) {
      data.setInt16(44 + i * 2, (samples[i].clamp(-1.0, 1.0) * 32000).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }

  static List<double> _gen(double seconds, double Function(double t, double noise, double low) f,
      {double smooth = 0.15}) {
    final rng = math.Random(42);
    var low = 0.0;
    return List.generate((seconds * rate).round(), (i) {
      final noise = rng.nextDouble() * 2 - 1;
      low += (noise - low) * smooth;
      return f(i / rate, noise, low);
    });
  }

  static double _sin(double freq, double t) => math.sin(2 * math.pi * freq * t);
  static double _decay(double t, double k) => math.exp(-t * k);

  static List<double> _click(double t, double at, double freq) =>
      t < at ? [0] : [_sin(freq, t - at) * _decay(t - at, 110)];

  static Map<String, Uint8List> build() {
    final samples = <String, List<double>>{
      // Suppressed pistol: a short filtered puff with a low thump.
      'shot': _gen(0.18, (t, n, l) => l * 1.3 * _decay(t, 30) + _sin(140, t) * 0.5 * _decay(t, 40) + n * 0.25 * _decay(t, 120), smooth: 0.35),
      'enemyShot': _gen(0.28, (t, n, l) => n * 0.7 * _decay(t, 22) + l * _decay(t, 12) + _sin(90, t) * 0.5 * _decay(t, 16), smooth: 0.2),
      'boom': _gen(1.4, (t, n, l) => (l * 3.2 + _sin(55 - t * 20, t) * 0.8 + n * 0.3 * _decay(t, 9)) * _decay(t, 3.2), smooth: 0.06),
      'pick': _gen(0.1, (t, n, l) => _click(t, 0, 2100).first * 0.6 + _click(t, 0.035, 3100).first * 0.45),
      'pickBad': _gen(0.22, (t, n, l) => (_sin(150, t).sign * 0.35 + n * 0.15) * _decay(t, 11)),
      'unlock': _gen(0.42, (t, n, l) => _click(t, 0, 900).first * 0.6 + _click(t, 0.09, 1300).first * 0.6 + (t > 0.18 ? _sin(1760, t) * 0.3 * _decay(t - 0.18, 12) : 0)),
      'step': _gen(0.09, (t, n, l) => l * 0.55 * _decay(t, 55), smooth: 0.09),
      'stepRun': _gen(0.11, (t, n, l) => l * 1.2 * _decay(t, 42) + _sin(80, t) * 0.2 * _decay(t, 40), smooth: 0.12),
      // Electric sparks: crackling bursts of bright noise.
      'spark': _gen(0.6, (t, n, l) => (n - l) * ((t * 47).floor() % 3 == 0 ? 0.75 : 0.08) * _decay(t, 5) + _sin(2600 - t * 2500, t) * 0.2 * _decay(t, 9)),
      'alarm': _gen(1.0, (t, n, l) {
        final sweep = t < 0.5 ? t : 1 - t;
        final phase = 2 * math.pi * (520 * t + 380 * (t < 0.5 ? t * t : sweep * -sweep + 0.5));
        return (math.sin(phase) * 0.35 + math.sin(phase * 2) * 0.1);
      }),
      'alert': _gen(0.34, (t, n, l) => _sin(t < 0.12 ? 660 : 990, t).sign * 0.22 * (t < 0.3 ? 1 : 0)),
      'beep': _gen(0.08, (t, n, l) => _sin(1900, t) * 0.4),
      'reload': _gen(0.55, (t, n, l) => _click(t, 0, 700).first * 0.6 + _click(t, 0.28, 1100).first * 0.55 + _click(t, 0.42, 1600).first * 0.5 + (t < 0.06 ? l : 0)),
      'empty': _gen(0.07, (t, n, l) => _click(t, 0, 1500).first * 0.5),
      'hurt': _gen(0.25, (t, n, l) => (_sin(190 - t * 300, t) * 0.6 + l * 0.6) * _decay(t, 12)),
      'kill': _gen(0.3, (t, n, l) => (l * 1.4 + _sin(70, t) * 0.5) * _decay(t, 15), smooth: 0.07),
      'takedown': _gen(0.3, (t, n, l) => (l * 1.6 + _sin(95, t) * 0.4) * _decay(t, 13), smooth: 0.1),
      'ui': _gen(0.06, (t, n, l) => _sin(1250, t) * 0.25 * _decay(t, 40)),
      'pickup': _gen(0.22, (t, n, l) => _sin(t < 0.08 ? 880 : 1320, t) * 0.3 * _decay(t, 7)),
      'heal': _gen(0.5, (t, n, l) => _sin(440 + t * 900, t) * 0.3 * math.sin(math.pi * t / 0.5)),
    };
    return samples.map((k, v) => MapEntry(k, wav(v)));
  }
}

class Sfx {
  Sfx._();
  static final Sfx instance = Sfx._();

  final Map<String, List<AudioPlayer>> _pool = {};
  final Map<String, int> _next = {};
  bool _ready = false;
  bool _alarmOn = false;

  Future<void> init() async {
    try {
      // Never take audio focus, so effects do not cut each other off on Android.
      await AudioPlayer.global.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.game,
          audioFocus: AndroidAudioFocus.none,
        ),
      ));
    } catch (_) {
      // Not supported on every platform.
    }
    for (final entry in PcmSynth.build().entries) {
      try {
        final voices = const {'shot', 'enemyShot', 'step', 'stepRun', 'pick'}.contains(entry.key) ? 3 : 1;
        final players = <AudioPlayer>[];
        for (var i = 0; i < voices; i++) {
          final p = AudioPlayer();
          await p.setReleaseMode(entry.key == 'alarm' ? ReleaseMode.loop : ReleaseMode.stop);
          await p.setSource(BytesSource(entry.value, mimeType: 'audio/wav'));
          players.add(p);
        }
        _pool[entry.key] = players;
      } catch (e) {
        debugPrint('Audio unavailable for ${entry.key}: $e');
      }
    }
    _ready = true;
    if (_alarmOn) unawaited(_start('alarm', 0.6));
  }

  Future<void> _start(String name, double gain) async {
    final players = _pool[name];
    if (players == null) return;
    final i = (_next[name] ?? 0) % players.length;
    _next[name] = i + 1;
    try {
      await players[i].stop();
      await players[i].setVolume(gain * SaveData.instance.volume);
      await players[i].resume();
    } catch (_) {}
  }

  void play(String name) {
    final save = SaveData.instance;
    if (save.haptics && (name == 'hurt' || name == 'boom')) {
      HapticFeedback.heavyImpact();
    } else if (save.haptics && (name == 'shot' || name == 'pickBad')) {
      HapticFeedback.lightImpact();
    }
    if (name == 'alarmStart') {
      _alarmOn = true;
      if (_ready && save.sound) unawaited(_start('alarm', 0.6));
    } else if (name == 'alarmStop') {
      stopAlarm();
    } else if (_ready && save.sound) {
      unawaited(_start(name, name.startsWith('step') ? 0.5 : 1));
    }
  }

  void stopAlarm() {
    _alarmOn = false;
    for (final p in _pool['alarm'] ?? const <AudioPlayer>[]) {
      p.stop().catchError((_) {});
    }
  }
}

// ─────────────────────────────── Save data ───────────────────────────────

class Upgrade {
  const Upgrade(this.id, this.name, this.description, this.costs, this.icon);
  final String id, name, description;
  final List<int> costs;
  final IconData icon;
}

const List<Upgrade> kUpgrades = [
  Upgrade('mag', 'EXTENDED MAGAZINE', '+2 rounds per magazine, +7 reserve', [200, 350, 500], Icons.view_week),
  Upgrade('vest', 'KEVLAR WEAVE', '+25 maximum health', [250, 400, 600], Icons.shield),
  Upgrade('quiet', 'SUPPRESSOR MK II', 'Quieter pistol shots', [200, 400], Icons.volume_off),
  Upgrade('boots', 'SOFT SOLES', 'Running makes less noise', [200, 400], Icons.directions_run),
  Upgrade('demo', 'DEMOLITION POUCH', '+1 C4 and +1 proximity mine', [250, 450], Icons.hardware),
  Upgrade('med', 'FIELD MEDIC', '+1 medkit', [200, 350], Icons.medical_services),
  Upgrade('pick', 'PRO LOCKPICKS', 'Longer glint, gentler mistakes, 7-pin security locks', [500], Icons.vpn_key),
];

/// Progress is stored as JSON in the app's private data directory.
class SaveData {
  SaveData._();
  static final SaveData instance = SaveData._();

  int credits = 0;
  int unlocked = 1;
  final Map<String, int> levels = {};
  final Set<int> completed = {};
  bool sound = true;
  bool haptics = true;
  double volume = 0.8;

  File get _file => File('${Directory.systemTemp.parent.path}/shadow_protocol_save.json');

  void load() {
    try {
      final j = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      credits = j['credits'] as int? ?? 0;
      unlocked = j['unlocked'] as int? ?? 1;
      levels
        ..clear()
        ..addAll((j['levels'] as Map<String, dynamic>? ?? {}).map((k, v) => MapEntry(k, v as int)));
      completed
        ..clear()
        ..addAll((j['completed'] as List? ?? []).cast<int>());
      sound = j['sound'] as bool? ?? true;
      haptics = j['haptics'] as bool? ?? true;
      volume = (j['volume'] as num? ?? 0.8).toDouble();
    } catch (_) {
      // First launch, or storage is unavailable.
    }
  }

  void store() {
    try {
      _file.writeAsStringSync(jsonEncode({
        'credits': credits,
        'unlocked': unlocked,
        'levels': levels,
        'completed': completed.toList(),
        'sound': sound,
        'haptics': haptics,
        'volume': volume,
      }));
    } catch (_) {}
  }

  void reset() {
    credits = 0;
    unlocked = 1;
    levels.clear();
    completed.clear();
    store();
  }

  int level(String id) => levels[id] ?? 0;

  Loadout get loadout => Loadout(
        maxHp: 100 + level('vest') * 25,
        magSize: 7 + level('mag') * 2,
        reserve: 28 + level('mag') * 7,
        c4: 3 + level('demo'),
        mines: 3 + level('demo'),
        medkits: 1 + level('med'),
        gunNoise: 2.6 - level('quiet') * 0.8,
        stepNoise: 2.8 - level('boots') * 0.8,
        lockpickPro: level('pick') > 0,
      );
}

// ──────────────────────────────── Shared UI ────────────────────────────────

class ShadowProtocolApp extends StatelessWidget {
  const ShadowProtocolApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shadow Protocol',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: const ColorScheme.dark(primary: kCyan, surface: Color(0xFF070B0F)),
        scaffoldBackgroundColor: const Color(0xFF05080B),
      ),
      home: const MainMenuScreen(),
    );
  }
}

const TextStyle kHeading = TextStyle(color: kCyan, fontWeight: FontWeight.w900, letterSpacing: 1.5);
const TextStyle kBody = TextStyle(color: Color(0xFFD5E2EA), fontSize: 13, height: 1.4);

BoxDecoration panelDecoration({bool active = false, Color color = kPanel}) => BoxDecoration(
      color: active ? const Color(0xE0123346) : color,
      border: Border.all(color: active ? kCyan : const Color(0xFF1B6C92), width: active ? 2 : 1.2),
    );

class TacButton extends StatelessWidget {
  const TacButton(this.label, {super.key, required this.onTap, this.icon, this.width, this.filled = false});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double? width;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final fg = !enabled
        ? const Color(0xFF52666F)
        : filled
            ? const Color(0xFF041018)
            : Colors.white;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled
          ? () {
              Sfx.instance.play('ui');
              onTap!();
            }
          : null,
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        decoration: BoxDecoration(
          color: filled && enabled ? kCyan : kPanel,
          border: Border.all(color: enabled ? const Color(0xFF1B6C92) : const Color(0xFF1C2D36), width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[Icon(icon, size: 18, color: filled && enabled ? fg : kCyan), const SizedBox(width: 10)],
            Flexible(child: Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w800, letterSpacing: 1.1, fontSize: 14))),
          ],
        ),
      ),
    );
  }
}

/// Animated isometric blueprint used behind the menus.
class _Backdrop extends StatefulWidget {
  const _Backdrop({required this.child});
  final Widget child;
  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<_Backdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        CustomPaint(painter: _BackdropPainter(_anim)),
        SafeArea(child: widget.child),
      ]),
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.t) : super(repaint: t);
  final Animation<double> t;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0x1A2EC4F1)
      ..strokeWidth = 1;
    for (var x = -size.width; x < size.width * 2; x += 56) {
      canvas.drawLine(Offset(x, 0), Offset(x + size.height * 2, size.height), paint);
      canvas.drawLine(Offset(x, 0), Offset(x - size.height * 2, size.height), paint);
    }
    void block(double bx, double by, double w, double h) {
      final o = Offset(bx, by);
      void face(List<Offset> pts, Color c) =>
          canvas.drawPath(Path()..addPolygon(pts.map((p) => p + o).toList(), true), Paint()..color = c);
      face([Offset(-w, -h), Offset(0, w / 2 - h), Offset(0, w / 2), Offset.zero.translate(-w, 0)], const Color(0x40C9D0CC));
      face([Offset(0, w / 2 - h), Offset(w, -h), Offset(w, 0), Offset(0, w / 2)], const Color(0x66E9ECE6));
      face([Offset(-w, -h), Offset(0, -w / 2 - h), Offset(w, -h), Offset(0, w / 2 - h)], const Color(0x55FFFFFF));
    }

    block(size.width * 0.72, size.height * 0.56, 90, 60);
    block(size.width * 0.86, size.height * 0.74, 60, 60);
    block(size.width * 0.60, size.height * 0.82, 44, 34);
    final y = t.value * size.height;
    canvas.drawRect(Rect.fromLTWH(0, y, size.width, 2), Paint()..color = const Color(0x332EC4F1));
  }

  @override
  bool shouldRepaint(_BackdropPainter oldDelegate) => false;
}

class _ScreenHeader extends StatelessWidget {
  const _ScreenHeader(this.title, {this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Row(children: [
          TacButton('BACK', icon: Icons.arrow_back, onTap: () => Navigator.of(context).pop()),
          const SizedBox(width: 18),
          Expanded(child: Text(title, style: kHeading.copyWith(fontSize: 22))),
          if (trailing != null) trailing!,
        ]),
      );
}

// ───────────────────────────────── Menus ─────────────────────────────────

class MainMenuScreen extends StatelessWidget {
  const MainMenuScreen({super.key});

  void _open(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    return _Backdrop(
      child: Align(
        alignment: Alignment.centerLeft,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('SHADOW PROTOCOL', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w900, letterSpacing: 4, color: Colors.white)),
                const Text('TACTICAL INFILTRATION', style: TextStyle(color: kCyan, letterSpacing: 6, fontSize: 13, fontWeight: FontWeight.w700)),
                const SizedBox(height: 26),
                TacButton('CAMPAIGN', width: 260, filled: true, icon: Icons.play_arrow, onTap: () => _open(context, const MissionSelectScreen())),
                const SizedBox(height: 10),
                TacButton('ARMORY', width: 260, icon: Icons.build, onTap: () => _open(context, const ArmoryScreen())),
                const SizedBox(height: 10),
                TacButton('SETTINGS', width: 260, icon: Icons.settings, onTap: () => _open(context, const SettingsScreen())),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MissionSelectScreen extends StatefulWidget {
  const MissionSelectScreen({super.key});
  @override
  State<MissionSelectScreen> createState() => _MissionSelectScreenState();
}

class _MissionSelectScreenState extends State<MissionSelectScreen> {
  Future<void> _start(MissionDef first) async {
    MissionDef? mission = first;
    while (mission != null && mounted) {
      final m = mission;
      // The game screen pops with the next mission id to continue the campaign.
      final next = await Navigator.of(context).push<int>(MaterialPageRoute(builder: (_) => GameScreen(mission: m)));
      if (mounted) setState(() {});
      mission = next == null ? null : kMissions[next];
    }
  }

  @override
  Widget build(BuildContext context) {
    final save = SaveData.instance;
    return _Backdrop(
      child: Column(children: [
        const _ScreenHeader('SELECT MISSION'),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final m in kMissions) ...[
                  if (m.id > 0) const SizedBox(width: 12),
                  Expanded(child: _card(m, m.id < save.unlocked, save.completed.contains(m.id))),
                ],
              ],
            ),
          ),
        ),
      ]),
    );
  }

  Widget _card(MissionDef m, bool open, bool done) {
    return GestureDetector(
      key: ValueKey('mission-${m.id}'),
      onTap: open ? () => _start(m) : null,
      child: Container(
        decoration: panelDecoration(active: open && !done),
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('MISSION ${m.id + 1}', style: kHeading.copyWith(fontSize: 12)),
            const Spacer(),
            Icon(done ? Icons.check_circle : open ? Icons.radio_button_unchecked : Icons.lock,
                size: 18, color: done ? const Color(0xFF35E08A) : kCyan),
          ]),
          const SizedBox(height: 6),
          Text(m.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: Colors.white)),
          const SizedBox(height: 8),
          Expanded(
            child: Text(open ? m.briefing : 'Complete the previous mission to unlock.',
                style: kBody.copyWith(fontSize: 11.5), overflow: TextOverflow.fade),
          ),
          Text('REWARD ${m.reward} CR', style: const TextStyle(color: Color(0xFFFFC83D), fontWeight: FontWeight.w800, fontSize: 12)),
        ]),
      ),
    );
  }
}

class ArmoryScreen extends StatefulWidget {
  const ArmoryScreen({super.key});
  @override
  State<ArmoryScreen> createState() => _ArmoryScreenState();
}

class _ArmoryScreenState extends State<ArmoryScreen> {
  @override
  Widget build(BuildContext context) {
    final save = SaveData.instance;
    return _Backdrop(
      child: Column(children: [
        _ScreenHeader('ARMORY', trailing: Text('${save.credits} CR', style: const TextStyle(color: Color(0xFFFFC83D), fontSize: 20, fontWeight: FontWeight.w900))),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            children: [
              for (final u in kUpgrades) _row(u, save),
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Earn credits by completing missions. Finish without alarms for a bonus.', style: kBody),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _row(Upgrade u, SaveData save) {
    final level = save.level(u.id);
    final maxed = level >= u.costs.length;
    final cost = maxed ? 0 : u.costs[level];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: panelDecoration(),
      child: Row(children: [
        Icon(u.icon, color: kCyan),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(u.name, style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.white)),
            Text(u.description, style: kBody.copyWith(fontSize: 11.5)),
          ]),
        ),
        for (var i = 0; i < u.costs.length; i++)
          Container(width: 16, height: 6, margin: const EdgeInsets.only(right: 4), color: i < level ? kCyan : const Color(0xFF173B4C)),
        const SizedBox(width: 12),
        TacButton(
          maxed ? 'MAXED' : '$cost CR',
          width: 120,
          onTap: maxed || save.credits < cost
              ? null
              : () => setState(() {
                    save.credits -= cost;
                    save.levels[u.id] = level + 1;
                    save.store();
                  }),
        ),
      ]),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final save = SaveData.instance;
    Widget toggle(String label, bool value, void Function(bool) set) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TacButton('$label: ${value ? 'ON' : 'OFF'}', width: 340, onTap: () => setState(() {
                set(!value);
                save.store();
              })),
        );
    return _Backdrop(
      child: Column(children: [
        const _ScreenHeader('SETTINGS'),
        Expanded(
          child: SingleChildScrollView(
            child: Column(children: [
              toggle('SOUND EFFECTS', save.sound, (v) => save.sound = v),
              toggle('VIBRATION', save.haptics, (v) => save.haptics = v),
              SizedBox(
                width: 340,
                child: Row(children: [
                  const Text('VOLUME', style: TextStyle(fontWeight: FontWeight.w800)),
                  Expanded(
                    child: Slider(
                      value: save.volume,
                      onChanged: (v) => setState(() => save.volume = v),
                      onChangeEnd: (_) {
                        save.store();
                        Sfx.instance.play('pickup');
                      },
                    ),
                  ),
                ]),
              ),
              TacButton('RESET PROGRESS', width: 340, icon: Icons.delete_outline, onTap: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Reset all progress?'),
                    content: const Text('Credits, upgrades and unlocked missions will be erased.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('CANCEL')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('RESET')),
                    ],
                  ),
                );
                if (ok == true && mounted) setState(save.reset);
              }),
              const SizedBox(height: 16),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ──────────────────────────────── Game screen ────────────────────────────────

enum GameOverlay { briefing, none, inventory, pause, help, end }

class GameScreen extends StatefulWidget {
  const GameScreen({super.key, required this.mission});
  final MissionDef mission;
  @override
  State<GameScreen> createState() => GameScreenState();
}

class GameScreenState extends State<GameScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late World world;
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  GameOverlay overlay = GameOverlay.briefing;
  final ValueNotifier<(Offset?, Offset)> _joy = ValueNotifier((null, Offset.zero));
  int? _joyPointer;
  Offset _stick = Offset.zero;
  final Map<int, (Offset, Duration)> _downs = {};
  int _earned = 0;
  bool _lockOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _newWorld();
    _ticker = createTicker(_tick)..start();
  }

  void _newWorld() {
    world = World(widget.mission, SaveData.instance.loadout,
        onSound: Sfx.instance.play, seed: DateTime.now().millisecondsSinceEpoch);
    world.hudTick.addListener(_watchWorld);
    _stick = Offset.zero;
    _joyPointer = null;
    _joy.value = (null, Offset.zero);
    _lockOpen = false;
    _earned = 0;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Sfx.instance.stopAlarm();
    _ticker.dispose();
    world.hudTick.removeListener(_watchWorld);
    world.dispose();
    _joy.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && overlay == GameOverlay.none) {
      _setOverlay(GameOverlay.pause);
    }
  }

  void _tick(Duration now) {
    final dt = math.min(0.05, (now - _last).inMicroseconds / 1e6);
    _last = now;
    if (overlay == GameOverlay.none || overlay == GameOverlay.end) {
      world.update(dt, overlay == GameOverlay.none ? _stick : Offset.zero);
    }
  }

  void _watchWorld() {
    // Rebuild only when a screen-level overlay has to change.
    if (_lockOpen != (world.lockTarget != null)) {
      setState(() => _lockOpen = world.lockTarget != null);
    }
    if (world.status != WorldStatus.playing && overlay != GameOverlay.end) {
      _finish();
    }
  }

  void _finish() {
    if (world.status == WorldStatus.won) {
      final save = SaveData.instance;
      final first = !save.completed.contains(widget.mission.id);
      _earned = (first ? widget.mission.reward : widget.mission.reward ~/ 3) +
          (world.alarms == 0 ? 150 : 0) +
          world.camerasDestroyed * 25;
      save.credits += _earned;
      save.completed.add(widget.mission.id);
      save.unlocked = math.max(save.unlocked, math.min(kMissions.length, widget.mission.id + 2));
      save.store();
    }
    _setOverlay(GameOverlay.end);
  }

  void _setOverlay(GameOverlay next) {
    if (next != GameOverlay.none && next != GameOverlay.end) {
      Sfx.instance.stopAlarm();
    } else if (next == GameOverlay.none && world.alarm) {
      Sfx.instance.play('alarmStart');
    }
    _stick = Offset.zero;
    _joyPointer = null;
    _joy.value = (null, Offset.zero);
    setState(() => overlay = next);
  }

  void _restart() {
    Sfx.instance.stopAlarm();
    final old = world;
    old.hudTick.removeListener(_watchWorld);
    setState(() {
      _newWorld();
      overlay = GameOverlay.briefing;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  // ── Touch input: floating joystick on the left, tap-to-aim anywhere ──

  void _pointerDown(PointerDownEvent e, Size size) {
    _downs[e.pointer] = (e.localPosition, e.timeStamp);
    if (_joyPointer == null && e.localPosition.dx < size.width * 0.45 && e.localPosition.dy > 90) {
      _joyPointer = e.pointer;
      _joy.value = (e.localPosition, e.localPosition);
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    if (e.pointer != _joyPointer) return;
    var origin = _joy.value.$1!;
    var d = e.localPosition - origin;
    const radius = 52.0;
    if (d.distance > radius) {
      // The base follows the thumb so reversing direction stays quick.
      origin += d / d.distance * (d.distance - radius);
      d = e.localPosition - origin;
    }
    _stick = d / radius;
    _joy.value = (origin, origin + d);
  }

  void _pointerUp(PointerEvent e, Size size) {
    final down = _downs.remove(e.pointer);
    if (e.pointer == _joyPointer) {
      _joyPointer = null;
      _stick = Offset.zero;
      _joy.value = (null, Offset.zero);
    }
    if (e is PointerUpEvent &&
        down != null &&
        (e.localPosition - down.$1).distance < 14 &&
        e.timeStamp - down.$2 < const Duration(milliseconds: 300)) {
      world.tapAt(ViewTransform(world, size).toIso(e.localPosition));
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (world.lockTarget != null) {
          world.cancelLockpick();
        } else if (overlay == GameOverlay.none) {
          _setOverlay(GameOverlay.pause);
        } else if (overlay == GameOverlay.inventory || overlay == GameOverlay.pause || overlay == GameOverlay.help) {
          _setOverlay(GameOverlay.none);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(builder: (context, constraints) {
          final size = constraints.biggest;
          return Stack(fit: StackFit.expand, children: [
            Listener(
              key: const ValueKey('world'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _pointerDown(e, size),
              onPointerMove: _pointerMove,
              onPointerUp: (e) => _pointerUp(e, size),
              onPointerCancel: (e) => _pointerUp(e, size),
              child: RepaintBoundary(child: CustomPaint(painter: IsoPainter(world), size: size)),
            ),
            IgnorePointer(child: CustomPaint(painter: _JoystickPainter(_joy))),
            SafeArea(
              child: ValueListenableBuilder<int>(
                valueListenable: world.hudTick,
                builder: (context, _, __) => LayoutBuilder(builder: (context, c) => _hud(c.biggest)),
              ),
            ),
            if (_lockOpen && world.lockTarget != null && overlay == GameOverlay.none)
              LockpickOverlay(
                key: ValueKey(world.lockTarget),
                pins: world.lockTarget!.security ? (world.loadout.lockpickPro ? 7 : 8) : 6,
                pro: world.loadout.lockpickPro,
                onSound: Sfx.instance.play,
                onMistake: () {
                  final door = world.lockTarget;
                  if (door != null) world.makeNoise(door.x + 0.5, door.y + 0.5, 2.2);
                },
                onSuccess: () {
                  final door = world.lockTarget;
                  if (door != null) world.unlockDoor(door);
                },
                onCancel: world.cancelLockpick,
              ),
            if (overlay == GameOverlay.briefing) _briefing(),
            if (overlay == GameOverlay.inventory) _inventory(),
            if (overlay == GameOverlay.pause) _pause(),
            if (overlay == GameOverlay.help) _help(),
            if (overlay == GameOverlay.end) _end(),
          ]);
        }),
      ),
    );
  }

  // ── HUD ──

  Widget _hud(Size size) {
    final p = world.player;
    final maxHp = world.loadout.maxHp;
    final hp = p.hp / maxHp;
    final action = world.contextAction;
    final (primaryLabel, primaryIcon) = switch (p.weapon) {
      Weapon.none => ('HOLSTERED', Icons.pan_tool),
      Weapon.pistol => ('SHOOT', Icons.gps_fixed),
      Weapon.c4 => ('PLANT', Icons.hardware),
      Weapon.mine => ('DROP MINE', Icons.adjust),
      Weapon.medkit => ('USE', Icons.medical_services),
    };
    final slotWidth = math.min(136.0, math.max(110.0, size.width - 510));
    return Stack(children: [
      // Objective and health.
      Positioned(
        left: 10,
        top: 8,
        child: IgnorePointer(
          child: Container(
            width: 264,
            padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
            decoration: panelDecoration(),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.article, size: 14, color: kCyan),
                const SizedBox(width: 6),
                Text('PRIMARY OBJECTIVE', style: kHeading.copyWith(fontSize: 12, letterSpacing: 0.8)),
              ]),
              const SizedBox(height: 3),
              Text(world.objective, style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Row(children: [
                const Text('HP ', style: TextStyle(color: Color(0xFF9FB6C3), fontSize: 10, fontWeight: FontWeight.w800)),
                Expanded(
                  child: LinearProgressIndicator(
                    value: hp,
                    minHeight: 7,
                    backgroundColor: const Color(0xFF1D2A32),
                    color: hp > 0.5 ? const Color(0xFF35E08A) : hp > 0.25 ? const Color(0xFFFFC400) : const Color(0xFFFF453A),
                  ),
                ),
                SizedBox(width: 34, child: Text('${p.hp}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white))),
              ]),
            ]),
          ),
        ),
      ),
      // Status line.
      if (world.messageT > 0 || world.alarm)
        Positioned(
          top: 86,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                color: world.alarm ? const Color(0xD0701410) : const Color(0xB0101820),
                child: Text(world.messageT > 0 ? world.message : 'ALARM ACTIVE  ${world.alarmT.ceil()}s',
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1)),
              ),
            ),
          ),
        ),
      // Help and system buttons.
      Positioned(
        right: 10,
        top: 8,
        child: Row(children: [
          _topButton('?', null, () => _setOverlay(GameOverlay.help)),
          const SizedBox(width: 8),
          _topButton('SYSTEM', Icons.settings, () => _setOverlay(GameOverlay.pause)),
        ]),
      ),
      // Weapon slot.
      Positioned(
        right: math.max(286.0, (size.width - slotWidth) / 2),
        bottom: 10,
        child: GestureDetector(
          key: const ValueKey('weapon-slot'),
          behavior: HitTestBehavior.opaque,
          onTap: () => _setOverlay(GameOverlay.inventory),
          child: _weaponCard(p.weapon, width: slotWidth, height: 64, showBullets: true),
        ),
      ),
      // Action cluster.
      Positioned(
        right: 134,
        bottom: 14,
        child: _roundButton(const ValueKey('primary'), primaryLabel, primaryIcon, 80, world.primaryAction,
            color: const Color(0xFFE5483D), dim: p.weapon == Weapon.none),
      ),
      Positioned(
        right: 222,
        bottom: 14,
        child: _roundButton(const ValueKey('reload'), p.reloadT > 0 ? '...' : 'RELOAD', Icons.refresh, 56, world.reload,
            dim: p.weapon != Weapon.pistol || p.mag >= world.loadout.magSize || p.reserve <= 0),
      ),
      Positioned(
        right: 144,
        bottom: 102,
        child: _roundButton(const ValueKey('inventory'), 'ITEMS', Icons.work, 56, () => _setOverlay(GameOverlay.inventory)),
      ),
      if (action != null && world.lockTarget == null)
        Positioned(
          right: 10,
          bottom: 136,
          child: GestureDetector(
            key: const ValueKey('context'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => world.runContextAction(),
            child: Container(
              width: 128,
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: action.kind == ContextKind.plantC4 || action.kind == ContextKind.takedown ? const Color(0xF0D6321F) : const Color(0xF0169BC7),
                border: Border.all(color: Colors.white70, width: 1.5),
              ),
              child: Text(action.label, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w900, letterSpacing: 0.8)),
            ),
          ),
        ),
      Positioned(
        right: 10,
        bottom: 10,
        child: IgnorePointer(
          child: RepaintBoundary(child: CustomPaint(size: const Size(118, 118), painter: MinimapPainter(world))),
        ),
      ),
    ]);
  }

  Widget _topButton(String label, IconData? icon, VoidCallback onTap) => GestureDetector(
        key: ValueKey('top-$label'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          Sfx.instance.play('ui');
          onTap();
        },
        child: Container(
          height: 36,
          constraints: const BoxConstraints(minWidth: 40),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: panelDecoration(),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (icon != null) ...[Icon(icon, size: 15, color: kCyan), const SizedBox(width: 6)],
            Text(label, style: kHeading.copyWith(fontSize: 13)),
          ]),
        ),
      );

  Widget _roundButton(Key key, String label, IconData icon, double size, VoidCallback onTap, {Color color = kCyan, bool dim = false}) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => onTap(),
      child: Opacity(
        opacity: dim ? 0.45 : 1,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xB0101820),
            border: Border.all(color: color, width: 2.5),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: size * 0.34, color: Colors.white),
            Text(label, textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: size > 70 ? 10 : 8.5, fontWeight: FontWeight.w900)),
          ]),
        ),
      ),
    );
  }

  String _count(Weapon w) {
    final p = world.player;
    return switch (w) {
      Weapon.none => '',
      Weapon.pistol => '${p.mag}/${p.reserve}',
      Weapon.c4 => '${p.c4}',
      Weapon.mine => '${p.mines}',
      Weapon.medkit => '${p.medkits}',
    };
  }

  static const Map<Weapon, String> _names = {
    Weapon.none: 'NONE',
    Weapon.pistol: 'PISTOL',
    Weapon.c4: 'C4',
    Weapon.mine: 'MINE',
    Weapon.medkit: 'MEDKIT',
  };

  Widget _weaponCard(Weapon w, {required double width, required double height, bool selected = false, bool showBullets = false}) {
    final p = world.player;
    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: panelDecoration(active: selected),
      child: Column(children: [
        Expanded(child: CustomPaint(painter: _WeaponIconPainter(w), size: Size.infinite)),
        Row(children: [
          Expanded(child: Text(_names[w]!, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800))),
          Text(_count(w), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800)),
        ]),
        if (showBullets && w == Weapon.pistol)
          SizedBox(
            height: 8,
            child: Row(children: [
              for (var i = 0; i < world.loadout.magSize; i++)
                Container(width: 3.5, margin: const EdgeInsets.only(right: 2), color: i < p.mag ? kCyan : const Color(0xFF2A4655)),
            ]),
          ),
      ]),
    );
  }

  // ── Overlays ──

  Widget _scrim(Widget child) => Container(
        color: const Color(0xC0000000),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(14),
        child: FittedBox(fit: BoxFit.scaleDown, child: child),
      );

  Widget _window(String title, List<Widget> children, {double width = 520}) => Container(
        width: width,
        padding: const EdgeInsets.all(20),
        decoration: panelDecoration(color: const Color(0xF50C141B)),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: kHeading.copyWith(fontSize: 20)),
          const SizedBox(height: 12),
          ...children,
        ]),
      );

  Widget _briefing() {
    final m = widget.mission;
    return _scrim(_window('${m.codename}  //  ${m.title}', width: 600, [
      Text(m.briefing, style: kBody),
      const SizedBox(height: 10),
      for (final tip in m.tips) Text('▸ $tip', style: kBody.copyWith(color: const Color(0xFF8FDBF5), fontSize: 12)),
      const SizedBox(height: 16),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        TacButton('ABORT', onTap: () => Navigator.of(context).pop()),
        const SizedBox(width: 10),
        TacButton('DEPLOY', filled: true, icon: Icons.play_arrow, onTap: () => _setOverlay(GameOverlay.none)),
      ]),
    ]));
  }

  Widget _inventory() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setOverlay(GameOverlay.none),
      child: _scrim(Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: panelDecoration(),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final w in Weapon.values)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: GestureDetector(
                  key: ValueKey('weapon-${w.name}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    world.selectWeapon(w);
                    _setOverlay(GameOverlay.none);
                  },
                  child: _weaponCard(w, width: 112, height: 80, selected: world.player.weapon == w),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: kPanel,
          child: const Text('TAP A SLOT TO EQUIP  •  TAP OUTSIDE TO CLOSE', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      ])),
    );
  }

  Widget _pause() {
    final save = SaveData.instance;
    return _scrim(_window('SYSTEM', width: 320, [
      TacButton('RESUME', width: 280, filled: true, onTap: () => _setOverlay(GameOverlay.none)),
      const SizedBox(height: 8),
      TacButton('SOUND: ${save.sound ? 'ON' : 'OFF'}', width: 280, onTap: () => setState(() {
            save.sound = !save.sound;
            save.store();
          })),
      const SizedBox(height: 8),
      TacButton('RESTART MISSION', width: 280, onTap: _restart),
      const SizedBox(height: 8),
      TacButton('ABORT TO MENU', width: 280, onTap: () => Navigator.of(context).pop()),
    ]));
  }

  Widget _help() {
    const lines = [
      'LEFT THUMB: drag to move. Gentle push sneaks, full push runs (noisy).',
      'SHOOT fires at the red reticle. You can also tap a guard or camera.',
      'Unaware targets die to one shot. Alerted ones need two or three.',
      'The blue button changes with context: pick lock, C4, takedown, terminal.',
      'Vision cones: blue calm, yellow suspicious, red hostile.',
      'Green cones are cameras. Shoot the camera to destroy it for good.',
      'Mines trigger only on guards. Guards react to bodies they find.',
    ];
    return _scrim(_window('FIELD MANUAL', [
      for (final l in lines) Padding(padding: const EdgeInsets.only(bottom: 5), child: Text('▸ $l', style: kBody.copyWith(fontSize: 12))),
      const SizedBox(height: 10),
      Align(alignment: Alignment.centerRight, child: TacButton('CLOSE', filled: true, onTap: () => _setOverlay(GameOverlay.none))),
    ]));
  }

  Widget _end() {
    final won = world.status == WorldStatus.won;
    final next = widget.mission.id + 1;
    final t = world.time.floor();
    final rating = world.alarms == 0 ? 'GHOST' : world.alarms <= 2 ? 'OPERATIVE' : 'LOUD';
    return _scrim(_window(won ? 'MISSION ACCOMPLISHED' : 'OPERATIVE DOWN', width: 420, [
      Text(
          won
              ? 'Rating: $rating\nTime: ${t ~/ 60}:${(t % 60).toString().padLeft(2, '0')}\nHostiles neutralized: ${world.kills}\nCameras destroyed: ${world.camerasDestroyed}\nAlarms: ${world.alarms}\nCredits earned: $_earned CR'
              : 'The mission failed. Watch the vision cones, sneak past what you can, and shoot cameras before they see you.',
          style: kBody),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (won && next < kMissions.length)
          TacButton('NEXT MISSION', filled: true, onTap: () => Navigator.of(context).pop(next)),
        TacButton(won ? 'REPLAY' : 'RETRY', filled: !won, onTap: _restart),
        TacButton('MENU', onTap: () => Navigator.of(context).pop()),
      ]),
    ]));
  }
}

// ──────────────────────────────── Painters ────────────────────────────────

class _JoystickPainter extends CustomPainter {
  _JoystickPainter(this.joy) : super(repaint: joy);
  final ValueNotifier<(Offset?, Offset)> joy;

  @override
  void paint(Canvas canvas, Size size) {
    final (origin, knob) = joy.value;
    final active = origin != null;
    final base = origin ?? Offset(96, size.height - 86);
    canvas.drawCircle(base, 52, Paint()..color = Color.fromRGBO(16, 24, 32, active ? 0.6 : 0.35));
    canvas.drawCircle(
        base,
        52,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = kCyan.withValues(alpha: active ? 0.8 : 0.35));
    canvas.drawCircle(active ? knob : base, 22, Paint()..color = kCyan.withValues(alpha: active ? 0.85 : 0.35));
  }

  @override
  bool shouldRepaint(_JoystickPainter oldDelegate) => false;
}

class _WeaponIconPainter extends CustomPainter {
  _WeaponIconPainter(this.weapon);
  final Weapon weapon;

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width / 70, size.height / 30);
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(s);
    final fill = Paint()..color = kCyan;
    final line = Paint()
      ..color = kCyan
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4;
    final hole = Paint()..color = const Color(0xFF101820);
    switch (weapon) {
      case Weapon.none:
        break;
      case Weapon.pistol:
        canvas.drawRect(const Rect.fromLTWH(-33, -7, 27, 7), fill);
        canvas.drawRect(const Rect.fromLTWH(-6, -5, 4, 3), fill);
        canvas.drawRect(const Rect.fromLTWH(-2, -9, 28, 9), fill);
        canvas.drawPath(
            Path()..addPolygon(const [Offset(12, -1), Offset(24, -1), Offset(30, 13), Offset(19, 13)], true), fill);
        canvas.drawArc(const Rect.fromLTWH(5, -3, 12, 10), 0, math.pi, false, line);
      case Weapon.c4:
        canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-14, -11, 32, 23), const Radius.circular(3)), fill);
        canvas.drawRect(const Rect.fromLTWH(-7, -6, 18, 13), hole);
        canvas.drawRect(const Rect.fromLTWH(-4, -3, 12, 7), fill);
        canvas.drawLine(const Offset(-14, -2), const Offset(-24, -2), line);
        canvas.drawCircle(const Offset(-25, -2), 2.5, fill);
      case Weapon.mine:
        canvas.drawCircle(Offset.zero, 13, fill);
        canvas.drawCircle(Offset.zero, 8, hole);
        canvas.drawCircle(Offset.zero, 4, fill);
      case Weapon.medkit:
        canvas.drawRect(const Rect.fromLTWH(-8, -14, 16, 6), line);
        canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-19, -9, 38, 22), const Radius.circular(3)), fill);
        canvas.drawRect(const Rect.fromLTWH(-2.5, -5, 5, 14), hole);
        canvas.drawRect(const Rect.fromLTWH(-7, -0.5, 14, 5), hole);
    }
  }

  @override
  bool shouldRepaint(_WeaponIconPainter old) => old.weapon != weapon;
}
