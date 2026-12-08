import 'dart:convert';

import 'package:screentime_engine/screentime_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Extra time given on one device only: homework on the PC once the day's
/// time is used up, while the phone stays closed.
void main() {
  const pc = 'pc';
  final total = Rule(
    id: 'all',
    childId: child,
    dailyQuota: min(120),
    carryOver: const CarryOverPolicy.nextDay(),
  );
  final engine = RuleEngine(config);

  Bonus onPc(DateTime at, int minutes, {String rule = 'all'}) => Bonus.forRule(
    id: 'b-${at.hour}',
    childId: child,
    ruleId: rule,
    deviceTarget: const DeviceTarget.device(pc),
    amount: min(minutes),
    grantedAt: at,
    validUntil: addDays(dayOf(at), 1),
  );

  Duration? left(FamilyState s, DateTime now, [String? device]) => engine
      .remainingQuota(s, total, childId: child, deviceId: device, now: now);

  group('Once the time is used up', () {
    final usedUp = [
      use(phone, 'youtube', at(5, 14), 60),
      use(pc, 'minecraft', at(5, 15), 60),
    ];
    final given = FamilyState(
      rules: [total],
      usage: usedUp,
      bonuses: [onPc(at(5, 17), 30)],
    );

    test('the PC opens for the extra time, the phone stays closed', () {
      final d = check(given, at(5, 17), device: pc, app: 'word');
      expect(d.allowed, isTrue);
      expect(d.remaining, min(30));
      expect(check(given, at(5, 17), device: phone).allowed, isFalse);
    });

    test('the parent sees no time left anywhere else', () {
      expect(left(given, at(5, 17)), Duration.zero);
      expect(left(given, at(5, 17), pc), min(30));
    });

    test('used on the PC, it is no overrun and the phone stays closed', () {
      final after = given.copyWith(
        usage: [...usedUp, use(pc, 'word', at(5, 17), 30)],
      );
      expect(
        check(after, at(5, 17, 30), device: pc, app: 'word').allowed,
        isFalse,
      );
      expect(check(after, at(5, 17, 30), device: phone).allowed, isFalse);
      expect(left(after, at(5, 17, 30)), Duration.zero);
      expect(
        engine.dailyOverrun(after, total, childId: child, day: at(5, 0)),
        Duration.zero,
      );
      expect(
        engine.carriedOver(after, total, childId: child, day: at(6, 0)),
        Duration.zero,
      );
    });

    test('the phone used meanwhile is still an overrun', () {
      // Grace is over at once: 10 minutes on the phone at 17:00 (say, with
      // the app already open) overrun the day.
      final after = given.copyWith(
        usage: [...usedUp, use(phone, 'youtube', at(5, 17), 10)],
      );
      expect(
        engine.dailyOverrun(after, total, childId: child, day: at(5, 0)),
        min(10),
      );
      // The PC keeps its extra time.
      expect(left(after, at(5, 17, 10), pc), min(20));
    });
  });

  test('given early, it does not spill over to the phone', () {
    // One hour used, 30 minutes more on the PC at 10:00; then half an hour
    // on each device.
    final s = FamilyState(
      rules: [total],
      usage: [
        use(phone, 'youtube', at(5, 9), 60),
        use(pc, 'word', at(5, 10), 30),
        use(phone, 'youtube', at(5, 10, 30), 30),
      ],
      bonuses: [onPc(at(5, 10), 30)],
    );
    expect(left(s, at(5, 11), phone), Duration.zero);
    expect(left(s, at(5, 11), pc), min(30));
    expect(left(s, at(5, 11)), Duration.zero);
    expect(check(s, at(5, 11), device: phone).allowed, isFalse);
  });

  test('a device group covers its devices', () {
    final s = FamilyState(
      rules: [total],
      usage: [use(phone, 'youtube', at(5, 9), 120)],
      bonuses: [
        Bonus.forRule(
          id: 'b',
          childId: child,
          ruleId: 'all',
          deviceTarget: const DeviceTarget.group('tablets'),
          amount: min(15),
          grantedAt: at(5, 12),
          validUntil: at(6, 0),
        ),
      ],
    );
    expect(left(s, at(5, 12), tablet), min(15));
    expect(left(s, at(5, 12), phone), Duration.zero);
  });

  test('an unused one gives nothing the next day', () {
    final s = FamilyState(
      rules: [total],
      usage: [use(phone, 'youtube', at(5, 9), 120)],
      bonuses: [onPc(at(5, 17), 30)],
    );
    expect(left(s, at(6, 9), pc), min(120));
    expect(
      engine.dailyLedger(s, total, childId: child, now: at(6, 9)).first.bonus,
      Duration.zero,
    );
  });

  test('outside the hours, it opens them on that device only', () {
    final hours = Rule(
      id: 'h',
      childId: child,
      dailyQuota: min(120),
      schedule: WeeklySchedule({
        for (var d = DateTime.monday; d <= DateTime.sunday; d++)
          d: [TimeRange.hm(9, 0, 20, 0)],
      }),
    );
    final s = FamilyState(
      rules: [hours],
      usage: [use(phone, 'youtube', at(5, 9), 30)],
      bonuses: [onPc(at(5, 20, 30), 30, rule: 'h')],
    );
    expect(check(s, at(5, 20, 30), device: pc, app: 'word').allowed, isTrue);
    expect(
      check(s, at(5, 20, 30), device: phone).reason,
      Reason.outsideSchedule,
    );
  });

  test('the week counts it on its device only', () {
    final weekly = Rule(id: 'w', childId: child, weeklyQuota: min(120));
    final s = FamilyState(
      rules: [weekly],
      usage: [use(phone, 'youtube', at(5, 9), 120)],
      bonuses: [onPc(at(5, 17), 30, rule: 'w')],
    );
    Duration? weekLeft(String? device) => engine.remainingQuota(
      s,
      weekly,
      childId: child,
      deviceId: device,
      now: at(5, 17),
    );
    expect(weekLeft(pc), min(30));
    expect(weekLeft(phone), Duration.zero);
    expect(weekLeft(null), Duration.zero);
  });

  group('JSON', () {
    test('the device is kept', () {
      final b = onPc(at(5, 17), 30);
      final back = bonusFromJson(
        jsonDecode(jsonEncode(bonusToJson(b))) as Map<String, Object?>,
      );
      expect(back.deviceTarget, const DeviceTarget.device(pc));
      expect(back.onAllDevices, isFalse);
    });

    test('a bonus written before has every device', () {
      final b = Bonus.forRule(
        id: 'b',
        childId: child,
        ruleId: 'all',
        amount: min(30),
        grantedAt: at(5, 17),
        validUntil: at(6, 0),
      );
      final j = bonusToJson(b);
      expect(j.containsKey('deviceTarget'), isFalse);
      expect(bonusFromJson(j).onAllDevices, isTrue);
    });
  });
}
