import 'dart:io';

import 'package:family_screen_time/src/children_glance.dart';
import 'package:family_screen_time/src/controller.dart';
import 'package:family_screen_time/src/store.dart';
import 'package:family_screen_time/src/ui/parent_device_home.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screentime_engine/screentime_engine.dart';

void main() {
  // Wednesday 28 October 2026.
  DateTime at(int hour, [int minute = 0]) =>
      DateTime(2026, 10, 28, hour, minute);

  /// Screen time from 7 to 8 and from 18 to 20, one hour a day.
  final hours = Rule(
    id: 'hours',
    childId: 'emma',
    schedule: WeeklySchedule({
      for (var d = 1; d <= 7; d++)
        d: const [TimeRange.hm(7, 0, 8, 0), TimeRange.hm(18, 0, 20, 0)],
    }),
    dailyQuota: const Duration(hours: 1),
  );

  FamilyData family({List<TemporaryBlock> blocks = const []}) => FamilyData(
    children: const [Child(id: 'emma', name: 'Emma')],
    state: FamilyState(rules: [hours], temporaryBlocks: blocks),
  );

  var ids = 0;
  String newId() => 'id${ids++}';

  UnlockPlan plan(FamilyData f, DateTime now, {List<UsageSegment>? usage}) =>
      planUnlock(
        f,
        usage ?? const [],
        'emma',
        const {'tablet'},
        now,
        openable: [
          for (final r in f.state.rules)
            if (_nextRangeEnd(r, now) case final end?) (r, end),
        ],
        newId: newId,
      );

  bool locked(FamilyData f, DateTime now, [List<UsageSegment>? usage]) =>
      childLocked(f, usage ?? const [], 'emma', const {'tablet'}, now);

  test('outside the hours: locked; opened until the end of the next range', () {
    final f = family();
    expect(locked(f, at(12)), isTrue);
    expect(locked(f, at(18, 30)), isFalse);
    final p = plan(f, at(12));
    expect(p.until, at(20));
    expect(locked(p.family, at(12)), isFalse);
    expect(p.family.state.dayUnlocks, isEmpty);
    expect(p.family.state.hoursUnlocks.single.until, at(20));
  });

  test('no range left today: unlocked until midnight', () {
    final p = plan(family(), at(21));
    expect(p.until, DateTime(2026, 10, 29));
    expect(p.family.state.hoursUnlocks, isEmpty);
    expect(locked(p.family, at(21)), isFalse);
  });

  test('time used up: opening the hours is not enough, so until midnight', () {
    final used = [
      UsageSegment.device(
        childId: 'emma',
        deviceId: 'tablet',
        appId: 'game',
        start: at(7),
        end: at(8),
      ),
    ];
    final p = plan(family(), at(12), usage: used);
    expect(p.until, DateTime(2026, 10, 29));
    expect(p.family.state.dayUnlocks, hasLength(1));
    expect(locked(p.family, at(12), used), isFalse);
  });

  test('a block is lifted first; nothing more within the hours', () {
    final f = family(
      blocks: [
        TemporaryBlock(id: 'b', childId: 'emma', from: at(18), message: 'Zut'),
      ],
    );
    expect(locked(f, at(18, 30)), isTrue);
    final p = plan(f, at(18, 30));
    expect(p.until, isNull);
    expect(p.family.state.temporaryBlocks.single.until, at(18, 30));
    expect(p.family.state.dayUnlocks, isEmpty);
    expect(p.family.state.hoursUnlocks, isEmpty);
  });

  group('only total screen time is unlocked', () {
    final everyDay = WeeklySchedule({
      for (var d = 1; d <= 7; d++) d: const [TimeRange.hm(18, 0, 19, 0)],
    });
    FamilyData withGames({List<TemporaryBlock> blocks = const []}) {
      final f = family(blocks: blocks);
      return f.copyWith(
        config: const FamilyConfig(
          appGroups: {
            'games': {'minecraft'},
          },
        ),
        state: f.state.copyWith(
          rules: [
            hours,
            Rule(
              id: 'g',
              childId: 'emma',
              appTarget: const AppTarget.group('games'),
              schedule: everyDay,
            ),
          ],
        ),
      );
    }

    Decision games(FamilyData f, DateTime now) => RuleEngine(f.config).evaluate(
      f.state,
      childId: 'emma',
      deviceId: 'tablet',
      appId: 'minecraft',
      now: now,
    );

    test('hours opened early: not those of the games', () {
      final p = plan(withGames(), at(12));
      expect(p.until, at(20));
      expect(p.family.state.hoursUnlocks.single.ruleId, 'hours');
      expect(locked(p.family, at(12)), isFalse);
      expect(games(p.family, at(12)).ruleId, 'g');
    });

    test('no range left today: the games stay closed', () {
      final p = plan(withGames(), at(21));
      expect(p.until, DateTime(2026, 10, 29));
      expect(p.family.state.dayUnlocks.single.appTarget, const AppTarget.all());
      expect(locked(p.family, at(21)), isFalse);
      expect(games(p.family, at(21)).reason, Reason.outsideSchedule);
    });

    test('a block on the games stays', () {
      final p = plan(
        withGames(
          blocks: [
            TemporaryBlock(
              id: 'b',
              childId: 'emma',
              appTarget: const AppTarget.group('games'),
              from: at(17),
            ),
            TemporaryBlock(id: 'c', childId: 'emma', from: at(17)),
          ],
        ),
        at(18, 30),
      );
      expect(p.until, isNull);
      expect(locked(p.family, at(18, 30)), isFalse);
      expect(games(p.family, at(18, 30)).reason, Reason.temporaryBlock);
    });
  });

  test('time today: in total and for each group with a time limit', () {
    final family = FamilyData(
      children: const [Child(id: 'emma', name: 'Emma')],
      config: const FamilyConfig(
        appGroups: {
          'games': {'minecraft'},
          'video': {'youtube'},
          'art': {'paint'},
        },
      ),
      groupNames: const {'games': 'Jeux', 'video': 'Vidéo', 'art': 'Dessin'},
      state: const FamilyState(
        rules: [
          Rule(id: 'all', childId: 'emma', dailyQuota: Duration(hours: 1)),
          Rule(
            id: 'g',
            childId: 'emma',
            appTarget: AppTarget.group('games'),
            dailyQuota: Duration(minutes: 20),
          ),
          Rule(
            id: 'v',
            childId: 'emma',
            appTarget: AppTarget.group('video'),
            dailyQuota: Duration(minutes: 30),
          ),
          // Turned off: not shown.
          Rule(
            id: 'a',
            childId: 'emma',
            appTarget: AppTarget.group('art'),
            dailyQuota: Duration(minutes: 1),
            enabled: false,
          ),
        ],
      ),
    );
    UsageSegment use(String app, int hour, int minutes) => UsageSegment.device(
      childId: 'emma',
      deviceId: 'tablet',
      appId: app,
      start: at(hour),
      end: at(hour).add(Duration(minutes: minutes)),
    );
    final t = childTimes(
      family,
      [use('minecraft', 9, 25), use('youtube', 10, 10), use('paint', 11, 5)],
      'emma',
      at(12),
      inForce: (_) => true,
    );
    expect(t.total.used, const Duration(minutes: 40));
    expect(t.total.over, isFalse);
    expect(t.groups.keys, ['games', 'video']);
    expect(t.groups['games']!.used, const Duration(minutes: 25));
    expect(t.groups['games']!.over, isTrue);
    expect(t.groups['video']!.over, isFalse);
    // A limit not in force (another period) neither shows nor turns red.
    final off = childTimes(
      family,
      [use('minecraft', 9, 25)],
      'emma',
      at(12),
      inForce: (r) => r.id != 'g',
    );
    expect(off.groups.keys, ['video']);
  });

  group('home of a parent\'s device', () {
    late Directory dir;
    late AppController c;

    setUp(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('org.familyscreentime/platform'),
            (_) async => null,
          );
      dir = Directory.systemTemp.createTempSync('fst-glance');
      c = AppController(
        LocalStore(dir),
        const AppSettings(
          deviceId: 'papa',
          language: 'fr',
          setupDone: true,
          parentDevice: true,
        ),
        FamilyData(
          children: const [
            Child(id: 'lucas', name: 'Lucas'),
            Child(id: 'emma', name: 'Emma'),
          ],
          config: const FamilyConfig(
            appGroups: {
              'games': {'minecraft'},
            },
          ),
          groupNames: const {'games': 'Jeux'},
          groupOwners: const {'games': 'lucas'},
          state: FamilyState(
            rules: const [
              Rule(
                id: 'g',
                childId: 'lucas',
                appTarget: AppTarget.group('games'),
                dailyQuota: Duration(minutes: 30),
              ),
            ],
            temporaryBlocks: [
              // Until lifted: locked whatever the time of the test.
              TemporaryBlock(
                id: 'b',
                childId: 'emma',
                from: DateTime.now().subtract(const Duration(hours: 1)),
              ),
            ],
          ),
        ),
      );
      c.enterParentMode();
    });

    tearDown(() {
      c.dispose();
      dir.deleteSync(recursive: true);
    });

    /// Lets the reads from disk go through: each needs a real moment and
    /// a frame.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 150; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
      }
    }

    testWidgets('each child with their state and the actions that fit', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: ParentDeviceHome(controller: c)),
      );
      await settle(tester);
      // By name.
      expect(
        tester.getTopLeft(find.text('Emma')).dy,
        lessThan(tester.getTopLeft(find.text('Lucas')).dy),
      );
      // Each child's time today, beside the name.
      expect(find.text('0 min'), findsNWidgets(2));
      // A limited group not used today is left out.
      expect(find.textContaining('Jeux', findRichText: true), findsNothing);
      // Extra time for everyone; the padlock says the state by the action.
      expect(find.byTooltip('Donner du temps en plus'), findsNWidgets(2));
      expect(find.byTooltip('Déverrouiller'), findsOneWidget);
      expect(find.byTooltip('Bloquer maintenant'), findsOneWidget);
      // The arrows line up on the right, whatever the name's length.
      final arrows = find.byIcon(Icons.chevron_right);
      expect(
        tester.getTopRight(arrows.at(0)).dx,
        tester.getTopRight(arrows.at(1)).dx,
      );
      // Not everyone is locked.
      expect(find.text('Tout verrouiller'), findsOneWidget);

      await tester.tap(find.byTooltip('Déverrouiller'));
      // Written to disk first: a slow machine needs longer.
      await settle(tester);
      for (
        var i = 0;
        i < 20 && find.byTooltip('Bloquer maintenant').evaluate().length < 2;
        i++
      ) {
        await settle(tester);
      }
      expect(c.activeBlocks(DateTime.now(), forChild: 'emma'), isEmpty);
      expect(
        find.text('Emma peut à nouveau utiliser ses appareils.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Bloquer maintenant'), findsNWidgets(2));
    });

    testWidgets('everyone blocked at once, with a message kept for later', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: ParentDeviceHome(controller: c)),
      );
      await settle(tester);
      await tester.tap(find.text('Tout verrouiller'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'À table !');
      await tester.tap(find.text('Jusqu\'à nouvel ordre'));
      await tester.tap(find.text('Bloquer'));
      await settle(tester);
      final now = DateTime.now();
      for (final id in ['emma', 'lucas']) {
        expect(
          c.activeBlocks(now, forChild: id).map((b) => b.message),
          contains('À table !'),
        );
      }
      expect(c.settings.blockMessages, ['À table !']);
      expect(find.text('Tout déverrouiller'), findsOneWidget);
    });
  });
}

/// End of [r]'s next range today, when outside its hours (as the
/// controller's own).
DateTime? _nextRangeEnd(Rule r, DateTime now) {
  final schedule = r.schedule;
  if (schedule == null || schedule.allows(now)) return null;
  final start = schedule.nextStart(now);
  if (start == null || !sameDay(start, now)) return null;
  final length = schedule.untilEnd(start);
  return length == null ? null : start.add(length);
}
