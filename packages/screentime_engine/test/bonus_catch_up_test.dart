import 'package:screentime_engine/screentime_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Extra time counts from the situation when it is given, even when the
/// time is already overrun (limits lifted for a while, then put back).
void main() {
  const pc = 'pc';
  final engine = RuleEngine(config);
  final games = Rule(
    id: 'games',
    childId: child,
    appTarget: const AppTarget.group('games'),
    dailyQuota: min(60),
    carryOver: const CarryOverPolicy.nextDay(),
  );

  Bonus bonus(DateTime at, int minutes, {String? device}) => Bonus.forRule(
    id: 'b-$at-$device',
    childId: child,
    ruleId: 'games',
    deviceTarget: device == null
        ? const DeviceTarget.all()
        : DeviceTarget.device(device),
    amount: min(minutes),
    grantedAt: at,
    validUntil: addDays(dayOf(at), 1),
  );

  // The hour of games, then 30 minutes with the limits lifted.
  final lifted = [use(tablet, 'minecraft', at(5, 9), 90)];

  FamilyState state(
    List<Bonus> bonuses, {
    Rule? rule,
    List<UsageSegment> more = const [],
  }) => FamilyState(
    rules: [rule ?? games],
    bonuses: bonuses,
    usage: [...lifted, ...more],
  );

  test('15 minutes given after 30 minutes over are 15 minutes to use', () {
    final given = [bonus(at(5, 11), 15)];
    expect(check(state(const []), at(5, 11)).allowed, isFalse);
    expect(check(state(given), at(5, 11)).remaining, min(15));
    expect(
      check(
        state(given, more: [use(tablet, 'minecraft', at(5, 11), 10)]),
        at(5, 11, 10),
      ).remaining,
      min(5),
    );
    expect(
      check(
        state(given, more: [use(tablet, 'minecraft', at(5, 11), 15)]),
        at(5, 11, 15),
      ).allowed,
      isFalse,
    );
  });

  test('the day keeps the bonus given apart from what it wiped out', () {
    final s = state([bonus(at(5, 11), 15)]);
    final day = engine
        .dailyLedger(s, games, childId: child, now: at(5, 11))
        .last;
    expect(day.bonus, min(15));
    expect(day.caughtUp, min(30));
    expect(day.allowance, min(105));
    expect(day.overrun, Duration.zero);
    expect(
      engine.carriedOver(s, games, childId: child, day: at(6, 0)),
      Duration.zero,
    );
  });

  test('each bonus starts from where the child stands', () {
    // 15 minutes, overrun by 20 more, then 10 minutes; then 5 at once.
    final s = state(
      [bonus(at(5, 11), 15), bonus(at(5, 12), 10), bonus(at(5, 13), 5)],
      more: [use(tablet, 'minecraft', at(5, 11), 35)],
    );
    expect(check(s, at(5, 12)).remaining, min(10));
    expect(check(s, at(5, 13)).remaining, min(15));
  });

  test('given while time is left, it adds up as before', () {
    final s = FamilyState(
      rules: [games],
      usage: [use(tablet, 'minecraft', at(5, 9), 40)],
      bonuses: [bonus(at(5, 10), 15)],
    );
    expect(check(s, at(5, 10)).remaining, min(35));
  });

  test('given while the limits are lifted, it counts from then on', () {
    final s = state(
      [bonus(at(5, 10, 30), 15)],
      more: [use(tablet, 'minecraft', at(5, 10, 30), 5)],
    );
    final open = s.copyWith(
      dayUnlocks: [DayUnlock(id: 'u', childId: child, day: at(5, 0))],
    );
    expect(check(open, at(5, 10, 35)).reason, Reason.dayUnlocked);
    expect(check(s, at(5, 10, 35)).remaining, min(10));
  });

  test('a weekly and a rolling limit follow the same rule', () {
    for (final rule in [
      Rule(id: 'games', childId: child, weeklyQuota: min(60)),
      Rule(
        id: 'games',
        childId: child,
        rollingQuota: RollingQuota(quota: min(60), days: 3),
      ),
    ]) {
      final s = state([bonus(at(5, 11), 15)], rule: rule);
      expect(check(s, at(5, 11)).remaining, min(15));
      // Unused, it gives nothing the next day.
      expect(check(s, at(6, 9)).allowed, isFalse);
    }
  });

  test('saved time is used up before anything is wiped out', () {
    final rule = Rule(
      id: 'games',
      childId: child,
      appTarget: const AppTarget.group('games'),
      dailyQuota: min(60),
      rollover: const RolloverPolicy(days: 1),
    );
    // 60 of the day and 60 saved the day before: 30 left, plus 15.
    expect(
      check(state([bonus(at(5, 11), 15)], rule: rule), at(5, 11)).remaining,
      min(45),
    );
    // Wholly used and 20 beyond: 15.
    final s = state(
      [bonus(at(5, 12), 15)],
      rule: rule,
      more: [use(tablet, 'minecraft', at(5, 11), 50)],
    );
    expect(check(s, at(5, 12)).remaining, min(15));
  });

  test('a carry-over larger than the day does not take it', () {
    final s = FamilyState(
      rules: [games],
      usage: [use(tablet, 'minecraft', at(4, 9), 150)],
      bonuses: [bonus(at(5, 11), 15)],
    );
    expect(check(s, at(5, 11)).remaining, min(15));
  });

  test('on one device, it opens that one only', () {
    final s = state([bonus(at(5, 11), 15, device: pc)]);
    expect(check(s, at(5, 11), device: pc).remaining, min(15));
    expect(check(s, at(5, 11)).allowed, isFalse);
    final after = state(
      [bonus(at(5, 11), 15, device: pc)],
      more: [use(pc, 'minecraft', at(5, 11), 15)],
    );
    expect(check(after, at(5, 11, 15), device: pc).allowed, isFalse);
    // What was over before is still over, no more, no less.
    expect(
      engine.remainingQuota(after, games, childId: child, now: at(5, 11, 15)),
      min(-30),
    );
  });

  test('for every device after one device used its own', () {
    final s = state(
      [bonus(at(5, 11), 15, device: pc), bonus(at(5, 12), 10)],
      more: [use(pc, 'minecraft', at(5, 11), 15)],
    );
    expect(check(s, at(5, 12)).remaining, min(10));
    expect(check(s, at(5, 12), device: pc).remaining, min(10));
  });

  test('outside the hours, a new bonus opens them again', () {
    final hours = Rule(
      id: 'games',
      childId: child,
      schedule: WeeklySchedule({
        for (var d = DateTime.monday; d <= DateTime.sunday; d++)
          d: [TimeRange.hm(9, 0, 18, 0)],
      }),
    );
    // 15 minutes at 20:00, then 30 with the limits lifted.
    final s = FamilyState(
      rules: [hours],
      usage: [use(tablet, 'minecraft', at(5, 20), 45)],
      bonuses: [bonus(at(5, 20), 15), bonus(at(5, 21), 15)],
    );
    expect(check(s, at(5, 20, 45)).allowed, isFalse);
    expect(check(s, at(5, 21)).remaining, min(15));
  });
}
