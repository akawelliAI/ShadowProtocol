/// Shadow Protocol engine: simulation, AI, weapons, isometric renderer,
/// radar minimap and the lockpick mini-game.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'iso_missions.dart';

const double kTileW = 64;
const double kTileH = 32;
const double kWallH = 44;
const Color kCyan = Color(0xFF2EC4F1);
const Color kPanel = Color(0xD0101820);

/// Projects a world (tile) coordinate to isometric screen space.
Offset isoProject(double x, double y, [double z = 0]) =>
    Offset((x - y) * kTileW / 2, (x + y) * kTileH / 2 - z);

double _angleDiff(double a, double b) {
  var d = (a - b) % (math.pi * 2);
  if (d > math.pi) d -= math.pi * 2;
  if (d < -math.pi) d += math.pi * 2;
  return d.abs();
}

double _turnTowards(double from, double to, double maxStep) {
  var d = (to - from) % (math.pi * 2);
  if (d > math.pi) d -= math.pi * 2;
  if (d < -math.pi) d += math.pi * 2;
  if (d.abs() <= maxStep) return to;
  return from + maxStep * d.sign;
}

// ─────────────────────────────── Model ───────────────────────────────

enum Weapon { none, pistol, c4, mine, medkit }

enum WorldStatus { playing, won, lost }

enum ContextKind { takedown, pickLock, plantC4, equipC4, terminal }

class ContextAction {
  const ContextAction(this.kind, this.label, {this.guard, this.tile});
  final ContextKind kind;
  final String label;
  final Guard? guard;
  final Tile? tile;
}

/// Player equipment for a mission, derived from armory upgrades.
class Loadout {
  const Loadout({
    this.maxHp = 100,
    this.magSize = 7,
    this.reserve = 28,
    this.c4 = 3,
    this.mines = 3,
    this.medkits = 1,
    this.gunNoise = 2.6,
    this.stepNoise = 2.6,
    this.lockpickPro = false,
  });
  final int maxHp, magSize, reserve, c4, mines, medkits;
  final double gunNoise, stepNoise;
  final bool lockpickPro;
}

class Player {
  double x = 0, y = 0;
  double facing = -math.pi / 2;
  double walkPhase = 0;
  double moving = 0;
  int hp = 100;
  Weapon weapon = Weapon.pistol;
  int mag = 7, reserve = 28, c4 = 3, mines = 3, medkits = 1;
  double reloadT = 0;
  double cooldown = 0;
  double aimT = 0;
  double hurtT = 0;
}

enum GuardState { patrol, suspicious, investigate, alert, dead }

class Guard {
  Guard(this.def)
      : x = def.route.first.x + 0.5,
        y = def.route.first.y + 0.5,
        hp = 100 {
    if (def.route.length > 1) {
      facing = math.atan2((def.route[1].y - def.route[0].y).toDouble(),
          (def.route[1].x - def.route[0].x).toDouble());
    }
  }

  final GuardDef def;
  double x, y;
  int hp;
  double facing = 0;
  double walkPhase = 0;
  double moving = 0;
  GuardState state = GuardState.patrol;
  double detection = 0;
  int routeIndex = 1;
  double waitT = 0;
  double lookBase = 0;
  double lostT = 0;
  double fireT = 0.7;
  double repathT = 0;
  double muzzleT = 0;
  Offset lastSeen = Offset.zero;
  List<Offset> path = [];
  bool bodyFound = false;
  double deadFacing = 0;

  GuardKind get kind => def.kind;
  bool get alive => state != GuardState.dead;
  bool get isGeneral => kind == GuardKind.general;
  double get viewRange => kind == GuardKind.elite ? 6.2 : 5.3;
  double get fov => kind == GuardKind.elite ? 1.45 : 1.25;
}

class SecurityCamera {
  SecurityCamera(this.def, this.x, this.y, this.northWall);
  final CameraDef def;
  final double x, y;
  final bool northWall;
  bool broken = false;
  double detection = 0;
  double angle = 0;
  double sparkT = 0;
}

class Door {
  Door(this.x, this.y, this.security, this.spansX);
  final int x, y;
  final bool security;
  final bool spansX;
  bool open = false;
  double openAnim = 0;
}

class Laser {
  Laser(this.def);
  final LaserDef def;
  double cooldown = 0;
  bool get horizontal => def.y1 == def.y2;
  double get ax => horizontal ? def.x1.toDouble() : def.x1 + 0.5;
  double get ay => horizontal ? def.y1 + 0.5 : def.y1.toDouble();
  double get bx => horizontal ? def.x2 + 1.0 : def.x2 + 0.5;
  double get by => horizontal ? def.y2 + 0.5 : def.y2 + 1.0;
  bool isOn(double t) => (t + def.phase) % def.period < def.onTime;
}

class Pickup {
  Pickup(this.x, this.y, this.type);
  final double x, y;
  final String type;
  bool taken = false;
}

class Mine {
  Mine(this.x, this.y);
  final double x, y;
  double armT = 1.2;
  bool gone = false;
}

class Charge {
  Charge(this.wall, this.x, this.y);
  final Tile wall;
  final double x, y;
  double fuse = 3.5;
  int lastBeep = 99;
  bool gone = false;
}

class Particle {
  Particle(this.x, this.y, this.z, this.vx, this.vy, this.vz, this.life,
      this.color, this.size)
      : maxLife = life;
  double x, y, z, vx, vy, vz, life;
  final double maxLife, size;
  final Color color;
}

class Tracer {
  Tracer(this.from, this.to, this.color);
  final Offset from, to;
  final Color color;
  double life = 0.09;
}

// ─────────────────────────────── World ───────────────────────────────

class World extends ChangeNotifier {
  World(this.mission, this.loadout, {this.onSound, int seed = 7})
      : rng = math.Random(seed) {
    _load();
  }

  final MissionDef mission;
  final Loadout loadout;
  final void Function(String name)? onSound;
  final math.Random rng;

  late final List<List<String>> grid;
  late final int width, height;
  final Player player = Player();
  final List<Guard> guards = [];
  final List<SecurityCamera> cameras = [];
  final Map<int, Door> doors = {};
  final List<Laser> lasers = [];
  final List<Pickup> pickups = [];
  final List<Mine> mines = [];
  final List<Charge> charges = [];
  final List<Particle> particles = [];
  final List<Tracer> tracers = [];
  final List<Offset> scorches = [];
  late Tile exit;

  /// Bumped a few times per second so the HUD can rebuild cheaply.
  final ValueNotifier<int> hudTick = ValueNotifier<int>(0);

  WorldStatus status = WorldStatus.playing;
  double time = 0;
  double alarmT = 0;
  double shake = 0;
  double _hudT = 0;
  double _stepT = 0;
  double messageT = 0;
  String message = '';
  bool lasersDisabled = false;
  bool generalDead = false;
  int kills = 0;
  int alarms = 0;
  int camerasDestroyed = 0;
  Object? autoTarget;
  ContextAction? contextAction;

  /// Set while the lockpick overlay is open.
  Door? lockTarget;

  bool get alarm => alarmT > 0;

  String get objective => generalDead
      ? 'REACH THE EXTRACTION POINT'
      : 'ELIMINATE THE GENERAL';

  // ── Loading ──

  void _load() {
    height = mission.map.length;
    width = mission.map.map((r) => r.length).reduce(math.max);
    grid = List.generate(height, (y) {
      final row = mission.map[y].padRight(width);
      return List.generate(width, (x) => row[x]);
    });
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final c = grid[y][x];
        switch (c) {
          case 'P':
            player.x = x + 0.5;
            player.y = y + 0.5;
            grid[y][x] = '.';
          case 'E':
            exit = Tile(x, y);
            grid[y][x] = '.';
          case '+' || 'a' || '4' || 'm':
            pickups.add(Pickup(x + 0.5, y + 0.5, c));
            grid[y][x] = '.';
          case 'D' || 'H':
            final spansX = charAt(x - 1, y) == '#' && charAt(x + 1, y) == '#';
            doors[y * width + x] = Door(x, y, c == 'H', spansX);
        }
      }
    }
    _hollowSolidBlocks();
    guards.addAll(mission.guards.map(Guard.new));
    guards.add(Guard(mission.general));
    for (final d in mission.cameras) {
      final north = charAt(d.x, d.y - 1) == '#';
      final cam = SecurityCamera(d, north ? d.x + 0.5 : d.x + 0.12,
          north ? d.y + 0.12 : d.y + 0.5, north);
      cam.angle = d.angle;
      cameras.add(cam);
    }
    lasers.addAll(mission.lasers.map(Laser.new));
    player
      ..hp = loadout.maxHp
      ..mag = loadout.magSize
      ..reserve = loadout.reserve
      ..c4 = loadout.c4
      ..mines = loadout.mines
      ..medkits = loadout.medkits;
    say('INFILTRATE THE FACILITY', 3);
  }

  /// Wall tiles that touch no room become void, so solid map blocks render as
  /// thin walls against black instead of large white slabs.
  void _hollowSolidBlocks() {
    bool buried(int x, int y) {
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final c = charAt(x + dx, y + dy);
          if (c != '#' && c != ' ') return false;
        }
      }
      return true;
    }

    final hidden = [
      for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
          if (grid[y][x] == '#' && buried(x, y)) Tile(x, y),
    ];
    for (final t in hidden) {
      grid[t.y][t.x] = ' ';
    }
  }

  // ── Grid queries ──

  String charAt(int x, int y) =>
      (x < 0 || y < 0 || x >= width || y >= height) ? ' ' : grid[y][x];

  Door? doorAt(int x, int y) =>
      (x < 0 || y < 0 || x >= width || y >= height) ? null : doors[y * width + x];

  bool isSolid(int x, int y) {
    final c = charAt(x, y);
    if (c == '.') return false;
    if (c == 'D' || c == 'H') return !(doorAt(x, y)?.open ?? false);
    return true;
  }

  bool blocksSight(int x, int y) {
    switch (charAt(x, y)) {
      case '.' || 'T' || 'b' || 'K':
        return false;
      case 'D' || 'H':
        return !(doorAt(x, y)?.open ?? false);
      default:
        return true;
    }
  }

  /// Distance travelled by a ray before it enters a sight-blocking tile.
  double rayDistance(double x, double y, double angle, double maxDist) {
    final dx = math.cos(angle), dy = math.sin(angle);
    var tx = x.floor(), ty = y.floor();
    final sx = dx > 0 ? 1 : -1, sy = dy > 0 ? 1 : -1;
    final ddx = dx.abs() < 1e-9 ? 1e9 : (1 / dx).abs();
    final ddy = dy.abs() < 1e-9 ? 1e9 : (1 / dy).abs();
    var nextX = (dx > 0 ? tx + 1 - x : x - tx) * ddx;
    var nextY = (dy > 0 ? ty + 1 - y : y - ty) * ddy;
    while (true) {
      double d;
      if (nextX < nextY) {
        d = nextX;
        nextX += ddx;
        tx += sx;
      } else {
        d = nextY;
        nextY += ddy;
        ty += sy;
      }
      if (d >= maxDist) return maxDist;
      if (blocksSight(tx, ty)) return d;
    }
  }

  bool lineOfSight(double ax, double ay, double bx, double by) {
    final d = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
    if (d < 0.01) return true;
    return rayDistance(ax, ay, math.atan2(by - ay, bx - ax), d) >= d - 0.01;
  }

  bool isFree(double x, double y, double r) {
    for (var ty = (y - r).floor(); ty <= (y + r).floor(); ty++) {
      for (var tx = (x - r).floor(); tx <= (x + r).floor(); tx++) {
        if (!isSolid(tx, ty)) continue;
        final cx = x.clamp(tx.toDouble(), tx + 1.0);
        final cy = y.clamp(ty.toDouble(), ty + 1.0);
        if ((x - cx) * (x - cx) + (y - cy) * (y - cy) < r * r - 1e-9) {
          return false;
        }
      }
    }
    return true;
  }

  bool _clearWalk(double ax, double ay, double bx, double by) {
    final d = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
    final steps = (d / 0.15).ceil();
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      if (!isFree(ax + (bx - ax) * t, ay + (by - ay) * t, 0.29)) return false;
    }
    return true;
  }

  /// Breadth-first path between two points over walkable tiles.
  List<Offset> findPath(double sx, double sy, double gx, double gy) {
    final start = sy.floor() * width + sx.floor();
    final goal = gy.floor() * width + gx.floor();
    if (start == goal) return [Offset(gx, gy)];
    final prev = <int, int>{start: start};
    final queue = <int>[start];
    for (var head = 0; head < queue.length; head++) {
      final cur = queue[head];
      if (cur == goal) break;
      final cx = cur % width, cy = cur ~/ width;
      for (final (nx, ny) in [(cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)]) {
        if (isSolid(nx, ny)) continue;
        final n = ny * width + nx;
        if (prev.containsKey(n)) continue;
        prev[n] = cur;
        queue.add(n);
      }
    }
    if (!prev.containsKey(goal)) return [];
    final path = <Offset>[];
    for (var c = goal; c != start; c = prev[c]!) {
      path.add(Offset(c % width + 0.5, c ~/ width + 0.5));
    }
    return path.reversed.toList();
  }

  // ── Events ──

  void sound(String name) => onSound?.call(name);

  void say(String text, [double seconds = 2]) {
    message = text;
    messageT = seconds;
  }

  void _bumpHud() => hudTick.value++;

  /// Unaware guards within [radius] go to check the noise.
  void makeNoise(double x, double y, double radius) {
    for (final g in guards) {
      if (!g.alive || g.state == GuardState.alert) continue;
      final d = math.sqrt((g.x - x) * (g.x - x) + (g.y - y) * (g.y - y));
      // Walls muffle noise.
      final r = lineOfSight(x, y, g.x, g.y) ? radius : radius * 0.6;
      if (d > r) continue;
      if (g.isGeneral) {
        g.facing = math.atan2(y - g.y, x - g.x);
        continue;
      }
      g.state = GuardState.investigate;
      g.lastSeen = Offset(x, y);
      g.path = findPath(g.x, g.y, x, y);
      g.waitT = 3;
      g.detection = math.max(g.detection, 0.3);
    }
  }

  void triggerAlarm(double x, double y) {
    if (status != WorldStatus.playing) return;
    if (!alarm) {
      alarms++;
      say('ALARM TRIGGERED', 2.5);
      sound('alarmStart');
    }
    alarmT = 9;
    for (final g in guards) {
      if (!g.alive) continue;
      final d = math.sqrt((g.x - x) * (g.x - x) + (g.y - y) * (g.y - y));
      if (d > 15) continue;
      _alertGuard(g, Offset(x, y));
    }
  }

  void _alertGuard(Guard g, Offset at) {
    if (g.state != GuardState.alert) {
      g.fireT = 0.65;
      g.repathT = 0;
    }
    g.state = GuardState.alert;
    g.detection = 1;
    g.lastSeen = at;
    g.lostT = 0;
  }

  // ── Player actions ──

  void selectWeapon(Weapon w) {
    player.weapon = w;
    player.reloadT = 0;
    sound('ui');
    _refreshTargets();
    _bumpHud();
  }

  /// The big SHOOT / USE button.
  void primaryAction() {
    if (status != WorldStatus.playing || lockTarget != null) return;
    switch (player.weapon) {
      case Weapon.none:
        say('WEAPON HOLSTERED - OPEN INVENTORY');
      case Weapon.pistol:
        _shoot(autoTarget);
      case Weapon.c4:
        final wall = _nearCrackedWall();
        if (wall != null) {
          _plantC4(wall);
        } else {
          say('C4 ONLY STICKS TO CRACKED WALLS');
        }
      case Weapon.mine:
        _dropMine();
      case Weapon.medkit:
        _useMedkit();
    }
    _bumpHud();
  }

  void reload() {
    final p = player;
    if (p.reloadT > 0 || p.mag >= loadout.magSize || p.reserve <= 0) return;
    p.reloadT = 1.1;
    sound('reload');
    _bumpHud();
  }

  void runContextAction() {
    final a = contextAction;
    if (a == null || status != WorldStatus.playing || lockTarget != null) return;
    switch (a.kind) {
      case ContextKind.takedown:
        final g = a.guard!;
        player.facing = math.atan2(g.y - player.y, g.x - player.x);
        _kill(g);
        sound('takedown');
        say(g.isGeneral ? 'THE GENERAL IS DOWN' : 'SILENT TAKEDOWN');
      case ContextKind.pickLock:
        lockTarget = doorAt(a.tile!.x, a.tile!.y);
        player.moving = 0;
        sound('ui');
      case ContextKind.plantC4:
        _plantC4(a.tile!);
      case ContextKind.equipC4:
        selectWeapon(Weapon.c4);
      case ContextKind.terminal:
        lasersDisabled = true;
        say('LASER GRID OFFLINE', 2.5);
        sound('unlock');
    }
    _refreshTargets();
    _bumpHud();
  }

  void unlockDoor(Door door) {
    door.open = true;
    lockTarget = null;
    sound('unlock');
    say('DOOR UNLOCKED');
    _bumpHud();
  }

  void cancelLockpick() {
    lockTarget = null;
    _bumpHud();
  }

  /// Tap-to-aim: [iso] is a point in isometric space.
  bool tapAt(Offset iso) {
    if (status != WorldStatus.playing || lockTarget != null) return false;
    Object? hit;
    var best = 36.0;
    for (final g in guards) {
      if (!g.alive) continue;
      final d = (isoProject(g.x, g.y, 24) - iso).distance;
      if (d < best) {
        best = d;
        hit = g;
      }
    }
    for (final c in cameras) {
      if (c.broken) continue;
      final d = (isoProject(c.x, c.y, 40) - iso).distance;
      if (d < best) {
        best = d;
        hit = c;
      }
    }
    if (hit == null) return false;
    if (player.weapon != Weapon.pistol) {
      say('EQUIP THE PISTOL TO SHOOT');
      return false;
    }
    final (tx, ty) = _targetPos(hit);
    final dist = math.sqrt(math.pow(tx - player.x, 2) + math.pow(ty - player.y, 2));
    if (dist > 8.5 || !lineOfSight(player.x, player.y, tx, ty)) {
      say('NO CLEAR SHOT');
      return false;
    }
    _shoot(hit);
    _bumpHud();
    return true;
  }

  (double, double) _targetPos(Object t) =>
      t is Guard ? (t.x, t.y) : ((t as SecurityCamera).x, t.y);

  void _shoot(Object? target) {
    final p = player;
    if (p.cooldown > 0 || p.reloadT > 0) return;
    if (p.mag <= 0) {
      sound('empty');
      if (p.reserve > 0) {
        reload();
      } else {
        say('OUT OF AMMO');
      }
      return;
    }
    p.mag--;
    p.cooldown = 0.38;
    p.aimT = 0.7;
    sound('shot');
    Offset end;
    double endZ = 24;
    if (target != null) {
      final (tx, ty) = _targetPos(target);
      p.facing = math.atan2(ty - p.y, tx - p.x);
      end = Offset(tx, ty);
      if (target is SecurityCamera) {
        endZ = 40;
        target.broken = true;
        target.detection = 0;
        target.sparkT = 2.5;
        camerasDestroyed++;
        _burst(tx, ty, 40, 26, const Color(0xFFFFD54F), 2.4);
        sound('spark');
        say('CAMERA DESTROYED');
      } else {
        final g = target as Guard;
        final unaware = g.state == GuardState.patrol ||
            (g.state != GuardState.alert && g.detection < 0.6);
        final dmg = unaware
            ? 100
            : g.kind == GuardKind.elite
                ? 34
                : 50;
        g.hp -= dmg;
        _burst(g.x, g.y, 26, 10, const Color(0xFF9E1B1B), 1.4);
        if (g.hp <= 0) {
          _kill(g);
          sound('kill');
          if (g.isGeneral) say('TARGET ELIMINATED - GET TO EXTRACTION', 3.5);
        } else {
          _alertGuard(g, Offset(p.x, p.y));
        }
      }
    } else {
      final d = rayDistance(p.x, p.y, p.facing, 8);
      end = Offset(p.x + math.cos(p.facing) * d, p.y + math.sin(p.facing) * d);
      _burst(end.dx, end.dy, 22, 6, const Color(0xFFBBBBBB), 1);
    }
    tracers.add(Tracer(
      isoProject(p.x + math.cos(p.facing) * 0.4, p.y + math.sin(p.facing) * 0.4, 28),
      isoProject(end.dx, end.dy, endZ),
      const Color(0xFFFFF1A8),
    ));
    makeNoise(p.x, p.y, loadout.gunNoise);
    _refreshTargets();
  }

  void _kill(Guard g) {
    if (!g.alive) return;
    g.hp = 0;
    g.state = GuardState.dead;
    g.deadFacing = g.facing;
    g.detection = 0;
    g.path = [];
    kills++;
    if (g.isGeneral) {
      generalDead = true;
      say('TARGET ELIMINATED - GET TO EXTRACTION', 3.5);
    }
  }

  Tile? _nearCrackedWall() {
    final px = player.x.floor(), py = player.y.floor();
    for (final (dx, dy) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final x = px + dx, y = py + dy;
      if (charAt(x, y) != 'X') continue;
      final cx = player.x.clamp(x.toDouble(), x + 1.0);
      final cy = player.y.clamp(y.toDouble(), y + 1.0);
      final d = math.sqrt(math.pow(player.x - cx, 2) + math.pow(player.y - cy, 2));
      if (d < 0.75) return Tile(x, y);
    }
    return null;
  }

  void _plantC4(Tile wall) {
    if (player.c4 <= 0) {
      say('NO C4 LEFT');
      return;
    }
    if (charges.isNotEmpty) return;
    player.c4--;
    // Stick the charge on the face of the wall nearest to the player.
    final cx = player.x.clamp(wall.x.toDouble(), wall.x + 1.0);
    final cy = player.y.clamp(wall.y.toDouble(), wall.y + 1.0);
    charges.add(Charge(wall, cx, cy));
    // Back to the sidearm, ready for whoever comes to investigate.
    player.weapon = Weapon.pistol;
    sound('pick');
    say('CHARGE ARMED - GET CLEAR!', 3);
  }

  void _dropMine() {
    if (player.mines <= 0) {
      say('NO MINES LEFT');
      return;
    }
    if (mines.any((m) => (m.x - player.x).abs() < 0.5 && (m.y - player.y).abs() < 0.5)) {
      return;
    }
    player.mines--;
    mines.add(Mine(player.x, player.y));
    sound('pick');
    say('PROXIMITY MINE ARMED');
  }

  void _useMedkit() {
    if (player.medkits <= 0) {
      say('NO MEDKITS LEFT');
    } else if (player.hp >= loadout.maxHp) {
      say('HEALTH ALREADY FULL');
    } else {
      player.medkits--;
      player.hp = math.min(loadout.maxHp, player.hp + 60);
      sound('heal');
      say('HEALTH RESTORED');
    }
  }

  void damagePlayer(int amount) {
    if (status != WorldStatus.playing) return;
    player.hp = math.max(0, player.hp - amount);
    player.hurtT = 0.4;
    shake = math.max(shake, 0.18);
    sound('hurt');
    // Taking a hit interrupts lockpicking.
    lockTarget = null;
    if (player.hp <= 0) {
      status = WorldStatus.lost;
      alarmT = 0;
      sound('alarmStop');
    }
    _bumpHud();
  }

  void _burst(double x, double y, double z, int n, Color color, double speed) {
    for (var i = 0; i < n; i++) {
      final a = rng.nextDouble() * math.pi * 2;
      final s = rng.nextDouble() * speed;
      particles.add(Particle(x, y, z, math.cos(a) * s, math.sin(a) * s,
          rng.nextDouble() * 90, 0.35 + rng.nextDouble() * 0.5, color,
          1.2 + rng.nextDouble() * 2));
    }
  }

  void _explode(double x, double y, {required bool hurtsPlayer}) {
    sound('boom');
    shake = 0.6;
    scorches.add(Offset(x, y));
    _burst(x, y, 16, 40, const Color(0xFFFF8F1F), 4);
    _burst(x, y, 16, 26, const Color(0xFFFFE066), 3);
    _burst(x, y, 10, 30, const Color(0xFF8A8A8A), 3);
    for (final g in guards) {
      if (!g.alive) continue;
      final d = math.sqrt(math.pow(g.x - x, 2) + math.pow(g.y - y, 2));
      if (d < (hurtsPlayer ? 2.4 : 1.6)) _kill(g);
    }
    if (hurtsPlayer) {
      final d = math.sqrt(math.pow(player.x - x, 2) + math.pow(player.y - y, 2));
      if (d < 2.4) damagePlayer((90 * (1 - d / 3)).round());
    }
  }

  void _detonate(Charge c) {
    c.gone = true;
    // Destroy the whole connected section of cracked wall.
    final open = <Tile>[c.wall];
    while (open.isNotEmpty) {
      final t = open.removeLast();
      if (charAt(t.x, t.y) != 'X') continue;
      grid[t.y][t.x] = '.';
      _burst(t.x + 0.5, t.y + 0.5, 30, 24, const Color(0xFFDADAD2), 2.5);
      open.addAll([Tile(t.x + 1, t.y), Tile(t.x - 1, t.y), Tile(t.x, t.y + 1), Tile(t.x, t.y - 1)]);
    }
    _explode(c.x, c.y, hurtsPlayer: true);
    say('WALL BREACHED', 2);
    makeNoise(c.x, c.y, 11);
  }

  // ── Simulation ──

  /// [stick] is the joystick vector in screen space with length 0..1.
  void update(double dt, Offset stick) {
    if (status != WorldStatus.playing) {
      _updateEffects(dt);
      notifyListeners();
      return;
    }
    time += dt;
    _updatePlayer(dt, lockTarget == null ? stick : Offset.zero);
    for (final g in guards) {
      _updateGuard(g, dt);
    }
    _updateCameras(dt);
    _updateHazards(dt);
    _updateEffects(dt);
    for (final d in doors.values) {
      if (d.open && d.openAnim < 1) d.openAnim = math.min(1, d.openAnim + dt * 2.5);
    }
    if (alarmT > 0) {
      alarmT -= dt;
      if (guards.any((g) => g.state == GuardState.alert && g.lostT < 0.1)) {
        alarmT = math.max(alarmT, 3);
      }
      if (alarmT <= 0) {
        alarmT = 0;
        sound('alarmStop');
      }
    }
    _refreshTargets();
    _hudT -= dt;
    if (_hudT <= 0) {
      _hudT = 0.1;
      _bumpHud();
    }
    notifyListeners();
  }

  void _updatePlayer(double dt, Offset stick) {
    final p = player;
    p.cooldown = math.max(0, p.cooldown - dt);
    p.aimT = math.max(0, p.aimT - dt);
    p.hurtT = math.max(0, p.hurtT - dt);
    if (p.reloadT > 0) {
      p.reloadT -= dt;
      if (p.reloadT <= 0) {
        p.reloadT = 0;
        final n = math.min(loadout.magSize - p.mag, p.reserve);
        p.mag += n;
        p.reserve -= n;
        _bumpHud();
      }
    }
    var mag = stick.distance;
    if (mag > 0.12) {
      mag = math.min(1, mag);
      // Invert the isometric projection so the stick matches the screen.
      var wx = stick.dx / (kTileW / 2) + stick.dy / (kTileH / 2);
      var wy = stick.dy / (kTileH / 2) - stick.dx / (kTileW / 2);
      final len = math.sqrt(wx * wx + wy * wy);
      wx /= len;
      wy /= len;
      final running = mag > 0.85;
      final speed = running ? 3.5 : 1.3 + mag * 1.3;
      final step = speed * dt;
      final ox = p.x, oy = p.y;
      if (isFree(p.x + wx * step, p.y, 0.28)) p.x += wx * step;
      if (isFree(p.x, p.y + wy * step, 0.28)) p.y += wy * step;
      p.facing = _turnTowards(p.facing, math.atan2(wy, wx), dt * 14);
      final moved = math.sqrt(math.pow(p.x - ox, 2) + math.pow(p.y - oy, 2));
      p.walkPhase += moved * 5;
      p.moving = moved > 0.001 ? 1 : 0;
      _stepT -= moved;
      if (_stepT <= 0) {
        _stepT = 0.85;
        sound(running ? 'stepRun' : 'step');
        if (running) makeNoise(p.x, p.y, loadout.stepNoise);
      }
    } else {
      p.moving = 0;
    }

    for (final item in pickups) {
      if (item.taken || (item.x - p.x).abs() > 0.55 || (item.y - p.y).abs() > 0.55) {
        continue;
      }
      if (item.type == '+') {
        p.medkits++;
        say('+1 MEDKIT');
      } else if (item.type == 'a') {
        p.reserve += 14;
        say('+14 PISTOL AMMO');
      } else if (item.type == '4') {
        p.c4++;
        say('+1 C4');
      } else {
        p.mines += 2;
        say('+2 MINES');
      }
      item.taken = true;
      sound('pickup');
    }

    if ((p.x - exit.x - 0.5).abs() < 0.6 && (p.y - exit.y - 0.5).abs() < 0.6) {
      if (generalDead) {
        status = WorldStatus.won;
        alarmT = 0;
        sound('alarmStop');
        sound('unlock');
        _bumpHud();
      } else if (messageT <= 0) {
        say('THE GENERAL IS STILL ALIVE');
      }
    }
  }

  /// How strongly [g] currently sees the player: 0 when unseen.
  double _visibility(Guard g) {
    final dx = player.x - g.x, dy = player.y - g.y;
    final d = math.sqrt(dx * dx + dy * dy);
    final range = g.viewRange + (g.state == GuardState.alert ? 2 : 0);
    if (d > range) return 0;
    final diff = _angleDiff(math.atan2(dy, dx), g.facing);
    final inCone = diff < g.fov / 2 + (g.state == GuardState.alert ? 0.6 : 0);
    final veryClose = d < 1.0 && diff < 2.0;
    if (!inCone && !veryClose) return 0;
    if (!lineOfSight(g.x, g.y, player.x, player.y)) return 0;
    return 1 - d / range * 0.7;
  }

  bool _followPath(Guard g, double speed, double dt) {
    if (g.path.isEmpty) return true;
    while (g.path.length > 1 && _clearWalk(g.x, g.y, g.path[1].dx, g.path[1].dy)) {
      g.path.removeAt(0);
    }
    final t = g.path.first;
    final dx = t.dx - g.x, dy = t.dy - g.y;
    final d = math.sqrt(dx * dx + dy * dy);
    final step = speed * dt;
    g.facing = _turnTowards(g.facing, math.atan2(dy, dx), dt * 8);
    if (d <= step) {
      g.x = t.dx;
      g.y = t.dy;
      g.path.removeAt(0);
    } else {
      g.x += dx / d * step;
      g.y += dy / d * step;
    }
    g.walkPhase += step * 5;
    g.moving = 1;
    return g.path.isEmpty;
  }

  void _updateGuard(Guard g, double dt) {
    if (!g.alive) return;
    g.moving = 0;
    g.muzzleT = math.max(0, g.muzzleT - dt);
    final vis = _visibility(g);
    final seen = vis > 0;

    if (g.state != GuardState.alert) {
      if (seen) {
        g.detection += dt * (0.35 + vis * vis * 2.2);
        g.lastSeen = Offset(player.x, player.y);
        if (g.detection >= 1) {
          _alertGuard(g, g.lastSeen);
          say('YOU HAVE BEEN SPOTTED', 1.6);
          sound('alert');
          for (final o in guards) {
            if (o != g && o.alive && (o.x - g.x).abs() + (o.y - g.y).abs() < 7) {
              _alertGuard(o, g.lastSeen);
            }
          }
          return;
        }
        if (g.detection > 0.3 && g.state != GuardState.suspicious) {
          g.state = GuardState.suspicious;
          g.path = [];
        }
      } else {
        g.detection = math.max(0, g.detection - dt * 0.45);
        for (final body in guards) {
          if (body.alive || body.bodyFound) continue;
          final dx = body.x - g.x, dy = body.y - g.y;
          if (dx * dx + dy * dy > g.viewRange * g.viewRange) continue;
          if (_angleDiff(math.atan2(dy, dx), g.facing) > g.fov / 2) continue;
          if (!lineOfSight(g.x, g.y, body.x, body.y)) continue;
          body.bodyFound = true;
          say('A BODY WAS DISCOVERED', 2);
          sound('alert');
          g.state = GuardState.investigate;
          g.detection = 0.5;
          g.lastSeen = Offset(body.x, body.y);
          g.path = g.isGeneral ? [] : findPath(g.x, g.y, body.x, body.y);
          g.waitT = 4;
        }
      }
    }

    switch (g.state) {
      case GuardState.patrol:
        if (g.def.route.length < 2) break;
        if (g.waitT > 0) {
          g.waitT -= dt;
          g.facing = g.lookBase + math.sin(g.waitT * 3) * 0.6;
          break;
        }
        if (g.path.isEmpty) {
          final wp = g.def.route[g.routeIndex % g.def.route.length];
          g.path = findPath(g.x, g.y, wp.x + 0.5, wp.y + 0.5);
          if (g.path.isEmpty) g.routeIndex++;
        }
        if (g.path.isNotEmpty && _followPath(g, g.isGeneral ? 0.9 : 1.25, dt)) {
          g.routeIndex++;
          g.waitT = g.isGeneral ? 2.4 : 1.4;
          g.lookBase = g.facing;
        }
      case GuardState.suspicious:
        g.facing = _turnTowards(
            g.facing, math.atan2(g.lastSeen.dy - g.y, g.lastSeen.dx - g.x), dt * 3);
        if (!seen && g.detection < 0.2) {
          g.state = GuardState.investigate;
          g.path = g.isGeneral ? [] : findPath(g.x, g.y, g.lastSeen.dx, g.lastSeen.dy);
          g.waitT = 3;
        }
      case GuardState.investigate:
        if (g.path.isNotEmpty) {
          _followPath(g, 1.7, dt);
          g.lookBase = g.facing;
        } else {
          g.waitT -= dt;
          g.facing = g.lookBase + math.sin(g.waitT * 2.4) * 1.4;
          if (g.waitT <= 0) {
            g.state = GuardState.patrol;
            g.waitT = 0;
          }
        }
      case GuardState.alert:
        _updateCombat(g, seen, dt);
      case GuardState.dead:
        break;
    }
  }

  void _updateCombat(Guard g, bool seen, double dt) {
    final dist = math.sqrt(math.pow(player.x - g.x, 2) + math.pow(player.y - g.y, 2));
    g.repathT -= dt;
    if (seen) {
      g.lostT = 0;
      g.lastSeen = Offset(player.x, player.y);
      g.facing = _turnTowards(g.facing, math.atan2(player.y - g.y, player.x - g.x), dt * 7);
    } else {
      g.lostT += dt;
    }
    if (seen && dist < 4.5) {
      g.path = [];
    } else if (!g.isGeneral) {
      if (g.repathT <= 0) {
        g.repathT = 0.4;
        g.path = findPath(g.x, g.y, g.lastSeen.dx, g.lastSeen.dy);
      }
      _followPath(g, g.kind == GuardKind.elite ? 2.5 : 2.2, dt);
    } else if (g.lostT > 0) {
      g.facing = _turnTowards(
          g.facing, math.atan2(g.lastSeen.dy - g.y, g.lastSeen.dx - g.x), dt * 4);
    }
    if (seen) {
      g.fireT -= dt;
      if (g.fireT <= 0 && dist < 7) {
        g.fireT = g.kind == GuardKind.elite ? 0.85 : 1.15;
        g.muzzleT = 0.1;
        sound('enemyShot');
        final chance = (0.92 - dist * 0.08 - (player.moving > 0 ? 0.15 : 0)).clamp(0.2, 0.9);
        final hit = rng.nextDouble() < chance;
        final miss = hit ? 0.0 : 0.6;
        tracers.add(Tracer(
          isoProject(g.x, g.y, 28),
          isoProject(player.x + miss, player.y - miss, 24),
          const Color(0xFFFF6E5A),
        ));
        if (hit) damagePlayer(g.kind == GuardKind.elite ? 14 : 10);
      }
    } else {
      g.fireT = math.max(g.fireT, 0.45);
    }
    if (g.lostT > 6) {
      g.state = GuardState.investigate;
      g.detection = 0.4;
      g.path = [];
      g.waitT = 3;
      g.lookBase = g.facing;
    }
  }

  bool cameraSees(SecurityCamera c, double x, double y) {
    final dx = x - c.x, dy = y - c.y;
    final d = math.sqrt(dx * dx + dy * dy);
    if (d > c.def.range) return false;
    if (_angleDiff(math.atan2(dy, dx), c.angle) > 0.42) return false;
    return lineOfSight(c.x, c.y, x, y);
  }

  void _updateCameras(double dt) {
    for (final c in cameras) {
      if (c.broken) {
        c.sparkT -= dt;
        if (c.sparkT > 0 && rng.nextDouble() < dt * 8) {
          _burst(c.x, c.y, 40, 4, const Color(0xFF8FE3FF), 1.2);
        }
        continue;
      }
      final sees = cameraSees(c, player.x, player.y);
      if (sees) {
        c.detection += dt * 0.9;
        if (c.detection >= 1) {
          c.detection = 1;
          triggerAlarm(player.x, player.y);
        }
      } else {
        c.detection = math.max(0, c.detection - dt * 0.6);
        c.angle = c.def.angle + math.sin(time * 0.7 + c.def.x) * c.def.sweep;
      }
    }
  }

  void _updateHazards(double dt) {
    for (final l in lasers) {
      l.cooldown = math.max(0, l.cooldown - dt);
      if (lasersDisabled || !l.isOn(time) || l.cooldown > 0) continue;
      final vx = l.bx - l.ax, vy = l.by - l.ay;
      final t = (((player.x - l.ax) * vx + (player.y - l.ay) * vy) / (vx * vx + vy * vy))
          .clamp(0.0, 1.0);
      final dx = player.x - (l.ax + vx * t), dy = player.y - (l.ay + vy * t);
      if (dx * dx + dy * dy < 0.22 * 0.22) {
        l.cooldown = 1.2;
        damagePlayer(12);
        triggerAlarm(player.x, player.y);
      }
    }
    for (final m in mines) {
      if (m.armT > 0) {
        m.armT -= dt;
        continue;
      }
      if (guards.any((g) => g.alive && (g.x - m.x) * (g.x - m.x) + (g.y - m.y) * (g.y - m.y) < 0.8 * 0.8)) {
        m.gone = true;
        _explode(m.x, m.y, hurtsPlayer: false);
        makeNoise(m.x, m.y, 7);
      }
    }
    mines.removeWhere((m) => m.gone);
    for (final c in charges) {
      c.fuse -= dt;
      final sec = (c.fuse * 2).ceil();
      if (sec != c.lastBeep && c.fuse > 0) {
        c.lastBeep = sec;
        sound('beep');
      }
      if (c.fuse <= 0) _detonate(c);
    }
    charges.removeWhere((c) => c.gone);
  }

  void _updateEffects(double dt) {
    shake = math.max(0, shake - dt);
    messageT = math.max(0, messageT - dt);
    for (final p in particles) {
      p.life -= dt;
      p.x += p.vx * dt;
      p.y += p.vy * dt;
      p.z += p.vz * dt;
      p.vz -= 180 * dt;
      if (p.z < 0) {
        p.z = 0;
        p.vz = 0;
        p.vx *= 0.8;
        p.vy *= 0.8;
      }
    }
    particles.removeWhere((p) => p.life <= 0);
    for (final t in tracers) {
      t.life -= dt;
    }
    tracers.removeWhere((t) => t.life <= 0);
  }

  void _refreshTargets() {
    final p = player;
    autoTarget = null;
    if (p.weapon == Weapon.pistol) {
      var best = double.infinity;
      void consider(Object o, double x, double y) {
        final dx = x - p.x, dy = y - p.y;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d > 8) return;
        final diff = _angleDiff(math.atan2(dy, dx), p.facing);
        if (diff > 1.25 && d > 4.5) return;
        final score = d * 0.35 + diff;
        if (score < best && lineOfSight(p.x, p.y, x, y)) {
          best = score;
          autoTarget = o;
        }
      }

      for (final g in guards) {
        if (g.alive) consider(g, g.x, g.y);
      }
      for (final c in cameras) {
        if (!c.broken) consider(c, c.x, c.y);
      }
    }
    contextAction = _findContext();
  }

  ContextAction? _findContext() {
    final p = player;
    for (final g in guards) {
      if (!g.alive || g.state == GuardState.alert) continue;
      final dx = p.x - g.x, dy = p.y - g.y;
      if (dx * dx + dy * dy > 1.25 * 1.25) continue;
      if (_angleDiff(math.atan2(dy, dx), g.facing) < 1.6) continue;
      if (!lineOfSight(p.x, p.y, g.x, g.y)) continue;
      return ContextAction(ContextKind.takedown, 'TAKEDOWN', guard: g);
    }
    for (final d in doors.values) {
      if (d.open) continue;
      final dx = p.x - d.x - 0.5, dy = p.y - d.y - 0.5;
      if (dx * dx + dy * dy < 1.15 * 1.15) {
        return ContextAction(ContextKind.pickLock, 'PICK LOCK', tile: Tile(d.x, d.y));
      }
    }
    final wall = _nearCrackedWall();
    if (wall != null && charges.isEmpty) {
      return p.weapon == Weapon.c4
          ? ContextAction(ContextKind.plantC4, 'PLANT C4', tile: wall)
          : const ContextAction(ContextKind.equipC4, 'EQUIP C4');
    }
    if (!lasersDisabled) {
      for (var y = p.y.floor() - 1; y <= p.y.floor() + 1; y++) {
        for (var x = p.x.floor() - 1; x <= p.x.floor() + 1; x++) {
          if (charAt(x, y) == 'K') {
            return const ContextAction(ContextKind.terminal, 'DISABLE LASERS');
          }
        }
      }
    }
    return null;
  }

  @override
  void dispose() {
    hudTick.dispose();
    super.dispose();
  }
}

// ─────────────────────────────── Renderer ───────────────────────────────

/// Camera transform shared by the painter and tap-to-aim.
class ViewTransform {
  ViewTransform(World w, Size size)
      : zoom = (size.height / 380).clamp(0.8, 2.6).toDouble(),
        center = Offset(size.width / 2, size.height / 2),
        focus = isoProject(w.player.x, w.player.y, 16);
  final double zoom;
  final Offset center, focus;
  Offset toIso(Offset screen) => (screen - center) / zoom + focus;
  Offset toScreen(Offset iso) => (iso - focus) * zoom + center;
}

class _Item {
  _Item(this.depth, this.draw);
  final double depth;
  final void Function() draw;
}

class IsoPainter extends CustomPainter {
  IsoPainter(this.world) : super(repaint: world);

  final World world;
  late Canvas _c;
  final Paint _p = Paint();

  Paint _fill(Color color) => _p
    ..shader = null
    ..style = PaintingStyle.fill
    ..color = color;

  Paint _stroke(Color color, [double width = 1]) => _p
    ..shader = null
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = width
    ..color = color;

  void _poly(List<Offset> pts, Color color) {
    _c.drawPath(Path()..addPolygon(pts, true), _fill(color));
  }

  void _line(Offset a, Offset b, Color color, [double width = 1]) {
    _c.drawLine(a, b, _stroke(color, width));
  }

  /// Extruded box in world space with three visible faces.
  void _box(double x0, double y0, double x1, double y1, double z0, double z1,
      Color top, Color left, Color right) {
    _poly([isoProject(x0, y1, z0), isoProject(x1, y1, z0), isoProject(x1, y1, z1), isoProject(x0, y1, z1)], left);
    _poly([isoProject(x1, y0, z0), isoProject(x1, y1, z0), isoProject(x1, y1, z1), isoProject(x1, y0, z1)], right);
    _poly([isoProject(x0, y0, z1), isoProject(x1, y0, z1), isoProject(x1, y1, z1), isoProject(x0, y1, z1)], top);
  }

  @override
  void paint(Canvas canvas, Size size) {
    _c = canvas;
    final w = world;
    canvas.drawRect(Offset.zero & size, _fill(const Color(0xFF020304)));
    final view = ViewTransform(w, size);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    var shakeOff = Offset.zero;
    if (w.shake > 0) {
      shakeOff = Offset(math.sin(w.time * 93), math.cos(w.time * 71)) * w.shake * 14;
    }
    canvas.translate(view.center.dx + shakeOff.dx, view.center.dy + shakeOff.dy);
    canvas.scale(view.zoom);
    canvas.translate(-view.focus.dx, -view.focus.dy);

    final visible = Rect.fromCenter(
            center: view.focus,
            width: size.width / view.zoom,
            height: size.height / view.zoom)
        .inflate(kTileW + kWallH);

    _paintFloor(visible);
    _paintDecals();
    _paintVision(visible);

    final items = <_Item>[];
    _collectTiles(items, visible);
    _collectEntities(items, visible);
    items.sort((a, b) => a.depth.compareTo(b.depth));
    for (final it in items) {
      it.draw();
    }

    _paintOverlays();
    canvas.restore();
    _paintObjectiveArrow(size, view);

    if (w.alarm) {
      final a = (math.sin(w.time * 9) * 0.5 + 0.5) * 0.22;
      canvas.drawRect(
          Offset.zero & size,
          _stroke(Color.fromRGBO(255, 30, 30, a + 0.12), 26));
    }
    if (w.player.hurtT > 0) {
      canvas.drawRect(Offset.zero & size,
          _fill(Color.fromRGBO(180, 0, 0, w.player.hurtT * 0.6)));
    }
  }

  void _paintFloor(Rect visible) {
    final w = world;
    final dark = w.mission.darkFloor;
    for (var y = 0; y < w.height; y++) {
      for (var x = 0; x < w.width; x++) {
        final ch = w.grid[y][x];
        if (ch == ' ' || ch == '#') continue;
        if (!visible.contains(isoProject(x + 0.5, y + 0.5))) continue;
        final h = (x * 73 + y * 37) % 5;
        final base = dark
            ? Color.fromARGB(255, 42 + h * 2, 44 + h * 2, 55 + h * 2)
            : Color.fromARGB(255, 150 + h * 2, 154 + h * 2, 156 + h * 2);
        final quad = [
          isoProject(x.toDouble(), y.toDouble()),
          isoProject(x + 1.0, y.toDouble()),
          isoProject(x + 1.0, y + 1.0),
          isoProject(x.toDouble(), y + 1.0),
        ];
        _poly(quad, base);
        final grout = dark ? const Color(0x30000000) : const Color(0x55545A60);
        _line(quad[0], quad[1], grout, 0.8);
        _line(quad[0], quad[3], grout, 0.8);
        if (dark) {
          // Speckled carpet.
          for (var i = 0; i < 5; i++) {
            final fx = ((x * 31 + y * 17 + i * 29) % 97) / 97;
            final fy = ((x * 13 + y * 41 + i * 53) % 89) / 89;
            _c.drawCircle(isoProject(x + fx, y + fy), 1.1, _fill(const Color(0x22A8B0D0)));
          }
        }
      }
    }
  }

  void _paintDecals() {
    final w = world;
    for (final s in w.scorches) {
      final c = isoProject(s.dx, s.dy);
      _c.drawOval(Rect.fromCenter(center: c, width: 60, height: 30), _fill(const Color(0x66000000)));
      _c.drawOval(Rect.fromCenter(center: c, width: 30, height: 15), _fill(const Color(0x88000000)));
    }
    // Extraction pad.
    final ex = w.exit.x.toDouble(), ey = w.exit.y.toDouble();
    final pulse = math.sin(w.time * 4) * 0.5 + 0.5;
    final col = w.generalDead ? const Color(0xFF35E08A) : kCyan;
    for (var i = 0; i < 2; i++) {
      final m = 0.05 + i * 0.2;
      final quad = [
        isoProject(ex + m, ey + m),
        isoProject(ex + 1 - m, ey + m),
        isoProject(ex + 1 - m, ey + 1 - m),
        isoProject(ex + m, ey + 1 - m),
      ];
      _poly(quad, col.withValues(alpha: 0.18 + pulse * 0.15));
      _c.drawPath(Path()..addPolygon(quad, true), _stroke(col, 1.5));
    }
    for (final m in w.mines) {
      final c = isoProject(m.x, m.y);
      _c.drawOval(Rect.fromCenter(center: c, width: 20, height: 10), _fill(const Color(0xFF20262B)));
      _c.drawOval(Rect.fromCenter(center: c - const Offset(0, 2), width: 14, height: 7), _fill(const Color(0xFF4B555E)));
      final on = m.armT <= 0 && (w.time * 3).floor().isEven;
      _c.drawCircle(c - const Offset(0, 3), 2, _fill(on ? const Color(0xFFFF4040) : kCyan));
    }
  }

  void _cone(double x, double y, double facing, double fov, double range, Color color) {
    final pts = <Offset>[isoProject(x, y)];
    const rays = 22;
    for (var i = 0; i <= rays; i++) {
      final a = facing - fov / 2 + fov * i / rays;
      final d = world.rayDistance(x, y, a, range);
      pts.add(isoProject(x + math.cos(a) * d, y + math.sin(a) * d));
    }
    final path = Path()..addPolygon(pts, true);
    _c.drawPath(
        path,
        _fill(color)
          ..shader = ui.Gradient.radial(pts.first, range * kTileW * 0.55,
              [color, color.withValues(alpha: color.a * 0.25)]));
    _c.drawPath(path, _stroke(color.withValues(alpha: 0.45), 0.8));
  }

  void _paintVision(Rect visible) {
    final area = visible.inflate(220);
    for (final g in world.guards) {
      if (!g.alive || !area.contains(isoProject(g.x, g.y))) continue;
      final color = g.state == GuardState.alert
          ? const Color(0x66FF3B30)
          : (g.state == GuardState.patrol && g.detection < 0.05)
              ? const Color(0x3834B8FF)
              : const Color(0x55FFC400);
      _cone(g.x, g.y, g.facing, g.fov, g.viewRange, color);
    }
    for (final cam in world.cameras) {
      if (cam.broken || !area.contains(isoProject(cam.x, cam.y))) continue;
      _cone(cam.x, cam.y, cam.angle, 0.84, cam.def.range,
          cam.detection > 0.05 ? const Color(0x66FF3B30) : const Color(0x3840FF90));
    }
  }

  void _collectTiles(List<_Item> items, Rect visible) {
    final w = world;
    final p = w.player;
    // Cutaway window around the operative, wide enough to show the corridor.
    final playerRect = Rect.fromCenter(center: isoProject(p.x, p.y, 14), width: 120, height: 66);
    final playerDepth = p.x + p.y;
    for (var y = 0; y < w.height; y++) {
      for (var x = 0; x < w.width; x++) {
        final ch = w.grid[y][x];
        if (ch == '.' || ch == ' ') continue;
        final base = isoProject(x + 0.5, y + 0.5);
        if (!visible.contains(base)) continue;
        final depth = x + y + 1.0;
        // Cut away tall things that would hide the player.
        final bounds = Rect.fromLTRB(base.dx - 30, base.dy - 16 - kWallH, base.dx + 30, base.dy + 14);
        final alpha = (depth > playerDepth && bounds.overlaps(playerRect)) ? 0.34 : 1.0;
        final X = x.toDouble(), Y = y.toDouble();
        switch (ch) {
          case '#':
            items.add(_Item(depth, () => _wall(x, y, alpha, false)));
          case 'X':
            items.add(_Item(depth, () => _wall(x, y, alpha, true)));
          case 'L':
            items.add(_Item(depth, () => _locker(X, Y, alpha)));
          case 'C':
            items.add(_Item(depth, () => _crate(X, Y, alpha)));
          case 'b':
            items.add(_Item(depth, () => _cardboard(X, Y)));
          case 'T':
            items.add(_Item(depth, () => _tube(X, Y, alpha)));
          case 'R':
            items.add(_Item(depth, () => _reactor(X, Y, alpha)));
          case 'K':
            items.add(_Item(depth, () => _terminal(X, Y)));
          case 'D' || 'H':
            _collectDoor(items, w.doorAt(x, y)!, alpha);
        }
      }
    }
  }

  void _wall(int x, int y, double alpha, bool cracked) {
    final w = world;
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    final X = x.toDouble(), Y = y.toDouble();
    final southOpen = w.charAt(x, y + 1) != '#';
    final eastOpen = w.charAt(x + 1, y) != '#';
    final left = a(cracked ? const Color(0xFFC9C6BB) : const Color(0xFFD9DBD2));
    final right = a(cracked ? const Color(0xFFDEDCD2) : const Color(0xFFF4F5F0));
    if (southOpen) {
      _poly([isoProject(X, Y + 1), isoProject(X + 1, Y + 1), isoProject(X + 1, Y + 1, kWallH), isoProject(X, Y + 1, kWallH)], left);
      _line(isoProject(X, Y + 1, 5), isoProject(X + 1, Y + 1, 5), a(const Color(0xFF9DA19C)), 1.2);
    }
    if (eastOpen) {
      _poly([isoProject(X + 1, Y), isoProject(X + 1, Y + 1), isoProject(X + 1, Y + 1, kWallH), isoProject(X + 1, Y, kWallH)], right);
      _line(isoProject(X + 1, Y, 5), isoProject(X + 1, Y + 1, 5), a(const Color(0xFFAEB2AC)), 1.2);
    }
    final top = [isoProject(X, Y, kWallH), isoProject(X + 1, Y, kWallH), isoProject(X + 1, Y + 1, kWallH), isoProject(X, Y + 1, kWallH)];
    _poly(top, a(const Color(0xFFE9EAE4)));
    final edge = a(const Color(0xFF8E928E));
    if (w.charAt(x, y - 1) != '#') _line(top[0], top[1], edge);
    if (eastOpen) _line(top[1], top[2], edge);
    if (southOpen) _line(top[2], top[3], edge);
    if (w.charAt(x - 1, y) != '#') _line(top[3], top[0], edge);
    if (southOpen && eastOpen) _line(isoProject(X + 1, Y + 1), isoProject(X + 1, Y + 1, kWallH), edge);

    if (cracked) {
      final ink = a(const Color(0xFF1C1A18));
      const cracks = [
        [Offset(0.45, 1.0), Offset(0.55, 0.78), Offset(0.38, 0.6), Offset(0.6, 0.42), Offset(0.5, 0.2), Offset(0.62, 0.0)],
        [Offset(0.38, 0.6), Offset(0.14, 0.52), Offset(0.08, 0.32)],
        [Offset(0.6, 0.42), Offset(0.84, 0.5), Offset(0.95, 0.34)],
        [Offset(0.55, 0.78), Offset(0.8, 0.86)],
      ];
      for (final crack in cracks) {
        for (var i = 0; i + 1 < crack.length; i++) {
          final p = crack[i], q = crack[i + 1];
          if (eastOpen) _line(isoProject(X + 1, Y + p.dx, p.dy * kWallH), isoProject(X + 1, Y + q.dx, q.dy * kWallH), ink, 1.6);
          if (southOpen) _line(isoProject(X + p.dx, Y + 1, p.dy * kWallH), isoProject(X + q.dx, Y + 1, q.dy * kWallH), ink, 1.6);
          _line(isoProject(X + p.dy, Y + p.dx, kWallH), isoProject(X + q.dy, Y + q.dx, kWallH), ink, 1.2);
        }
      }
    }
  }

  void _locker(double x, double y, double alpha) {
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    const h = 56.0;
    _box(x + 0.08, y + 0.08, x + 0.92, y + 0.92, 0, h, a(const Color(0xFF50565C)), a(const Color(0xFF2B2F34)), a(const Color(0xFF393E44)));
    // Two doors with vents and handles on each visible face.
    for (var i = 0; i < 2; i++) {
      final u0 = 0.14 + i * 0.4, u1 = u0 + 0.34;
      Offset south(double u, double z) => isoProject(x + u, y + 0.92, z);
      Offset east(double u, double z) => isoProject(x + 0.92, y + u, z);
      for (final (face, shade) in [(south, const Color(0xFF555B62)), (east, const Color(0xFF6A7078))]) {
        _poly([face(u0, 4), face(u1, 4), face(u1, h - 4), face(u0, h - 4)], a(shade));
        for (var v = 0; v < 3; v++) {
          _line(face(u0 + 0.07, h - 10 - v * 4), face(u1 - 0.07, h - 10 - v * 4), a(const Color(0xFF1E2125)));
          _line(face(u0 + 0.07, 8 + v * 4), face(u1 - 0.07, 8 + v * 4), a(const Color(0xFF1E2125)));
        }
        _line(face(u1 - 0.07, 26), face(u1 - 0.07, 33), a(const Color(0xFFC9D0D6)), 1.6);
      }
    }
  }

  void _woodBox(double x0, double y0, double x1, double y1, double z0, double z1, double alpha) {
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    _box(x0, y0, x1, y1, z0, z1, a(const Color(0xFF9C7648)), a(const Color(0xFF6B4D2C)), a(const Color(0xFF835F38)));
    final ink = a(const Color(0xFF3F2C17));
    final s = [isoProject(x0, y1, z0), isoProject(x1, y1, z0), isoProject(x1, y1, z1), isoProject(x0, y1, z1)];
    final e = [isoProject(x1, y1, z0), isoProject(x1, y0, z0), isoProject(x1, y0, z1), isoProject(x1, y1, z1)];
    for (final f in [s, e]) {
      for (var i = 0; i < 4; i++) {
        _line(f[i], f[(i + 1) % 4], ink, 2);
      }
      _line(f[0], f[2], ink, 1.6);
    }
    _line(isoProject(x0, y0, z1), isoProject(x1, y1, z1), ink);
  }

  void _crate(double x, double y, double alpha) {
    _woodBox(x + 0.06, y + 0.06, x + 0.94, y + 0.94, 0, 28, alpha);
    if ((x.toInt() + y.toInt()).isEven) {
      _woodBox(x + 0.16, y + 0.16, x + 0.84, y + 0.84, 28, 49, alpha);
    }
  }

  void _cardboard(double x, double y) {
    _box(x + 0.16, y + 0.16, x + 0.84, y + 0.84, 0, 20, const Color(0xFFB58A5A), const Color(0xFF80603D), const Color(0xFF9A754C));
    _line(isoProject(x + 0.5, y + 0.16, 20), isoProject(x + 0.5, y + 0.84, 20), const Color(0xFFD9BC8C), 3);
    _poly([isoProject(x + 0.84, y + 0.3, 6), isoProject(x + 0.84, y + 0.6, 6), isoProject(x + 0.84, y + 0.6, 14), isoProject(x + 0.84, y + 0.3, 14)], const Color(0xFFEDE6DA));
    _poly([isoProject(x + 0.3, y + 0.84, 7), isoProject(x + 0.5, y + 0.84, 7), isoProject(x + 0.5, y + 0.84, 13), isoProject(x + 0.3, y + 0.84, 13)], const Color(0xFFB03A2E));
  }

  void _tube(double x, double y, double alpha) {
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    final base = isoProject(x + 0.5, y + 0.5);
    _box(x + 0.08, y + 0.08, x + 0.92, y + 0.92, 0, 5, a(const Color(0xFFDCDFE0)), a(const Color(0xFFA7ADB0)), a(const Color(0xFFC2C7CA)));
    Rect ell(double z) => Rect.fromCenter(center: base - Offset(0, z), width: 32, height: 16);
    _c.drawOval(ell(10), _fill(a(const Color(0xFF8D969C))));
    final glass = Rect.fromLTRB(base.dx - 15, base.dy - 56, base.dx + 15, base.dy - 10);
    _c.drawRect(glass, _fill(a(const Color(0x884A6F80))));
    final bob = math.sin(world.time * 1.6 + x + y * 2) * 1.6;
    final body = a(const Color(0xDDD9CDB4));
    final o = base + Offset(0, bob);
    _c.drawCircle(o - const Offset(0, 45), 4.5, _fill(body));
    _c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(o.dx - 5, o.dy - 40, o.dx + 5, o.dy - 26), const Radius.circular(3)), _fill(body));
    _line(o - const Offset(6, 38), o - const Offset(8, 26), body, 3);
    _line(o + const Offset(6, -38), o + const Offset(8, -26), body, 3);
    _line(o - const Offset(3, 27), o - const Offset(3.5, 15), body, 3.6);
    _line(o + const Offset(3, -27), o + const Offset(3.5, -15), body, 3.6);
    _c.drawRect(glass, _fill(a(const Color(0x2A8FE3FF))));
    _line(Offset(base.dx - 10, base.dy - 52), Offset(base.dx - 10, base.dy - 14), a(const Color(0x77FFFFFF)), 2.5);
    _line(glass.topLeft, glass.bottomLeft, a(const Color(0xAA2C444F)));
    _line(glass.topRight, glass.bottomRight, a(const Color(0xAA2C444F)));
    _c.drawOval(ell(56), _fill(a(const Color(0xFF9AA3A9))));
    _c.drawOval(ell(61), _fill(a(const Color(0xFFD5DADD))));
    _c.drawOval(Rect.fromCenter(center: base - const Offset(0, 61), width: 14, height: 7), _fill(a(const Color(0xFF6E7A82))));
  }

  void _reactor(double x, double y, double alpha) {
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    _box(x, y, x + 1, y + 1, 0, 14, a(const Color(0xFF565E66)), a(const Color(0xFF2C3238)), a(const Color(0xFF3D444B)));
    final glow = math.sin(world.time * 3 + x + y) * 0.5 + 0.5;
    _box(x + 0.2, y + 0.2, x + 0.8, y + 0.8, 14, 52,
        a(const Color(0xFF9CF6FF)),
        a(Color.lerp(const Color(0xFF1479A8), const Color(0xFF2EC4F1), glow)!),
        a(Color.lerp(const Color(0xFF2395C4), const Color(0xFF7BE6FF), glow)!));
    for (final z in [24.0, 38.0]) {
      _line(isoProject(x + 0.2, y + 0.8, z), isoProject(x + 0.8, y + 0.8, z), a(const Color(0xFF20262B)), 3);
      _line(isoProject(x + 0.8, y + 0.2, z), isoProject(x + 0.8, y + 0.8, z), a(const Color(0xFF2B3238)), 3);
    }
  }

  void _terminal(double x, double y) {
    _box(x + 0.15, y + 0.15, x + 0.85, y + 0.85, 0, 18, const Color(0xFF7D858C), const Color(0xFF454C52), const Color(0xFF5C646B));
    _box(x + 0.2, y + 0.2, x + 0.35, y + 0.8, 18, 36, const Color(0xFF2B3238), const Color(0xFF1A1F23), const Color(0xFF12171A));
    final col = world.lasersDisabled ? const Color(0xFF35E08A) : const Color(0xFFFF5A4A);
    _poly([isoProject(x + 0.35, y + 0.27, 22), isoProject(x + 0.35, y + 0.73, 22), isoProject(x + 0.35, y + 0.73, 33), isoProject(x + 0.35, y + 0.27, 33)], col.withValues(alpha: 0.55));
    for (var i = 0; i < 3; i++) {
      _line(isoProject(x + 0.36, y + 0.32, 25.0 + i * 3), isoProject(x + 0.36, y + 0.55 + i * 0.05, 25.0 + i * 3), col);
    }
  }

  void _collectDoor(List<_Item> items, Door d, double alpha) {
    Color a(Color c) => c.withValues(alpha: c.a * alpha);
    final x = d.x.toDouble(), y = d.y.toDouble();
    final sx = d.spansX;
    // u runs along the doorway, v across its thickness.
    Offset pt(double u, double v, double z) =>
        sx ? isoProject(x + u, y + v, z) : isoProject(x + v, y + u, z);
    void slab(double u0, double u1, double v0, double v1, double z0, double z1,
        Color top, Color face, Color side) {
      if (sx) {
        _box(x + u0, y + v0, x + u1, y + v1, z0, z1, top, face, side);
      } else {
        _box(x + v0, y + u0, x + v1, y + u1, z0, z1, top, side, face);
      }
    }

    final frameTop = a(const Color(0xFF9AA1A6));
    final frameFace = a(const Color(0xFF5E656B));
    final frameSide = a(const Color(0xFF727A80));
    items.add(_Item(x + y + 0.55, () {
      slab(0, 0.08, 0.34, 0.66, 0, 56, frameTop, frameFace, frameSide);
    }));
    items.add(_Item(x + y + 1.05, () {
      final slide = d.openAnim * 0.8;
      if (slide < 0.79) {
        final face = a(d.security ? const Color(0xFF2A2E33) : const Color(0xFF7C8B96));
        final side = a(d.security ? const Color(0xFF3A3F45) : const Color(0xFF93A2AD));
        slab(0.08, 0.92 - slide, 0.42, 0.58, 0, 52, frameTop, face, side);
        final len = 0.84 - slide;
        double u(double f) => 0.08 + len * f;
        // Window, vent and handle on the visible face.
        if (!d.security) {
          _poly([pt(u(0.2), 0.58, 30), pt(u(0.8), 0.58, 30), pt(u(0.8), 0.58, 45), pt(u(0.2), 0.58, 45)], a(const Color(0xFF34505E)));
        } else {
          _line(pt(u(0.5), 0.58, 2), pt(u(0.5), 0.58, 50), a(const Color(0xFF0C0E10)), 1.5);
        }
        for (var i = 0; i < 3; i++) {
          _line(pt(u(0.2), 0.58, 7.0 + i * 4), pt(u(0.8), 0.58, 7.0 + i * 4), a(const Color(0xFF15191C)));
        }
        _line(pt(u(0.62), 0.6, 25), pt(u(0.82), 0.6, 25), a(const Color(0xFFD8DEE2)), 2.2);
      }
      slab(0.92, 1, 0.34, 0.66, 0, 56, frameTop, frameFace, frameSide);
      slab(0, 1, 0.34, 0.66, 52, 58, frameTop, frameFace, frameSide);
      // Keypad light.
      _c.drawCircle(pt(0.96, 0.68, 32), 2.6, _fill(d.open ? const Color(0xFF35E08A) : const Color(0xFFFF4B3E)));
    }));
  }

  void _collectEntities(List<_Item> items, Rect visible) {
    final w = world;
    for (final g in w.guards) {
      if (!visible.contains(isoProject(g.x, g.y))) continue;
      items.add(_Item(g.x + g.y - (g.alive ? 0 : 0.15), () => _guard(g)));
    }
    final p = w.player;
    items.add(_Item(p.x + p.y, () => _playerSprite(p)));
    for (final cam in w.cameras) {
      items.add(_Item(cam.x + cam.y + 0.1, () => _camera(cam)));
    }
    for (final item in w.pickups) {
      if (!item.taken) items.add(_Item(item.x + item.y - 0.2, () => _pickup(item)));
    }
    for (final ch in w.charges) {
      items.add(_Item(ch.x + ch.y + 0.3, () => _charge(ch)));
    }
    for (final l in w.lasers) {
      _collectLaser(items, l);
    }
    for (final pt in w.particles) {
      items.add(_Item(pt.x + pt.y + 0.2, () {
        _c.drawCircle(isoProject(pt.x, pt.y, pt.z), pt.size,
            _fill(pt.color.withValues(alpha: (pt.life / pt.maxLife).clamp(0.0, 1.0))));
      }));
    }
  }

  void _collectLaser(List<_Item> items, Laser l) {
    final w = world;
    final on = !w.lasersDisabled && l.isOn(w.time);
    // Faint warning shortly before the beam re-arms.
    final soon = !w.lasersDisabled && !on && l.isOn(w.time + 0.5);
    final segments = math.max((l.bx - l.ax).abs(), (l.by - l.ay).abs()).round();
    for (var i = 0; i < segments; i++) {
      final t0 = i / segments, t1 = (i + 1) / segments;
      final x0 = ui.lerpDouble(l.ax, l.bx, t0)!, y0 = ui.lerpDouble(l.ay, l.by, t0)!;
      final x1 = ui.lerpDouble(l.ax, l.bx, t1)!, y1 = ui.lerpDouble(l.ay, l.by, t1)!;
      items.add(_Item((x0 + x1 + y0 + y1) / 2, () {
        _line(isoProject(x0, y0), isoProject(x1, y1), on ? const Color(0x55FF2020) : const Color(0x22000000), 3);
        if (on) {
          _line(isoProject(x0, y0, 14), isoProject(x1, y1, 14), const Color(0x55FF2A2A), 5);
          _line(isoProject(x0, y0, 14), isoProject(x1, y1, 14), const Color(0xFFFF3030), 1.6);
        } else if (soon) {
          _line(isoProject(x0, y0, 14), isoProject(x1, y1, 14), const Color(0x44FF3030), 1);
        }
      }));
    }
    void emitter(double x, double y) {
      items.add(_Item(x + y + 0.05, () {
        final c = isoProject(x, y, 14);
        _c.drawRect(Rect.fromCenter(center: c, width: 7, height: 9), _fill(const Color(0xFF121416)));
        _c.drawCircle(c, 1.6, _fill(on ? const Color(0xFFFF5050) : const Color(0xFF5A2020)));
      }));
    }

    emitter(l.ax, l.ay);
    emitter(l.bx, l.by);
  }

  void _shadow(Offset feet) {
    _c.drawOval(Rect.fromCenter(center: feet + const Offset(7, 2), width: 30, height: 12), _fill(const Color(0x33000000)));
    _c.drawOval(Rect.fromCenter(center: feet, width: 20, height: 9), _fill(const Color(0x55000000)));
  }

  /// Draws an operative at [feet], facing a world angle.
  void _human(Offset feet, double facing, double phase, double moving,
      {required Color suit,
      required Color vest,
      required Color skin,
      required Color head,
      required bool aiming,
      required bool armed,
      int style = 0,
      double muzzle = 0}) {
    var fx = (math.cos(facing) - math.sin(facing)) * 2;
    var fy = math.cos(facing) + math.sin(facing);
    final len = math.sqrt(fx * fx + fy * fy);
    final dir = Offset(fx / len, fy / len);
    final side = Offset(-dir.dy, dir.dx * 0.55);
    final swing = math.sin(phase) * moving;
    final bob = math.cos(phase * 2).abs() * moving * 1.4;
    _shadow(feet);
    const outline = Color(0xFF07090B);

    // Legs and boots.
    for (final s in [-1.0, 1.0]) {
      final hip = feet + side * (3.2 * s) - Offset(0, 16 + bob);
      final lift = math.max(0.0, math.cos(phase) * s * moving) * 3;
      final foot = feet + side * (3.8 * s) + dir * (swing * s * 7) - Offset(0, lift);
      final knee = Offset.lerp(hip, foot, 0.5)! + dir * 1.6;
      _line(hip, knee, outline, 6.4);
      _line(knee, foot, outline, 6);
      _line(hip, knee, suit, 4.8);
      _line(knee, foot, suit, 4.4);
      _line(foot, foot + dir * 3, const Color(0xFF15181B), 4.6);
    }

    final hipC = feet - Offset(0, 16 + bob);
    final chest = feet - Offset(0, 29 + bob) + dir * (moving * 1.5);
    final shoulderL = chest - side * 7.5, shoulderR = chest + side * 7.5;

    void arms() {
      for (final s in [-1.0, 1.0]) {
        final shoulder = chest + side * (7.2 * s);
        Offset hand;
        if (aiming && armed) {
          hand = chest + dir * 13 + side * (1.6 * s) + const Offset(0, 1);
        } else {
          hand = shoulder + Offset(0, 12) - dir * (swing * s * 6) + dir * 1.5;
        }
        final elbow = Offset.lerp(shoulder, hand, 0.5)! + Offset(0, aiming ? 2.5 : 0) + side * (1.4 * s);
        _line(shoulder, elbow, outline, 5.4);
        _line(elbow, hand, outline, 4.8);
        _line(shoulder, elbow, suit, 4);
        _line(elbow, hand, suit, 3.4);
        _c.drawCircle(hand, 2, _fill(style == 0 ? const Color(0xFF23282C) : skin));
      }
      if (armed) {
        final grip = aiming ? chest + dir * 13 : chest + side * 7.2 + const Offset(0, 12);
        final barrel = aiming ? dir * 11 : dir * 7 + const Offset(0, 2);
        _line(grip, grip + barrel, const Color(0xFF0B0D0F), 3.4);
        _line(grip + barrel * 0.55, grip + barrel, const Color(0xFF59626A), 2);
        if (muzzle > 0) {
          _c.drawCircle(grip + barrel * 1.3, 5, _fill(const Color(0xCCFFD166)));
          _c.drawCircle(grip + barrel * 1.3, 2.4, _fill(const Color(0xFFFFFFFF)));
        }
      }
    }

    final facingAway = dir.dy < -0.25;
    if (facingAway) arms();

    final torso = Path()
      ..addPolygon([shoulderL, shoulderR, hipC + side * 5, hipC - side * 5], true);
    _c.drawPath(torso, _fill(suit));
    _line(shoulderL, shoulderR, suit, 6);
    _c.drawPath(torso, _stroke(outline, 1.2));
    // Vest or jacket front.
    _poly([
      Offset.lerp(shoulderL, shoulderR, 0.2)!,
      Offset.lerp(shoulderL, shoulderR, 0.8)!,
      hipC + side * 3.6 - const Offset(0, 3),
      hipC - side * 3.6 - const Offset(0, 3),
    ], vest);
    _line(hipC - side * 4.6, hipC + side * 4.6, outline, 2.4);
    if (facingAway && style == 0) {
      _c.drawOval(Rect.fromCenter(center: chest + const Offset(0, 4), width: 9, height: 11), _fill(const Color(0xFF15191D)));
    }
    if (style == 2) {
      // Gold epaulettes and medals.
      _c.drawCircle(shoulderL, 2.4, _fill(const Color(0xFFFFC83D)));
      _c.drawCircle(shoulderR, 2.4, _fill(const Color(0xFFFFC83D)));
      if (!facingAway) {
        _c.drawCircle(chest + side * 2.5 + const Offset(0, 2), 1.4, _fill(const Color(0xFFFFD86B)));
        _c.drawCircle(chest + side * 2.5 + const Offset(0, 6), 1.4, _fill(const Color(0xFFE0524A)));
      }
    }

    if (!facingAway) arms();

    // Head and headgear.
    final headC = feet - Offset(0, 39 + bob) + dir * (moving * 1.8);
    _c.drawCircle(headC, 6.4, _fill(outline));
    _c.drawCircle(headC, 5.6, _fill(skin));
    if (facingAway) _c.drawCircle(headC, 5.4, _fill(head));
    final cap = Rect.fromCircle(center: headC - const Offset(0, 1), radius: 6.2);
    _c.drawArc(cap, math.pi, math.pi, true, _fill(head));
    if (style == 0) {
      // Balaclava with night vision lenses.
      if (!facingAway) {
        _c.drawCircle(headC, 5.6, _fill(head));
        _line(headC + dir * 3.4 - side * 2.6, headC + dir * 3.4 + side * 2.6, const Color(0xFF39F0A0), 2);
      }
    } else if (style == 1) {
      _line(headC - const Offset(6.2, 0), headC + const Offset(6.2, 0), head, 2.6);
      if (!facingAway) _line(headC + dir * 3 - side * 2.5, headC + dir * 3 + side * 2.5, const Color(0xFF1B1F23), 2.4);
    } else {
      // Red beret with badge.
      _c.drawOval(Rect.fromCenter(center: headC - Offset(dir.dx * -1.5, 5), width: 15, height: 7), _fill(const Color(0xFFB3262B)));
      _c.drawCircle(headC - const Offset(0, 4) + dir * 3, 1.6, _fill(const Color(0xFFFFC83D)));
    }
  }

  void _playerSprite(Player p) {
    final feet = isoProject(p.x, p.y);
    _c.drawOval(Rect.fromCenter(center: feet, width: 28, height: 14), _stroke(const Color(0xAA2EC4F1), 1.5));
    _human(feet, p.facing, p.walkPhase, p.moving,
        suit: const Color(0xFF1B2128),
        vest: const Color(0xFF2D3742),
        skin: const Color(0xFFD6A67E),
        head: const Color(0xFF12161B),
        aiming: p.aimT > 0,
        armed: p.weapon == Weapon.pistol);
    if (p.reloadT > 0) {
      final r = Rect.fromCircle(center: feet - const Offset(0, 56), radius: 6);
      _c.drawArc(r, -math.pi / 2, math.pi * 2 * (1 - p.reloadT / 1.1), false, _stroke(kCyan, 2.5));
    }
  }

  void _guard(Guard g) {
    final feet = isoProject(g.x, g.y);
    if (!g.alive) {
      final a = g.deadFacing;
      final head = isoProject(g.x + math.cos(a) * 0.45, g.y + math.sin(a) * 0.45, 3);
      final legs = isoProject(g.x - math.cos(a) * 0.45, g.y - math.sin(a) * 0.45, 2);
      final body = g.isGeneral ? const Color(0xFF6B6440) : const Color(0xFF2E343A);
      _c.drawOval(Rect.fromCenter(center: feet + const Offset(3, 2), width: 36, height: 18), _fill(const Color(0x88701414)));
      _line(legs, feet, const Color(0xFF15181B), 7);
      _line(feet, Offset.lerp(feet, head, 0.75)!, body, 11);
      _line(feet, feet + const Offset(9, 7), body, 4);
      _c.drawCircle(head, 5.5, _fill(g.isGeneral ? const Color(0xFFB3262B) : const Color(0xFF3F474E)));
      return;
    }
    final general = g.isGeneral;
    final elite = g.kind == GuardKind.elite;
    _human(feet, g.facing, g.walkPhase, g.moving,
        suit: general
            ? const Color(0xFF6E6842)
            : elite
                ? const Color(0xFF3A2226)
                : const Color(0xFF3A424A),
        vest: general
            ? const Color(0xFF847C50)
            : elite
                ? const Color(0xFF571F25)
                : const Color(0xFF252B31),
        skin: const Color(0xFFCB9A74),
        head: general
            ? const Color(0xFF5B5A55)
            : elite
                ? const Color(0xFF2A1114)
                : const Color(0xFF59635A),
        aiming: g.state == GuardState.alert,
        armed: true,
        style: general ? 2 : 1,
        muzzle: g.muzzleT);
  }

  void _camera(SecurityCamera cam) {
    final mount = cam.northWall
        ? isoProject(cam.x, cam.y - 0.12, 44)
        : isoProject(cam.x - 0.12, cam.y, 44);
    final head = isoProject(cam.x, cam.y, 40);
    _c.drawRect(Rect.fromCenter(center: mount, width: 8, height: 10), _fill(const Color(0xFF3B4248)));
    _line(mount, head, const Color(0xFF22272B), 3);
    if (cam.broken) {
      _line(head, head + const Offset(5, 9), const Color(0xFF15181B), 8);
      _line(head + const Offset(-4, -3), head + const Offset(4, 4), const Color(0xFFFF7A3D), 1.4);
      _line(head + const Offset(5, 9), head + const Offset(2, 17), const Color(0xFF15181B), 1);
      return;
    }
    final lens = isoProject(cam.x + math.cos(cam.angle) * 0.32, cam.y + math.sin(cam.angle) * 0.32, 37);
    _line(head, lens, const Color(0xFF14171A), 10);
    _line(head, lens, const Color(0xFF5A646D), 7);
    _c.drawCircle(lens, 3.2, _fill(const Color(0xFF0B0D0F)));
    _c.drawCircle(lens, 1.6, _fill(cam.detection > 0.05 ? const Color(0xFFFF3030) : const Color(0xFF35E08A)));
  }

  void _pickup(Pickup item) {
    final bob = math.sin(world.time * 3 + item.x) * 2;
    final c = isoProject(item.x, item.y, 10 + bob);
    _c.drawOval(Rect.fromCenter(center: isoProject(item.x, item.y), width: 20, height: 9), _fill(const Color(0x442EC4F1)));
    final r = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: 15, height: 12), const Radius.circular(2));
    _c.drawRRect(r, _fill(item.type == '+' ? const Color(0xFFE9EEF0) : const Color(0xFF1C2A33)));
    _c.drawRRect(r, _stroke(kCyan, 1.2));
    if (item.type == '+') {
      _line(c - const Offset(3.5, 0), c + const Offset(3.5, 0), const Color(0xFFE0393E), 2.6);
      _line(c - const Offset(0, 3.5), c + const Offset(0, 3.5), const Color(0xFFE0393E), 2.6);
    } else if (item.type == 'a') {
      for (var i = -1; i <= 1; i++) {
        _line(c + Offset(i * 4.0, 3), c + Offset(i * 4.0, -3), const Color(0xFFFFC83D), 2.2);
      }
    } else if (item.type == '4') {
      _c.drawRect(Rect.fromCenter(center: c, width: 8, height: 5), _fill(kCyan));
    } else {
      _c.drawCircle(c, 3.5, _stroke(kCyan, 1.4));
    }
  }

  void _charge(Charge ch) {
    final c = isoProject(ch.x, ch.y, 22);
    _c.drawRect(Rect.fromCenter(center: c, width: 13, height: 10), _fill(const Color(0xFF3E4A2E)));
    _line(c + const Offset(-6, -5), c + const Offset(-9, -11), const Color(0xFF111111), 1.2);
    final blink = (ch.fuse * 6).floor().isEven;
    _c.drawCircle(c, 2.4, _fill(blink ? const Color(0xFFFF3030) : const Color(0xFF5A1010)));
    if (blink) _c.drawCircle(c, 7, _fill(const Color(0x44FF3030)));
  }

  void _text(String s, Offset center, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(fontFamily: 'Roboto', color: color, fontSize: size, fontWeight: FontWeight.w800, shadows: const [Shadow(blurRadius: 3, color: Colors.black)])),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(_c, center - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  void _meter(Offset at, double value, Color color) {
    final r = Rect.fromCircle(center: at, radius: 7);
    _c.drawCircle(at, 8.5, _fill(const Color(0xCC0A0E12)));
    _c.drawArc(r, -math.pi / 2, math.pi * 2 * value.clamp(0.0, 1.0), false, _stroke(color, 2.6));
  }

  void _paintOverlays() {
    final w = world;
    for (final t in w.tracers) {
      _line(t.from, t.to, t.color.withValues(alpha: 0.8), 1.6);
    }
    for (final g in w.guards) {
      if (!g.alive) continue;
      final at = isoProject(g.x, g.y, 58);
      if (g.state == GuardState.alert) {
        _meter(at, 1, const Color(0xFFFF3B30));
        _text('!', at, const Color(0xFFFF6A5F), 12);
      } else if (g.detection > 0.03 || g.state == GuardState.investigate) {
        _meter(at, g.detection, const Color(0xFFFFC400));
        _text('?', at, const Color(0xFFFFD84D), 11);
      }
      if (g.isGeneral) {
        final top = isoProject(g.x, g.y, 72 + math.sin(w.time * 4) * 2);
        _poly([top + const Offset(0, -6), top + const Offset(5, 0), top + const Offset(0, 6), top + const Offset(-5, 0)], const Color(0xFFFF4B3E));
        _text('GENERAL', top - const Offset(0, 13), const Color(0xFFFF8A80), 8);
      }
    }
    for (final c in w.cameras) {
      if (!c.broken && c.detection > 0.03) _meter(isoProject(c.x, c.y, 60), c.detection, const Color(0xFFFF3B30));
    }
    // Aim reticle on the current auto target.
    final t = w.autoTarget;
    if (t != null) {
      final at = t is Guard ? isoProject(t.x, t.y, 24) : isoProject((t as SecurityCamera).x, t.y, 40);
      final r = t is Guard ? 16.0 : 11.0;
      const col = Color(0xFFFF5347);
      for (var i = 0; i < 4; i++) {
        _c.drawArc(Rect.fromCircle(center: at, radius: r), i * math.pi / 2 + w.time * 1.5, 0.8, false, _stroke(col, 1.8));
      }
    }
    for (final ch in w.charges) {
      _text(ch.fuse.toStringAsFixed(1), isoProject(ch.x, ch.y, 66), const Color(0xFFFF6A5F), 14);
    }
  }

  /// Edge-of-screen pointer to the General or the extraction pad.
  void _paintObjectiveArrow(Size size, ViewTransform view) {
    final w = world;
    double tx, ty;
    if (w.generalDead) {
      tx = w.exit.x + 0.5;
      ty = w.exit.y + 0.5;
    } else {
      final g = w.guards.last;
      tx = g.x;
      ty = g.y;
    }
    final target = view.toScreen(isoProject(tx, ty, 20));
    // Stay clear of the objective box, the buttons and the minimap.
    final safe = Rect.fromLTRB(70, 96, size.width - 70, size.height - 120);
    if (safe.contains(target)) return;
    final d = target - view.center;
    final k = math.min(
        d.dx.abs() < 1 ? 1e9 : (size.width / 2 - 90) / d.dx.abs(),
        d.dy.abs() < 1 ? 1e9 : (size.height / 2 - 100) / d.dy.abs());
    final raw = view.center + d * k;
    final at = Offset(
        math.min(raw.dx, raw.dy > size.height - 190 ? size.width - 300 : size.width - 60), raw.dy);
    final a = math.atan2(d.dy, d.dx);
    final col = w.generalDead ? const Color(0xFF35E08A) : kCyan;
    Offset rot(double x, double y) =>
        at + Offset(x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a));
    _c.drawPath(
        Path()..addPolygon([rot(12, 0), rot(-6, -9), rot(-1, 0), rot(-6, 9)], true),
        _fill(col));
    final metres = (math.sqrt(math.pow(tx - w.player.x, 2) + math.pow(ty - w.player.y, 2)) * 2).round();
    _text('${metres}m', at - Offset(math.cos(a) * 24, math.sin(a) * 18), col, 12);
  }

  @override
  bool shouldRepaint(IsoPainter oldDelegate) => oldDelegate.world != world;
}

// ─────────────────────────────── Minimap ───────────────────────────────

class MinimapPainter extends CustomPainter {
  MinimapPainter(this.world) : super(repaint: world);
  final World world;

  @override
  void paint(Canvas canvas, Size size) {
    final w = world;
    final center = size.center(Offset.zero);
    final radius = size.width / 2;
    final paint = Paint();
    canvas.drawCircle(center, radius, paint..color = const Color(0xC0101820));
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: radius)));
    final s = size.width / 140;
    Offset map(double x, double y) =>
        center + Offset((x - y - w.player.x + w.player.y) * 6, (x + y - w.player.x - w.player.y) * 3) * s;
    Path diamond(int x, int y) => Path()
      ..addPolygon([
        map(x.toDouble(), y.toDouble()),
        map(x + 1.0, y.toDouble()),
        map(x + 1.0, y + 1.0),
        map(x.toDouble(), y + 1.0),
      ], true);
    final floor = Path(), walls = Path(), cracked = Path(), doors = Path(), props = Path();
    for (var y = 0; y < w.height; y++) {
      for (var x = 0; x < w.width; x++) {
        final c = w.grid[y][x];
        if (c == ' ') continue;
        if ((x - w.player.x).abs() > 17 || (y - w.player.y).abs() > 17) continue;
        final target = switch (c) {
          '.' => floor,
          '#' => walls,
          'X' => cracked,
          'D' || 'H' => (w.doorAt(x, y)!.open ? floor : doors),
          _ => props,
        };
        target.addPath(diamond(x, y), Offset.zero);
      }
    }
    canvas.drawPath(floor, paint..color = const Color(0xAA1D6F99));
    canvas.drawPath(props, paint..color = const Color(0xAA155170));
    canvas.drawPath(walls, paint..color = const Color(0xCCB9C6CE));
    canvas.drawPath(cracked, paint..color = const Color(0xFFFF9F43));
    canvas.drawPath(doors, paint..color = const Color(0xFFFFD84D));

    for (final c in w.cameras) {
      canvas.drawCircle(map(c.x, c.y), 2.2 * s,
          paint..color = c.broken ? const Color(0xFF55606A) : const Color(0xFF35E08A));
    }
    for (final g in w.guards) {
      if (!g.alive) continue;
      final at = map(g.x, g.y);
      if (g.isGeneral) continue;
      canvas.drawCircle(at, 3 * s,
          paint..color = g.state == GuardState.alert ? const Color(0xFFFF3B30) : const Color(0xFFFF8A65));
      canvas.drawLine(
          at,
          map(g.x + math.cos(g.facing) * 1.2, g.y + math.sin(g.facing) * 1.2),
          paint..strokeWidth = 1.4);
    }

    // Objective markers, pinned to the rim when out of range.
    void marker(double x, double y, Color color) {
      var at = map(x, y);
      final d = at - center;
      if (d.distance > radius - 8) at = center + d / d.distance * (radius - 8);
      final k = 5.5 * s;
      canvas.drawPath(
          Path()..addPolygon([at + Offset(0, -k), at + Offset(k, 0), at + Offset(0, k), at + Offset(-k, 0)], true),
          paint..color = color);
    }

    final general = w.guards.last;
    if (general.alive) marker(general.x, general.y, const Color(0xFFFF2D55));
    marker(w.exit.x + 0.5, w.exit.y + 0.5, w.generalDead ? const Color(0xFF35E08A) : const Color(0xFF2EC4F1));

    canvas.drawCircle(center, 4 * s, paint..color = Colors.white);
    canvas.drawLine(
        center,
        map(w.player.x + math.cos(w.player.facing) * 1.4, w.player.y + math.sin(w.player.facing) * 1.4),
        paint..strokeWidth = 2);
    canvas.restore();
    canvas.drawCircle(
        center,
        radius - 1,
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = w.alarm ? const Color(0xFFFF3B30) : const Color(0xFF1B6C92));
  }

  @override
  bool shouldRepaint(MinimapPainter oldDelegate) => oldDelegate.world != world;
}

// ─────────────────────────────── Lockpicking ───────────────────────────────

/// Pin-tumbler mini-game. Tap the pins in the order the lock reveals: the next
/// pin in the sequence glints. A wrong pin drops progress.
class LockpickOverlay extends StatefulWidget {
  const LockpickOverlay({
    super.key,
    required this.pins,
    required this.pro,
    required this.onSuccess,
    required this.onCancel,
    required this.onSound,
    required this.onMistake,
    this.seed,
  });

  final int pins;
  final bool pro;
  final VoidCallback onSuccess, onCancel, onMistake;
  final void Function(String) onSound;
  final int? seed;

  @override
  State<LockpickOverlay> createState() => _LockpickOverlayState();
}

class _LockpickOverlayState extends State<LockpickOverlay> with SingleTickerProviderStateMixin {
  late final math.Random _rng = math.Random(widget.seed);
  late final List<int> order = List.generate(widget.pins, (i) => i)..shuffle(_rng);
  late final List<double> lengths = List.generate(widget.pins, (_) => 0.34 + _rng.nextInt(4) * 0.13);
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();
  int set = 0;
  int? wrong;
  Timer? _wrongTimer, _doneTimer;

  @override
  void dispose() {
    _wrongTimer?.cancel();
    _doneTimer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  void _tap(int pin) {
    if (set >= widget.pins || order.indexOf(pin) < set) return;
    if (pin == order[set]) {
      setState(() {
        set++;
        wrong = null;
      });
      widget.onSound('pick');
      if (set == widget.pins) {
        _doneTimer = Timer(const Duration(milliseconds: 280), widget.onSuccess);
      }
    } else {
      widget.onSound('pickBad');
      widget.onMistake();
      setState(() {
        wrong = pin;
        set = widget.pro ? math.max(0, set - 1) : math.max(0, set - 3);
      });
      _wrongTimer?.cancel();
      _wrongTimer = Timer(const Duration(milliseconds: 350), () {
        if (mounted) setState(() => wrong = null);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0x88000000),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          width: 460,
          decoration: BoxDecoration(color: const Color(0xF00C141B), border: Border.all(color: const Color(0xFF1B6C92), width: 1.5)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(children: [
                const Icon(Icons.lock, color: kCyan, size: 18),
                const SizedBox(width: 8),
                const Text('PICK LOCK', style: TextStyle(color: kCyan, fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                const Spacer(),
                GestureDetector(
                  key: const ValueKey('lock-cancel'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onCancel,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                    decoration: BoxDecoration(border: Border.all(color: const Color(0xFF1B6C92))),
                    child: const Text('ABORT', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ),
            Container(height: 1, color: const Color(0xFF1B6C92)),
            SizedBox(
              height: 150,
              child: AnimatedBuilder(
                animation: _pulse,
                builder: (context, _) => Row(
                  children: List.generate(widget.pins, (i) {
                    final done = order.indexOf(i) < set;
                    final isNext = set < widget.pins && order[set] == i;
                    // The correct pin trembles and glints briefly each cycle.
                    final glintWindow = widget.pro ? 0.75 : 0.5;
                    final glint = isNext && _pulse.value < glintWindow ? math.sin(_pulse.value / glintWindow * math.pi) : 0.0;
                    return Expanded(
                      child: GestureDetector(
                        key: ValueKey('pin-$i'),
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (_) => _tap(i),
                        child: CustomPaint(
                          size: const Size(double.infinity, 150),
                          painter: _PinPainter(lengths[i], done, glint, wrong == i, math.sin(_pulse.value * 60) * glint * 2),
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ),
            Container(height: 1, color: const Color(0xFF1B6C92)),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: List.generate(
                  widget.pins,
                  (i) => Expanded(
                    child: Container(height: 7, margin: const EdgeInsets.symmetric(horizontal: 3), color: i < set ? kCyan : const Color(0xFF173B4C)),
                  ),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text('TAP THE PIN THAT GLINTS TO PUSH IT UP  •  A WRONG PIN DROPS OTHERS',
                  textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFB7C9D3), fontSize: 11, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      ),
    );
  }
}

class _PinPainter extends CustomPainter {
  _PinPainter(this.length, this.done, this.glint, this.wrong, this.jitter);
  final double length, glint, jitter;
  final bool done, wrong;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF1B6C92);
    canvas.drawRect(Rect.fromLTWH(size.width - 1, 0, 1, size.height), paint);
    final cx = size.width / 2 + jitter;
    if (glint > 0) {
      canvas.drawRect(Offset.zero & size, paint..color = kCyan.withValues(alpha: glint * 0.14));
    }
    final color = wrong
        ? const Color(0xFFFF4B3E)
        : done
            ? kCyan
            : Color.lerp(const Color(0xFF2A7FA6), const Color(0xFFBFF0FF), glint)!;
    final h = length * 100;
    final top = done ? 12.0 : 44.0 - glint * 6;
    // Spring.
    paint
      ..color = const Color(0xFF3B5563)
      ..strokeWidth = 1.5;
    for (var i = 0; i < 6; i++) {
      final y = 4 + i * (top - 6) / 6;
      canvas.drawLine(Offset(cx - 8, y), Offset(cx + 8, y + (top - 6) / 12), paint);
    }
    paint.color = color;
    canvas.drawRect(Rect.fromLTWH(cx - 10, top, 20, 10), paint);
    canvas.drawRect(Rect.fromLTWH(cx - 10, top + 14, 20, h * 0.8), paint);
    final tipY = top + 14 + h * 0.8;
    canvas.drawPath(
        Path()
          ..moveTo(cx - 10, tipY)
          ..lineTo(cx + 10, tipY)
          ..lineTo(cx, tipY + 9)
          ..close(),
        paint);
  }

  @override
  bool shouldRepaint(_PinPainter old) =>
      old.done != done || old.glint != glint || old.wrong != wrong || old.jitter != jitter;
}
