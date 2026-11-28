import 'package:intl/intl.dart';

/// Formatting helpers shared by all screens.
abstract final class Fmt {
  static final _dt = DateFormat('yyyy-MM-dd HH:mm:ss');
  static final _num = NumberFormat.decimalPattern();

  /// ISO-8601 string or epoch seconds → local "yyyy-MM-dd HH:mm:ss".
  static String dateTime(Object? v) {
    final d = parseDate(v);
    return d == null ? '–' : _dt.format(d.toLocal());
  }

  static DateTime? parseDate(Object? v) {
    if (v == null) return null;
    if (v is num) {
      if (v == 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(v.toInt() * 1000, isUtc: true);
    }
    if (v is String && v.isNotEmpty) {
      final d = DateTime.tryParse(v);
      // Go zero time.
      if (d == null || d.year <= 1) return null;
      return d;
    }
    return null;
  }

  /// "3 min ago", "in 2 h".
  static String relative(Object? v) {
    final d = parseDate(v);
    if (d == null) return '–';
    final diff = DateTime.now().toUtc().difference(d.toUtc());
    final future = diff.isNegative;
    final s = duration(diff.abs().inSeconds);
    return future ? 'in $s' : '$s ago';
  }

  /// Seconds → "2 d 3 h", "5 min", "12 s".
  static String duration(num? seconds) {
    if (seconds == null) return '–';
    var s = seconds.toInt();
    if (s < 60) return '$s s';
    final d = s ~/ 86400;
    s %= 86400;
    final h = s ~/ 3600;
    s %= 3600;
    final m = s ~/ 60;
    if (d > 0) return h > 0 ? '$d d $h h' : '$d d';
    if (h > 0) return m > 0 ? '$h h $m min' : '$h h';
    return '$m min';
  }

  /// Stats arrive as strings (uint64) or numbers.
  static BigInt big(Object? v) {
    if (v == null) return BigInt.zero;
    if (v is int) return BigInt.from(v);
    if (v is num) return BigInt.from(v.toInt());
    return BigInt.tryParse('$v') ?? BigInt.zero;
  }

  static String count(Object? v) {
    final b = big(v);
    if (b.bitLength < 53) return _num.format(b.toInt());
    // Very large IPv6 counts: scientific notation.
    final s = b.toString();
    return '${s[0]}.${s.substring(1, 3)}e${s.length - 1}';
  }

  static String percent(num? v, {int digits = 1}) {
    if (v == null) return '–';
    return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : digits)} %';
  }

  static String bytes(num? v) {
    if (v == null) return '–';
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var x = v.toDouble();
    var i = 0;
    while (x >= 1024 && i < units.length - 1) {
      x /= 1024;
      i++;
    }
    return '${x.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
  }

  /// Kea lease state enum.
  static String leaseState(Object? s) => switch (s) {
        null || 0 => 'Valid',
        1 => 'Declined',
        2 => 'Expired/Reclaimed',
        3 => 'Released',
        4 => 'Registered',
        _ => 'Unknown',
      };

  /// Stork event levels.
  static String eventLevel(Object? l) => switch (l) {
        0 => 'Info',
        1 => 'Warning',
        2 => 'Error',
        _ => 'Unknown',
      };

  static String daemonName(Object? n) => switch (n) {
        'dhcp4' => 'DHCPv4',
        'dhcp6' => 'DHCPv6',
        'd2' => 'DDNS',
        'ca' => 'Control Agent',
        'netconf' => 'NETCONF',
        'named' => 'BIND 9',
        'pdns' => 'PowerDNS',
        _ => '${n ?? '–'}',
      };

  static String group(int id) => switch (id) {
        1 => 'super-admin',
        2 => 'admin',
        3 => 'read-only',
        _ => 'group $id',
      };

  /// Strips Stork entity markup (`<daemon id="1" name="dhcp4" ...>`) from
  /// event text, turning it into readable labels.
  static String eventText(String? t) {
    if (t == null) return '';
    return t.replaceAllMapped(RegExp(r'<(\w+)([^>]*)>'), (m) {
      final kind = m[1]!;
      final attrs = <String, String>{
        for (final a in RegExp(r'(\w+)="([^"]*)"').allMatches(m[2]!)) a[1]!: a[2]!,
      };
      final label = attrs['hostname'] ??
          attrs['label'] ??
          attrs['name'] ??
          attrs['address'] ??
          attrs['prefix'] ??
          attrs['login'] ??
          attrs['id'] ??
          '';
      return switch (kind) {
        'daemon' => '${daemonName(attrs['name'])}${attrs['machineId'] != null ? ' (machine ${attrs['machineId']})' : ''}',
        'machine' => attrs['hostname'] ?? attrs['address'] ?? 'machine',
        'subnet' => 'subnet ${attrs['prefix'] ?? label}',
        'user' => 'user ${attrs['login'] ?? label}',
        _ => '$kind $label'.trim(),
      };
    });
  }

  /// Normalizes MAC notations ("aa:bb:..", "AA-BB-..", "aabb.ccdd.eeff",
  /// "aabbccddeeff") to colon-separated lowercase hex. Returns null for
  /// anything else.
  static String? mac(String input) {
    final s = input.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f:.\-\s]+$').hasMatch(s)) return null;
    final hex = s.replaceAll(RegExp(r'[:.\-\s]'), '');
    if (hex.length != 12) return null;
    return [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)].join(':');
  }

  /// Finds the first MAC address inside free text such as a scanned label
  /// ("MAC: AA-BB-CC-DD-EE-FF", "S/N 123 MAC 001122334455").
  static String? findMac(String text) {
    final m = RegExp(
      r'(?<![0-9a-f])([0-9a-f]{2}([:\-])(?:[0-9a-f]{2}\2){4}[0-9a-f]{2}|[0-9a-f]{4}\.[0-9a-f]{4}\.[0-9a-f]{4}|[0-9a-f]{12})(?![0-9a-f])',
      caseSensitive: false,
    ).firstMatch(text);
    return m == null ? null : mac(m[1]!);
  }

  /// Colon-separated hex of arbitrary length; null if not valid hex bytes.
  static String? hexId(String input) {
    final hex = input.toLowerCase().replaceAll(RegExp(r'[\s:.\-]'), '');
    if (hex.isEmpty || hex.length.isOdd || !RegExp(r'^[0-9a-f]+$').hasMatch(hex)) return null;
    return [for (var i = 0; i < hex.length; i += 2) hex.substring(i, i + 2)].join(':');
  }
}
