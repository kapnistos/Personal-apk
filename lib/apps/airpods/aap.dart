import 'dart:convert';
import 'dart:typed_data';

/// The AirPods accessory protocol (AAP), as documented by the LibrePods project
/// (github.com/kavishdevar/librepods, docs/). AAP runs over a Bluetooth Classic L2CAP channel on PSM 0x1001.
///
/// Everything here is pure: it turns bytes into [AapEvent]s and settings into bytes, so it is tested without
/// a phone. The Android side only opens the channel and moves bytes.
///
/// A message is `04 00 04 00 [opcode lo] [opcode hi] [payload…]`.
class Aap {
  Aap._();

  static const psm = 0x1001;
  static const serviceUuid = '74ec2172-0bad-4d01-8f77-997b2be0722a';

  // Opcodes the app reads or writes.
  static const opBattery = 0x04;
  static const opEar = 0x06;
  static const opBudRole = 0x08;
  static const opControl = 0x09;
  static const opNotifications = 0x0F;
  static const opRename = 0x1A;
  static const opInfo = 0x1D;
  static const opConversation = 0x4B;
  static const opFeatures = 0x4D;

  /// Opens the session. Without it the AirPods answer nothing.
  static final handshake = Uint8List.fromList([0x00, 0x00, 0x04, 0x00, 0x01, 0x00, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

  /// Tells the AirPods which host features we support. Needed for Adaptive and for Conversation
  /// awareness while audio plays.
  static final features = message(opFeatures, [0xD7, 0, 0, 0, 0, 0, 0, 0]);

  /// Asks for every notification: battery, ear detection, listening mode, settings.
  static final notifications = message(opNotifications, [0xFF, 0xFF, 0xFF, 0xFF]);

  /// What is sent right after the channel opens, in order.
  static List<Uint8List> get opening => [handshake, features, notifications];

  static Uint8List message(int opcode, List<int> payload) =>
      Uint8List.fromList([0x04, 0x00, 0x04, 0x00, opcode & 0xFF, (opcode >> 8) & 0xFF, ...payload]);

  /// A control command: identifier plus up to four value bytes, always 11 bytes long.
  static Uint8List control(int id, List<int> values) {
    final v = [...values.take(4), ...List.filled(4 - values.take(4).length, 0)];
    return message(opControl, [id, ...v]);
  }

  /// Renames the AirPods. Android keeps showing the old name until they are paired again.
  static Uint8List rename(String name) {
    final clipped = utf8.encode(clipName(name));
    return message(opRename, [0x01, clipped.length, 0x00, ...clipped]);
  }

  /// [name] as far as it fits in the 32 bytes the AirPods keep. Cut between letters: a Greek letter takes two
  /// bytes, and half of one would show as a broken sign.
  static String clipName(String name) {
    final out = StringBuffer();
    var used = 0;
    for (final rune in name.runes) {
      final letter = String.fromCharCode(rune);
      used += utf8.encode(letter).length;
      if (used > 32) break;
      out.write(letter);
    }
    return out.toString();
  }

  /// Reads one message. Returns null for anything the app does not use.
  static AapEvent? parse(List<int> b) {
    if (b.length < 6 || b[0] != 0x04 || b[2] != 0x04) return null;
    final op = b[4] | (b[5] << 8);
    final p = b.sublist(6);
    try {
      switch (op) {
        case opBattery:
          return _battery(p);
        case opEar:
          if (p.length < 2) return null;
          return EarEvent(PodPlace.fromByte(p[0]), PodPlace.fromByte(p[1]));
        case opBudRole:
          if (p.isEmpty) return null;
          return BudRoleEvent(leftPrimary: p[0] != 0x02);
        case opControl:
          if (p.length < 2) return null;
          return ControlEvent(p[0], p.sublist(1));
        case opConversation:
          // 02 00 01 [level]: 1-2 started speaking, 3 stopped, 8-9 normal.
          if (p.length < 4) return null;
          return SpeakingEvent(p[3]);
        case opInfo:
          return _info(p);
      }
    } on RangeError {
      return null;
    }
    return null;
  }

  static BatteryEvent? _battery(List<int> p) {
    if (p.isEmpty) return null;
    final count = p[0];
    final out = <BudPart, BatteryLevel>{};
    final away = <BudPart>{};
    var o = 1;
    for (var i = 0; i < count && o + 3 < p.length; i++, o += 5) {
      final part = switch (p[o]) {
        0x04 => BudPart.left,
        0x02 => BudPart.right,
        0x08 => BudPart.caseBox,
        0x01 => BudPart.headset,
        _ => null,
      };
      final level = p[o + 2];
      final status = p[o + 3];
      if (part == null) continue;
      // Status 4 means that part is not connected: its level is stale, so it is left out.
      if (status == 0x04) away.add(part);
      if (status == 0x04 || level > 100) continue;
      out[part] = BatteryLevel(level, charging: status == 0x01 || status == 0x05);
    }
    return BatteryEvent(out, away: away);
  }

  static InfoEvent? _info(List<int> p) {
    // The strings start after a short binary prefix; find the first printable run.
    var start = 0;
    while (start < p.length && (p[start] < 0x20 || p[start] > 0x7E)) {
      start++;
    }
    final fields = <String>[];
    var cur = <int>[];
    for (var i = start; i < p.length && fields.length < 10; i++) {
      if (p[i] == 0) {
        fields.add(utf8.decode(cur, allowMalformed: true));
        cur = [];
      } else {
        cur.add(p[i]);
      }
    }
    if (fields.length < 5) return null;
    return InfoEvent(name: fields[0], model: fields[1], serial: fields[3], firmware: fields[4]);
  }
}

/// Control command identifiers (opcode 0x09).
class Ctl {
  Ctl._();
  static const micMode = 0x01;
  static const earDetection = 0x0A;
  static const listeningMode = 0x0D;
  static const clickHold = 0x16;
  static const pressSpeed = 0x17;
  static const holdDuration = 0x18;
  static const listeningCycle = 0x1A;
  static const oneBudAnc = 0x1B;
  static const chimeVolume = 0x1F;
  static const autoConnect = 0x20;
  static const volumeSwipe = 0x25;
  static const adaptiveVolume = 0x26;
  static const conversation = 0x28;
  static const adaptiveStrength = 0x2E;
  static const caseTone = 0x31;
  static const allowOff = 0x34;
  static const sleepDetection = 0x35;
}

enum ListeningMode {
  off(1, 'Off'),
  noiseCancellation(2, 'Noise cancellation'),
  transparency(3, 'Transparency'),
  adaptive(4, 'Adaptive');

  const ListeningMode(this.byte, this.label);
  final int byte;
  final String label;

  /// Bit in the press-and-hold cycle mask (control 0x1A).
  int get cycleBit => switch (this) {
    off => 0x01,
    noiseCancellation => 0x02,
    transparency => 0x04,
    adaptive => 0x08,
  };

  static ListeningMode? fromByte(int b) => values.where((m) => m.byte == b).firstOrNull;
}

enum PodPlace {
  inEar,
  outOfEar,
  inCase,
  away;

  static PodPlace fromByte(int b) => switch (b) {
    0 => inEar,
    1 => outOfEar,
    2 => inCase,
    _ => away,
  };

  String get label => switch (this) {
    inEar => 'In ear',
    outOfEar => 'Out',
    inCase => 'In case',
    away => 'Not connected',
  };
}

enum BudPart { left, right, caseBox, headset }

class BatteryLevel {
  const BatteryLevel(this.percent, {this.charging = false, this.lastSeen = false});
  final int percent;
  final bool charging;

  /// From before this part went out of reach, such as the case once its lid is closed.
  final bool lastSeen;

  @override
  bool operator ==(Object other) =>
      other is BatteryLevel &&
      other.percent == percent &&
      other.charging == charging &&
      other.lastSeen == lastSeen;
  @override
  int get hashCode => Object.hash(percent, charging, lastSeen);
}

sealed class AapEvent {
  const AapEvent();
}

class BatteryEvent extends AapEvent {
  const BatteryEvent(this.parts, {this.away = const {}});
  final Map<BudPart, BatteryLevel> parts;

  /// The parts the AirPods say they can't reach right now.
  final Set<BudPart> away;
}

/// Ear detection, as primary bud then secondary bud. [AirPodsState] maps it to left and right.
class EarEvent extends AapEvent {
  const EarEvent(this.primary, this.secondary);
  final PodPlace primary;
  final PodPlace secondary;
}

class BudRoleEvent extends AapEvent {
  const BudRoleEvent({required this.leftPrimary});
  final bool leftPrimary;
}

class ControlEvent extends AapEvent {
  const ControlEvent(this.id, this.values);
  final int id;
  final List<int> values;
  int get value => values.isEmpty ? 0 : values.first;
}

class SpeakingEvent extends AapEvent {
  const SpeakingEvent(this.level);
  final int level;
  bool get speaking => level <= 2;
}

class InfoEvent extends AapEvent {
  const InfoEvent({required this.name, required this.model, required this.serial, required this.firmware});
  final String name;
  final String model;
  final String serial;
  final String firmware;
}
