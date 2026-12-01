import 'package:flutter_test/flutter_test.dart';
import 'package:velum/health.dart';
import 'package:velum/i18n.dart';
import 'package:velum/lockdown.dart';

void main() {
  setLanguage('zh');
  test('health', () {
    expect(health(null).tone, Tone.red);
    expect(health({'running': true, 'subscription': {'source': ''}}).title, '还没有订阅');
    final on = {'running': true, 'tun_on': true, 'subscription': {'source': 'https://x'}};
    expect(health(on).tone, Tone.green);
    expect(health({...on, 'network': {'paused': '原因'}}).tone, Tone.amber);
  });

  test('系统断网保护', () {
    expect(sysLockdownOn((alwaysOn: null, lockdown: null)), isNull);
    expect(sysLockdownOn((alwaysOn: true, lockdown: false)), isFalse);
    expect(sysLockdownOn((alwaysOn: true, lockdown: true)), isTrue);
    expect(sysLockdownText((alwaysOn: false, lockdown: false)), contains('始终开启的 VPN'));
  });
}
