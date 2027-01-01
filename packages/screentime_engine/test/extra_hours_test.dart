import 'package:screentime_engine/screentime_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  WeeklySchedule daily(int from, int to) =>
      WeeklySchedule.everyDay([TimeRange.hm(from, 0, to, 0)]);

  // Everything from 8:00 to 20:00.
  final general = Rule(id: 'all', childId: child, schedule: daily(8, 20));
  Rule extra(
    AppTarget target, {
    WeeklySchedule? hours,
    WeeklySchedule? schedule,
    Duration? quota,
    DeviceTarget devices = const DeviceTarget.all(),
    bool setByChild = false,
    bool enabled = true,
  }) => Rule(
    id: 'extra',
    childId: child,
    appTarget: target,
    deviceTarget: devices,
    extraHours: hours ?? daily(20, 21),
    schedule: schedule,
    dailyQuota: quota,
    setByChild: setByChild,
    enabled: enabled,
  );
  Rule onTop(
    AppTarget target, {
    WeeklySchedule? hours,
    Duration? quota,
    BreakPolicy? breaks,
  }) => Rule(
    id: 'extra',
    childId: child,
    appTarget: target,
    extraHours: hours ?? daily(20, 21),
    extraTime: true,
    dailyQuota: quota,
    breakPolicy: breaks,
  );
  const app = AppTarget.app('minecraft');
  const games = AppTarget.group('games');

  group('Added hours', () {
    test('keep an app open after the general hours, not for good', () {
      final state = FamilyState(rules: [general, extra(app)]);
      expect(check(state, at(5, 19)).allowed, isTrue);
      expect(check(state, at(5, 20, 30)).allowed, isTrue);
      final late = check(state, at(5, 21));
      expect(late.allowed, isFalse);
      expect(late.reason, Reason.outsideSchedule);
      expect(late.until, at(6, 8));
      // The other apps stop at 20:00.
      expect(check(state, at(5, 20, 30), app: 'roblox').allowed, isFalse);
    });

    test('never take hours away', () {
      final state = FamilyState(rules: [general, extra(app)]);
      expect(check(state, at(5, 8)).allowed, isTrue);
      expect(check(FamilyState(rules: [extra(app)]), at(5, 12)).allowed, true);
    });

    test('the countdown runs to the end of the added hours', () {
      final state = FamilyState(rules: [general, extra(app)]);
      final d = check(state, at(5, 19, 30));
      expect(d.remaining, min(90));
      expect(d.limiter, Limiter.schedule);
      expect(d.ruleId, 'extra');
      expect(check(state, at(5, 19, 30), app: 'roblox').remaining, min(30));
    });

    test('added hours apart from the others: closed in between', () {
      final state = FamilyState(
        rules: [
          general,
          extra(app, hours: daily(21, 22)),
        ],
      );
      expect(check(state, at(5, 19, 30)).remaining, min(30));
      final between = check(state, at(5, 20, 30));
      expect(between.allowed, isFalse);
      expect(between.until, at(5, 21));
      expect(check(state, at(5, 21, 15)).remaining, min(45));
    });

    test('a group extends the general hours, not an app\'s own', () {
      final state = FamilyState(
        rules: [
          general,
          extra(games),
          Rule(
            id: 'roblox',
            childId: child,
            appTarget: const AppTarget.app('roblox'),
            schedule: daily(8, 18),
          ),
        ],
      );
      expect(check(state, at(5, 20, 30)).allowed, isTrue);
      expect(check(state, at(5, 20, 30), app: 'roblox').allowed, isFalse);
      expect(check(state, at(5, 20, 30), app: 'youtube').allowed, isFalse);
    });

    test('an app extends its group\'s hours; another group does not', () {
      final games18 = Rule(
        id: 'games',
        childId: child,
        appTarget: games,
        schedule: daily(8, 18),
      );
      final byApp = FamilyState(rules: [general, games18, extra(app)]);
      expect(check(byApp, at(5, 20, 30)).allowed, isTrue);
      expect(check(byApp, at(5, 19)).allowed, isFalse);
      final byGroup = FamilyState(
        rules: [general, games18, extra(const AppTarget.group('creative'))],
      );
      expect(check(byGroup, at(5, 20, 30)).allowed, isFalse);
    });

    test('hours of its own and added hours in one rule', () {
      final state = FamilyState(
        rules: [
          general,
          extra(app, schedule: daily(17, 20)),
        ],
      );
      expect(check(state, at(5, 12)).allowed, isFalse);
      expect(check(state, at(5, 18)).allowed, isTrue);
      expect(check(state, at(5, 20, 30)).allowed, isTrue);
    });

    test('the time limits still apply, and the time counts', () {
      final state = FamilyState(
        rules: [
          Rule(
            id: 'all',
            childId: child,
            schedule: daily(8, 20),
            dailyQuota: min(60),
          ),
          extra(app),
        ],
        usage: [use(tablet, 'minecraft', at(5, 19, 30), 60)],
      );
      expect(check(state, at(5, 20, 15)).remaining, min(15));
      final d = check(state, at(5, 20, 30));
      expect(d.allowed, isFalse);
      expect(d.reason, Reason.quotaExhausted);
    });

    test('blocks still apply', () {
      final state = FamilyState(
        rules: [general, extra(app)],
        temporaryBlocks: [
          TemporaryBlock(id: 'b', childId: child, from: at(5, 20)),
        ],
      );
      expect(check(state, at(5, 20, 30)).reason, Reason.temporaryBlock);
    });

    test('only on the rule\'s devices, when it is on, from the parent', () {
      Decision after(Rule r) =>
          check(FamilyState(rules: [general, r]), at(5, 20, 30));
      expect(
        after(extra(app, devices: const DeviceTarget.device(phone))).allowed,
        isFalse,
      );
      expect(after(extra(app, enabled: false)).allowed, isFalse);
      expect(after(extra(app, setByChild: true)).allowed, isFalse);
    });

    test('hours all day round never end the search', () {
      final state = FamilyState(
        rules: [
          general,
          extra(app, hours: daily(0, 24)),
        ],
      );
      expect(check(state, at(5, 23)).allowed, isTrue);
    });

    test('one with time on top: said in JSON, absent otherwise', () {
      expect(ruleToJson(extra(app)).containsKey('extraTime'), isFalse);
      final r = onTop(app);
      expect(ruleFromJson(ruleToJson(r)).extraTime, isTrue);
      expect(r.withEnabled(false).extraTime, isTrue);
      expect(r.withHistory(const []).extraTime, isTrue);
    });

    test('kept in JSON, and in copies of the rule', () {
      final r = extra(app);
      final copy = ruleFromJson(ruleToJson(r));
      expect(copy.extraHours!.allows(at(5, 20, 30)), isTrue);
      expect(copy.extraHours!.allows(at(5, 21, 30)), isFalse);
      // Not taken for the only hours allowed.
      expect(copy.schedule, isNull);
      expect(r.withEnabled(false).extraHours, isNotNull);
      expect(r.withHistory(const []).extraHours, isNotNull);
      expect(ruleToJson(general).containsKey('extraHours'), isFalse);
    });
  });

  group('Added hours on top of the time', () {
    final hour = Rule(
      id: 'all',
      childId: child,
      schedule: daily(8, 20),
      dailyQuota: min(60),
    );
    final engine = RuleEngine(config);

    /// [state] with [usage] recorded as the devices do.
    FamilyState recorded(List<Rule> rules, List<UsageSegment> usage) {
      final state = FamilyState(rules: rules);
      return state.copyWith(
        usage: [for (final u in usage) ...engine.markOnTop(state, u)],
      );
    }

    test('open even with the day\'s time used up, until their end', () {
      final state = recorded(
        [hour, onTop(app)],
        [use(tablet, 'roblox', at(5, 17), 60)],
      );
      expect(check(state, at(5, 19)).reason, Reason.quotaExhausted);
      final d = check(state, at(5, 20, 20));
      expect(d.allowed, isTrue);
      expect(d.remaining, min(40));
      expect(d.limiter, Limiter.schedule);
      expect(d.ruleId, 'extra');
      expect(check(state, at(5, 21)).allowed, isFalse);
      expect(check(state, at(5, 20, 20), app: 'roblox').allowed, isFalse);
    });

    test('the time used then is not taken from the day\'s', () {
      final state = recorded(
        [hour, onTop(app, hours: daily(18, 19))],
        [use(tablet, 'minecraft', at(5, 17, 40), 60)],
      );
      expect(state.usage, hasLength(2));
      expect(state.usage.first.onTopFor, isNull);
      expect(state.usage.first.length, min(20));
      expect(state.usage.last.onTopFor, TargetKind.single);
      // 20 min used before 18:00: 40 left, which wait until 19:00.
      final during = check(state, at(5, 18, 40));
      expect(during.remaining, min(20 + 40));
      expect(during.limiter, Limiter.quota);
      expect(check(state, at(5, 18, 40), app: 'roblox').remaining, min(40));
      expect(check(state, at(5, 19)).remaining, min(40));
      expect(
        engine.dailyOverrun(state, hour, childId: child, day: at(5, 0)),
        Duration.zero,
      );
    });

    test('changing the rule later does not change the time counted', () {
      final state = recorded(
        [hour, onTop(app)],
        [
          use(tablet, 'roblox', at(5, 18), 60),
          use(tablet, 'minecraft', at(5, 20), 60),
        ],
      );
      final gone = state.copyWith(rules: [hour]);
      expect(
        engine.dailyOverrun(gone, hour, childId: child, day: at(5, 0)),
        Duration.zero,
      );
      // And a rule made since frees nothing already used.
      final late = FamilyState(
        rules: [hour, onTop(app)],
        usage: [use(tablet, 'minecraft', at(5, 20), 90)],
      );
      expect(
        engine.dailyOverrun(late, hour, childId: child, day: at(5, 0)),
        min(30),
      );
    });

    test('the limits of the rule itself still apply', () {
      final state = recorded(
        [hour, onTop(app, quota: min(30))],
        [use(tablet, 'minecraft', at(5, 20), 30)],
      );
      final d = check(state, at(5, 20, 30));
      expect(d.reason, Reason.quotaExhausted);
      expect(d.ruleId, 'extra');
    });

    test('for a group: on top of the total, not of an app\'s own limit', () {
      final state = recorded(
        [
          hour,
          onTop(games),
          Rule(
            id: 'roblox',
            childId: child,
            appTarget: const AppTarget.app('roblox'),
            dailyQuota: min(10),
          ),
        ],
        [use(tablet, 'roblox', at(5, 20), 10)],
      );
      expect(state.usage.single.onTopFor, TargetKind.group);
      expect(check(state, at(5, 20, 10)).allowed, isTrue);
      final roblox = check(state, at(5, 20, 10), app: 'roblox');
      expect(roblox.reason, Reason.quotaExhausted);
      expect(roblox.ruleId, 'roblox');
    });

    test('that time is no rest: breaks still come', () {
      final state = recorded(
        [
          Rule(
            id: 'all',
            childId: child,
            schedule: daily(8, 20),
            breakPolicy: BreakPolicy(after: min(30), length: min(10)),
          ),
          onTop(app),
        ],
        [use(tablet, 'minecraft', at(5, 20), 30)],
      );
      expect(check(state, at(5, 20, 30)).reason, Reason.mandatoryBreak);
    });

    test('use across several days is cut at each range, nothing lost', () {
      final state = FamilyState(rules: [hour, onTop(app)]);
      final long = use(tablet, 'minecraft', at(5, 19), 26 * 60);
      final pieces = engine.markOnTop(state, long);
      expect(
        [for (final p in pieces) p.onTopFor != null],
        [false, true, false, true],
      );
      expect(pieces.first.start, long.start);
      expect(pieces.last.end, long.end);
      for (var i = 1; i < pieces.length; i++) {
        expect(pieces[i].start, pieces[i - 1].end);
      }
      expect(engine.markOnTop(state, pieces[1]).single, same(pieces[1]));
    });

    test('the mark is kept in JSON', () {
      final u = recorded(
        [hour, onTop(app)],
        [use(tablet, 'minecraft', at(5, 20), 10)],
      ).usage.single;
      expect(usageSegmentFromJson(usageSegmentToJson(u)).onTopFor, u.onTopFor);
      final plain = use(tablet, 'minecraft', at(5, 10), 10);
      expect(usageSegmentToJson(plain).containsKey('onTopFor'), isFalse);
    });
  });
}
