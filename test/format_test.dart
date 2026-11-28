import 'package:flutter_test/flutter_test.dart';
import 'package:storky/ui/format.dart';

void main() {
  test('normalizes MAC notations', () {
    expect(Fmt.mac('AA-BB-CC-DD-EE-FF'), 'aa:bb:cc:dd:ee:ff');
    expect(Fmt.mac('aabb.ccdd.eeff'), 'aa:bb:cc:dd:ee:ff');
    expect(Fmt.mac('0011223344'), isNull);
    expect(Fmt.mac('MAC 001122334455'), isNull, reason: 'labels go through findMac');
  });

  test('extracts a MAC from scanned label text', () {
    expect(Fmt.findMac('MAC: 00-11-22-33-44-55'), '00:11:22:33:44:55');
    expect(Fmt.findMac('S/N 123456 MAC 001122AABBCC'), '00:11:22:aa:bb:cc');
    expect(Fmt.findMac('SN0011223344556677'), isNull, reason: 'longer hex runs are serials, not MACs');
    expect(Fmt.findMac('mixed 00:11-22:33:44:55'), isNull);
  });

  test('renders Stork entity markup in event text', () {
    expect(
      Fmt.eventText('communication with Stork agent on <machine id="1" address="192.168.1.67" hostname="dhcp"> failed'),
      'communication with Stork agent on dhcp failed',
    );
    expect(Fmt.eventText('<daemon id="1" name="dhcp4" machineId="1"> is down'), 'DHCPv4 (machine 1) is down');
  });

  test('formats uint64 statistics without overflow', () {
    expect(Fmt.count('168'), '168');
    expect(Fmt.count('18446744073709551616'), startsWith('1.84e19'));
  });

  test('ignores Go zero time and epoch 0', () {
    expect(Fmt.parseDate('0001-01-01T00:00:00Z'), isNull);
    expect(Fmt.parseDate(0), isNull);
    expect(Fmt.parseDate(1795859255)!.isUtc, isTrue);
  });
}
