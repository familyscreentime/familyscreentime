import 'package:screentime_engine/screentime_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// What goes over the limit while the parent has lifted it was allowed: it
/// is no overrun. What went over before or after is one.
void main() {
  final engine = RuleEngine(config);
  final games = Rule(
    id: 'games',
    childId: child,
    appTarget: const AppTarget.group('games'),
    dailyQuota: min(60),
    carryOver: const CarryOverPolicy.nextDay(),
  );

  PastLift lift(DateTime from, DateTime until, {AppTarget? target}) => PastLift(
    id: 'l-$from',
    childId: child,
    appTarget: target,
    from: from,
    until: until,
  );

  UsageSegment play(DateTime start, int minutes) =>
      use(tablet, 'minecraft', start, minutes);

  Duration overrun(FamilyState s, [Rule? rule]) =>
      engine.dailyOverrun(s, rule ?? games, childId: child, day: at(5, 0));
  Duration carried(FamilyState s, [Rule? rule]) =>
      engine.carriedOver(s, rule ?? games, childId: child, day: at(6, 0));

  FamilyState state(
    List<UsageSegment> usage, {
    List<PastLift> lifts = const [],
    List<DayUnlock> unlocks = const [],
    List<Bonus> bonuses = const [],
    Rule? rule,
  }) => FamilyState(
    rules: [rule ?? games],
    usage: usage,
    pastLifts: lifts,
    dayUnlocks: unlocks,
    bonuses: bonuses,
  );

  test('lifted then put back: nothing is carried over', () {
    final s = state(
      [play(at(5, 9), 60), play(at(5, 11), 30)],
      lifts: [lift(at(5, 11), at(5, 11, 30))],
    );
    expect(overrun(s), Duration.zero);
    expect(carried(s), Duration.zero);
    expect(check(s, at(6, 9)).remaining, min(60));
    // The time still counts that day: closed once put back.
    expect(check(s, at(5, 11, 30)).allowed, isFalse);
    final day = engine
        .dailyLedger(s, games, childId: child, now: at(5, 12))
        .last;
    expect(day.excused, min(30));
    expect(day.consumed, min(90));
    // Without the lift, it is an overrun.
    expect(overrun(state(s.usage)), min(30));
  });

  test('only what goes beyond the time left is excused', () {
    // 40 minutes, then 30 while lifted: 10 over, allowed.
    final s = state(
      [play(at(5, 9), 40), play(at(5, 11), 30)],
      lifts: [lift(at(5, 11), at(5, 11, 30))],
    );
    expect(overrun(s), Duration.zero);
    final day = engine
        .dailyLedger(s, games, childId: child, now: at(5, 12))
        .last;
    expect(day.excused, min(10));
  });

  test('an overrun before the lift or after it still counts', () {
    // 8 over at 10:08, 30 more while lifted, 4 more afterwards.
    final usage = [play(at(5, 9), 68), play(at(5, 11), 30), play(at(5, 12), 4)];
    final s = state(usage, lifts: [lift(at(5, 11), at(5, 11, 30))]);
    expect(overrun(s), min(12));
    expect(carried(s), min(12));
  });

  test('left lifted until midnight, the overrun before it still counts', () {
    final usage = [play(at(5, 9), 68), play(at(5, 11), 90)];
    DayUnlock unlock([DateTime? from]) =>
        DayUnlock(id: 'u', childId: child, day: at(5, 0), from: from);
    final s = state(usage, unlocks: [unlock(at(5, 11))]);
    expect(check(s, at(5, 12)).reason, Reason.dayUnlocked);
    expect(overrun(s), min(8));
    expect(carried(s), min(8));
    // Lifted by an older version: no time known, the whole day.
    expect(overrun(state(usage, unlocks: [unlock()])), Duration.zero);
  });

  test('two lifts in a day, one within a use that goes on', () {
    final s = state(
      [play(at(5, 9), 90), play(at(5, 14), 20)],
      lifts: [
        lift(at(5, 10, 10), at(5, 10, 20)),
        lift(at(5, 14), at(5, 14, 15)),
      ],
    );
    // 50 over in all, 25 of them allowed.
    expect(overrun(s), min(25));
  });

  test('total screen time lifted only: games still overrun', () {
    final total = Rule(
      id: 'all',
      childId: child,
      dailyQuota: min(60),
      carryOver: const CarryOverPolicy.nextDay(),
    );
    final s = FamilyState(
      rules: [games, total],
      usage: [play(at(5, 9), 60), play(at(5, 11), 30)],
      pastLifts: [
        lift(at(5, 11), at(5, 11, 30), target: const AppTarget.all()),
      ],
    );
    expect(overrun(s, total), Duration.zero);
    expect(overrun(s), min(30));
  });

  test('a lift does not count towards a firm limit, an overrun does', () {
    final rule = Rule(
      id: 'games',
      childId: child,
      appTarget: const AppTarget.group('games'),
      dailyQuota: min(60),
      grace: GracePolicy(
        length: min(10),
        hardening: HardeningPolicy(threshold: min(5), days: 1, window: 7),
      ),
    );
    int count(int first) => engine.hardeningCount(
      state(
        [play(at(5, 9), first), play(at(5, 11), 30)],
        lifts: [lift(at(5, 11), at(5, 11, 30))],
        rule: rule,
      ),
      rule,
      childId: child,
      now: at(6, 9),
    );
    expect(count(60), 0);
    expect(count(68), 1);
  });

  test('saved time used while lifted until midnight is kept', () {
    final rule = Rule(
      id: 'games',
      childId: child,
      appTarget: const AppTarget.group('games'),
      dailyQuota: min(60),
      rollover: const RolloverPolicy(days: 1),
      carryOver: const CarryOverPolicy.nextDay(),
    );
    DayLedger day(int first, {required bool lifted}) => engine
        .dailyLedger(
          state(
            [play(at(5, 9), first), play(at(5, 14), 30)],
            unlocks: [
              if (lifted)
                DayUnlock(
                  id: 'u',
                  childId: child,
                  day: at(5, 0),
                  from: at(5, 14),
                ),
            ],
            rule: rule,
          ),
          rule,
          childId: child,
          now: at(5, 20),
        )
        .last;
    // 60 saved the day before.
    expect(day(80, lifted: false).savingsUsed, min(50));
    expect(day(80, lifted: true).savingsUsed, min(20));
    expect(day(80, lifted: true).overrun, Duration.zero);
    // 10 beyond the savings before the lift.
    expect(day(130, lifted: true).savingsUsed, min(60));
    expect(day(130, lifted: true).overrun, min(10));
  });

  test('extra time given after a lift, then overrun', () {
    final s = state(
      [play(at(5, 9), 60), play(at(5, 11), 30), play(at(5, 12), 20)],
      lifts: [lift(at(5, 11), at(5, 11, 30))],
      bonuses: [
        Bonus.forRule(
          id: 'b',
          childId: child,
          ruleId: 'games',
          amount: min(15),
          grantedAt: at(5, 12),
          validUntil: at(6, 0),
        ),
      ],
    );
    expect(check(s, at(5, 12)).remaining, min(15));
    expect(overrun(s), min(5));
  });

  test('a day before those simulated follows the same rule', () {
    // Spread over 2 days: the 5th weighs on the 7th.
    final rule = Rule(
      id: 'games',
      childId: child,
      appTarget: const AppTarget.group('games'),
      dailyQuota: min(60),
      carryOver: const CarryOverPolicy.spread(2),
    );
    final s = state(
      [play(at(5, 9), 70), play(at(5, 11), 30)],
      lifts: [lift(at(5, 11), at(5, 11, 30))],
      rule: rule,
    );
    expect(engine.carriedOver(s, rule, childId: child, day: at(7, 0)), min(5));
  });
}
