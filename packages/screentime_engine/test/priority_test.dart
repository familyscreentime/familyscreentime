import 'package:screentime_engine/screentime_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  group('Evaluation order', () {
    test('"Always allowed" apps pass even during a family block', () {
      final state = FamilyState(
        familyBlocks: [FamilyBlock(id: 'f', from: at(5, 8))],
      );
      expect(check(state, at(5, 10), app: 'sms').reason, Reason.alwaysAllowed);
      expect(check(state, at(5, 10), app: 'launcher').allowed, isTrue);
    });

    test('a family block blocks everything, then lifts at its end', () {
      final state = FamilyState(
        familyBlocks: [FamilyBlock(id: 'f', from: at(5, 8), until: at(5, 12))],
      );
      final during = check(state, at(5, 11));
      expect(during.allowed, isFalse);
      expect(during.reason, Reason.familyBlock);
      expect(during.until, at(5, 12));
      expect(check(state, at(5, 12)).reason, Reason.noRule);
    });

    test('an open-ended family block announces no end', () {
      final state = FamilyState(
        familyBlocks: [FamilyBlock(id: 'f', from: at(5, 8))],
      );
      expect(check(state, at(5, 11)).until, isNull);
    });

    test('a temporary block can target a device group', () {
      final state = FamilyState(
        temporaryBlocks: [
          TemporaryBlock(
            id: 'b',
            childId: child,
            deviceTarget: const DeviceTarget.group('tablets'),
            from: at(5, 9),
            until: at(5, 11),
          ),
        ],
      );
      final onTablet = check(state, at(5, 10), device: tablet);
      expect(onTablet.reason, Reason.temporaryBlock);
      expect(onTablet.until, at(5, 11));
      expect(check(state, at(5, 10), device: phone).allowed, isTrue);
    });

    test('another child\'s block does not apply', () {
      final state = FamilyState(
        temporaryBlocks: [
          TemporaryBlock(id: 'b', childId: 'leo', from: at(5, 9)),
        ],
      );
      expect(check(state, at(5, 10)).allowed, isTrue);
    });

    test('a day unlock suspends schedules and quotas', () {
      final state = FamilyState(
        rules: [
          Rule(
            id: 'r',
            childId: child,
            schedule: WeeklySchedule.everyDay([TimeRange.hm(8, 0, 20, 0)]),
            dailyQuota: min(60),
          ),
        ],
        usage: [use(tablet, 'minecraft', at(5, 9), 120)],
        dayUnlocks: [DayUnlock(id: 'u', childId: child, day: at(5, 0))],
      );
      final d = check(state, at(5, 22));
      expect(d.allowed, isTrue);
      expect(d.reason, Reason.dayUnlocked);
      expect(d.until, at(6, 0));
      // The next day, the rules are back.
      expect(check(state, at(6, 22)).reason, Reason.outsideSchedule);
    });

    test('total screen time unlocked: groups keep their limits', () {
      final state = FamilyState(
        rules: [
          Rule(
            id: 'total',
            childId: child,
            schedule: WeeklySchedule.everyDay([TimeRange.hm(8, 0, 20, 0)]),
            dailyQuota: min(60),
          ),
          Rule(
            id: 'games',
            childId: child,
            appTarget: const AppTarget.group('games'),
            dailyQuota: min(30),
          ),
          Rule(
            id: 'video',
            childId: child,
            appTarget: const AppTarget.group('video'),
            schedule: WeeklySchedule.everyDay([TimeRange.hm(8, 0, 20, 0)]),
          ),
        ],
        usage: [
          use(tablet, 'minecraft', at(5, 9), 20),
          use(tablet, 'paint', at(5, 10), 70),
        ],
        dayUnlocks: [
          DayUnlock(
            id: 'u',
            childId: child,
            day: at(5, 0),
            appTarget: const AppTarget.all(),
          ),
        ],
      );
      // Only total screen time limits it: open until midnight.
      final paint = check(state, at(5, 22), app: 'paint');
      expect(paint.reason, Reason.dayUnlocked);
      expect(paint.until, at(6, 0));
      // The games: what their own limit leaves, then nothing.
      final games = check(state, at(5, 22));
      expect(games.reason, Reason.withinLimits);
      expect(games.remaining, min(10));
      expect(games.ruleId, 'games');
      final played = state.copyWith(
        usage: [...state.usage, use(tablet, 'roblox', at(5, 21), 10)],
      );
      expect(check(played, at(5, 22)).reason, Reason.quotaExhausted);
      // The videos: outside their own hours.
      final video = check(state, at(5, 22), app: 'youtube');
      expect(video.reason, Reason.outsideSchedule);
      expect(video.ruleId, 'video');
      // The next day, total screen time is limited again.
      expect(
        check(state, at(6, 22), app: 'paint').reason,
        Reason.outsideSchedule,
      );
    });

    test('total screen time unlocked: only its own overrun is forgiven', () {
      const total = Rule(
        id: 'total',
        childId: child,
        dailyQuota: Duration(minutes: 30),
      );
      const games = Rule(
        id: 'games',
        childId: child,
        appTarget: AppTarget.group('games'),
        dailyQuota: Duration(minutes: 30),
      );
      final state = FamilyState(
        rules: const [total, games],
        usage: [use(tablet, 'minecraft', at(5, 9), 45)],
        dayUnlocks: [
          DayUnlock(
            id: 'u',
            childId: child,
            day: at(5, 0),
            appTarget: const AppTarget.all(),
          ),
        ],
      );
      Duration overrun(Rule r) => RuleEngine(
        config,
      ).dailyOverrun(state, r, childId: child, day: at(5, 0));
      expect(overrun(total), Duration.zero);
      expect(overrun(games), min(15));
    });

    test('a temporary block wins over a day unlock', () {
      final state = FamilyState(
        dayUnlocks: [DayUnlock(id: 'u', childId: child, day: at(5, 0))],
        temporaryBlocks: [
          TemporaryBlock(id: 'b', childId: child, from: at(5, 9)),
        ],
      );
      expect(check(state, at(5, 10)).reason, Reason.temporaryBlock);
    });

    test('with no applicable rule, use is unrestricted', () {
      final state = FamilyState(
        rules: [
          Rule(
            id: 'video',
            childId: child,
            appTarget: const AppTarget.group('video'),
            dailyQuota: min(30),
          ),
        ],
      );
      final d = check(state, at(5, 10), app: 'minecraft');
      expect(d.reason, Reason.noRule);
      expect(d.remaining, isNull);
    });
  });
}
