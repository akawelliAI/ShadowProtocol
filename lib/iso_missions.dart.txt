import 'dart:math' as math;

/// Mission data for Shadow Protocol.
///
/// Map legend
///   #  wall                 X  cracked wall (C4)      (space) void
///   .  floor                D  locked door (6 pins)   H  security door (8 pins)
///   L  locker               C  wooden crate           b  cardboard box
///   T  specimen tube        R  reactor core           K  laser control terminal
///   P  player start         E  extraction pad
///   +  medkit   a  ammo   4  C4   m  mine   (pickups)
///
/// World angles: 0 = +x (screen down-right), pi/2 = +y (screen down-left).

class Tile {
  const Tile(this.x, this.y);
  final int x;
  final int y;
}

enum GuardKind { soldier, elite, general }

class GuardDef {
  const GuardDef(this.route, {this.kind = GuardKind.soldier});
  final List<Tile> route;
  final GuardKind kind;
}

/// Cameras sit on a floor tile that touches a wall to its north or west,
/// which are the two wall faces visible in the isometric view.
class CameraDef {
  const CameraDef(this.x, this.y, this.angle, {this.sweep = 0.55, this.range = 5.5});
  final int x;
  final int y;
  final double angle;
  final double sweep;
  final double range;
}

/// A straight beam between two floor tiles (inclusive). Both ends touch a wall.
class LaserDef {
  const LaserDef(this.x1, this.y1, this.x2, this.y2,
      {this.period = 3.6, this.onTime = 1.9, this.phase = 0});
  final int x1, y1, x2, y2;
  final double period, onTime, phase;
}

class MissionDef {
  const MissionDef({
    required this.id,
    required this.title,
    required this.codename,
    required this.briefing,
    required this.tips,
    required this.darkFloor,
    required this.map,
    required this.guards,
    required this.general,
    required this.cameras,
    required this.lasers,
    required this.reward,
  });

  final int id;
  final String title;
  final String codename;
  final String briefing;
  final List<String> tips;
  final bool darkFloor;
  final List<String> map;
  final List<GuardDef> guards;
  final GuardDef general;
  final List<CameraDef> cameras;
  final List<LaserDef> lasers;
  final int reward;
}

const List<MissionDef> kMissions = [
  // ───────────────────────────── MISSION 1 ─────────────────────────────
  MissionDef(
    id: 0,
    title: 'BIO-RESEARCH WING',
    codename: 'OPERATION GLASSHOUSE',
    briefing: 'General Varkov is inspecting the cloning program. He has sealed '
        'himself in an office behind the specimen lab. The office door is welded '
        'shut, but the lab wall beside it is failing. Breach it, end him, and '
        'leave through the north-east loading bay.',
    tips: [
      'Push the stick gently to sneak. A full push runs and makes noise.',
      'Tap a camera or guard to shoot it. SHOOT picks the marked target.',
      'At the cracked wall: equip C4, PLANT, then get at least 3 tiles away.',
    ],
    darkFloor: false,
    reward: 300,
    map: [
      '##############################',
      '#..LL.LL.LL.....#..LLLL......#',
      '#...............#...........C#',
      '#...............D........E..C#',
      '#.....CC........#............#',
      '#.....b.........#..+.......bb#',
      '#...#########D################',
      '#...#    #.........###########',
      '#...#    #.T.....T.#LL.LL.LL.#',
      '#...#    #.........#.........#',
      '#...#    #.T..T..T.#.......CC#',
      '#...######.........#.........#',
      '#.......##.........X.........#',
      '#.......##.........X.........#',
      '#..CC...##.T..T..T.#..bb.....#',
      '#.......##.........#.........#',
      '#b......##.........#C........#',
      '#bP..L..##.C.....bC#C.......L#',
      '#.....LL##....a....#+......LL#',
      '##############################',
    ],
    guards: [
      GuardDef([Tile(8, 3), Tile(14, 3)]),
      GuardDef([Tile(12, 9), Tile(12, 16), Tile(16, 16), Tile(16, 9)]),
      GuardDef([Tile(22, 16), Tile(27, 15)]),
    ],
    general: GuardDef(
      [Tile(25, 9), Tile(27, 12), Tile(23, 11)],
      kind: GuardKind.general,
    ),
    cameras: [
      CameraDef(1, 1, math.pi / 2 - 0.12, sweep: 0.22, range: 6.5),
      CameraDef(25, 1, math.pi / 2, sweep: 0.7),
    ],
    lasers: [],
  ),

  // ───────────────────────────── MISSION 2 ─────────────────────────────
  MissionDef(
    id: 1,
    title: 'REACTOR SUBLEVEL',
    codename: 'OPERATION COLDCORE',
    briefing: 'The General has moved underground to the reactor control room. '
        'Two ways in: pick the security door from the storage wing, or cross the '
        'laser gallery and blow the cracked wall from the specimen lab. Extract '
        'from the south-west service lift.',
    tips: [
      'Laser beams pulse. Cross while they are dark.',
      'The terminal in the reactor hall shuts down every laser.',
      'Walk up behind an unaware guard for a silent TAKEDOWN.',
    ],
    darkFloor: true,
    reward: 450,
    map: [
      '################################',
      '#......###############........K#',
      '#.P....#.............#.........#',
      '#..............................#',
      '#......#.............#...RR....#',
      '#....CC###############...RR....#',
      '#b...CC###############.........#',
      '###D##################.........#',
      '#........#############.......LL#',
      '#........#############..CC...LL#',
      '#.LL.....#........########D#####',
      '#........#.LL.LL..#............#',
      '#...CC...#........#............#',
      '#...CC...#........#..T..T..T...#',
      '#........H........#............#',
      '#........#...CC...X............#',
      '#..bb....#........X..T..T..T...#',
      '#........#........#............#',
      '#.....+..#.a....4.#............#',
      '#........###########..........m#',
      '#.E......###########LL.LL....aa#',
      '################################',
    ],
    guards: [
      GuardDef([Tile(2, 11), Tile(7, 11), Tile(7, 17), Tile(2, 17)]),
      GuardDef([Tile(23, 2), Tile(29, 3), Tile(29, 7), Tile(23, 7)]),
      GuardDef([Tile(21, 18), Tile(29, 18)]),
      GuardDef([Tile(29, 14), Tile(21, 14)]),
      GuardDef([Tile(11, 12), Tile(16, 12), Tile(16, 17)], kind: GuardKind.elite),
    ],
    general: GuardDef(
      [Tile(13, 14), Tile(16, 11), Tile(11, 17)],
      kind: GuardKind.general,
    ),
    cameras: [
      CameraDef(8, 2, 0.25, sweep: 0.3, range: 6),
      CameraDef(26, 1, math.pi / 2, sweep: 0.8),
      CameraDef(19, 11, math.pi / 4, sweep: 0.6),
      CameraDef(1, 8, math.pi / 3, sweep: 0.5),
    ],
    lasers: [
      LaserDef(11, 2, 11, 4, phase: 0),
      LaserDef(14, 2, 14, 4, phase: 1.2),
      LaserDef(17, 2, 17, 4, phase: 2.4),
      LaserDef(19, 12, 30, 12, period: 5, onTime: 2.4),
    ],
  ),

  // ───────────────────────────── MISSION 3 ─────────────────────────────
  MissionDef(
    id: 2,
    title: 'COMMAND BUNKER',
    codename: 'OPERATION LAST ORDER',
    briefing: 'Final target. The General is in the central command room with '
        'elite bodyguards. Security doors guard the flanks and the southern wall '
        'is cracked. Kill him and reach the south-east extraction shaft. He will '
        'not leave this bunker alive.',
    tips: [
      'Elite guards see farther and need three shots when alerted.',
      'Proximity mines on patrol routes clear a path without a sound from you.',
      'A laser terminal is hidden in the barracks.',
    ],
    darkFloor: true,
    reward: 700,
    map: [
      '##################################',
      '#....................CC..........#',
      '#................................#',
      '#..........LL.LL.................#',
      '#...################D#########...#',
      '#...#........#...............#...#',
      '#...#.K......#...............#...#',
      '#...#........#..CC.......CC..#...#',
      '#...#.LL.LL..H...............#...#',
      '#...#........#......T.T.T....#...#',
      '#...D........#...............#...#',
      '#...#..CC....#...............#...#',
      '#...#........#...............H...#',
      '#...#.LL.LL..#......T.T.T....#...#',
      '#...#........#...............#...#',
      '#...#...m....#..bb.......bb..#...#',
      '#...#........#...............#...#',
      '#...#4.....+.#.LL.LL...LL.LL.#...#',
      '#...#........#...............#...#',
      '#......##############XX#######...#',
      '#......#.........................#',
      '#.P....D.........................#',
      '#a.....#....bb...........CC....E.#',
      '##################################',
    ],
    guards: [
      GuardDef([Tile(2, 3), Tile(2, 13)]),
      GuardDef([Tile(6, 2), Tile(27, 2)]),
      GuardDef([Tile(31, 6), Tile(31, 18)], kind: GuardKind.elite),
      GuardDef([Tile(11, 21), Tile(27, 21)]),
      GuardDef([Tile(10, 7), Tile(10, 16), Tile(6, 16), Tile(6, 12)]),
      GuardDef([Tile(16, 6), Tile(26, 6), Tile(26, 11)], kind: GuardKind.elite),
      GuardDef([Tile(27, 16), Tile(15, 16), Tile(15, 11)], kind: GuardKind.elite),
    ],
    general: GuardDef(
      [Tile(24, 8), Tile(24, 14), Tile(18, 14), Tile(18, 8)],
      kind: GuardKind.general,
    ),
    cameras: [
      CameraDef(1, 1, 1.35, sweep: 0.35, range: 6),
      CameraDef(32, 1, math.pi / 2, sweep: 0.3, range: 6),
      CameraDef(14, 5, math.pi / 4, sweep: 0.6),
      CameraDef(28, 5, math.pi * 3 / 4, sweep: 0.6),
      CameraDef(8, 20, 0.3, sweep: 0.3, range: 6),
    ],
    lasers: [
      LaserDef(30, 9, 32, 9, phase: 0),
      LaserDef(30, 15, 32, 15, phase: 1.6),
      LaserDef(17, 20, 17, 22, phase: 0.8),
    ],
  ),
];
