import 'dart:io';

import 'package:family_screen_time/src/monitor.dart';
import 'package:family_screen_time/src/store.dart';
import 'package:family_screen_time/src/sync/family_sync.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screentime_engine/screentime_engine.dart';
import 'package:screentime_sync/screentime_sync.dart' show MemoryLanDirectory;

/// Drives the monitor through a fake Android side.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.familyscreentime/monitor');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory dir;
  late LocalStore store;
  late List<MethodCall> calls;
  late Monitor monitor;

  Future<void> send(String method, Object? args) =>
      messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

  /// Records [minutes] of Minecraft, right after the previous call's,
  /// starting 45 minutes ago.
  var cursor = DateTime.now();
  Future<void> use(int minutes) async {
    final end = cursor.add(Duration(minutes: minutes));
    await store.appendUsage(
      UsageSegment.device(
        childId: 'emma',
        deviceId: 'tablet',
        appId: 'minecraft',
        start: cursor,
        end: end,
      ),
    );
    cursor = end;
  }

  setUp(() async {
    cursor = DateTime.now().subtract(const Duration(minutes: 45));
    dir = await Directory.systemTemp.createTemp('fst');
    store = LocalStore(dir);
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'state') return {'foreground': null, 'screenOn': true};
      return null;
    });
    await store.saveSettings(
      const AppSettings(
        deviceId: 'tablet',
        language: 'fr',
        setupDone: true,
        childId: 'emma',
      ),
    );
    await store.saveFamily(
      FamilyData(
        children: const [Child(id: 'emma', name: 'Emma')],
        config: const FamilyConfig(
          appGroups: {
            'games': {'minecraft'},
          },
          neverBlocked: {'launcher'},
        ),
        state: FamilyState(
          rules: [
            Rule(
              id: 'r',
              childId: 'emma',
              appTarget: const AppTarget.group('games'),
              // Never allowed: the test does not depend on the time of day.
              schedule: WeeklySchedule(const {}),
            ),
          ],
        ),
        groupNames: const {'games': 'Jeux'},
      ),
    );
    monitor = Monitor(
      store,
      lanDirectory: () => MemoryLanDirectory.network(1).single,
    );
    await monitor.start();
  });

  tearDown(() async {
    monitor.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await dir.delete(recursive: true);
  });

  test(
    'use while the monitor was stopped comes from Android\'s history',
    () async {
      // The monitor ran until 20 minutes ago, then Android stopped it while
      // a game was in front.
      final stopped = DateTime.now().subtract(const Duration(minutes: 20));
      await store.appendUsage(
        UsageSegment.device(
          childId: 'emma',
          deviceId: 'tablet',
          appId: 'minecraft',
          start: stopped.subtract(const Duration(minutes: 5)),
          end: stopped,
        ),
      );
      Map<Object?, Object?>? asked;
      const platform = MethodChannel('org.familyscreentime/platform');
      messenger.setMockMethodCallHandler(platform, (call) async {
        if (call.method != 'usageHistory') return null;
        asked = call.arguments as Map<Object?, Object?>;
        return [
          {
            'package': 'minecraft',
            'start': stopped
                .subtract(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
            'end': DateTime.now().millisecondsSinceEpoch,
          },
        ];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
      final other = Monitor(store);
      await other.start();
      expect(asked?['closeOpen'], isTrue);
      expect(asked?['from'], stopped.millisecondsSinceEpoch);
      final usage = await store.loadUsage(
        since: DateTime.now().subtract(const Duration(days: 1)),
      );
      final total = usage
          .where((u) => u.deviceId == 'tablet')
          .fold(Duration.zero, (t, u) => t + u.end.difference(u.start));
      // 5 minutes recorded, 20 filled in, nothing twice.
      expect(total.inMinutes, inInclusiveRange(24, 25));
      other.dispose();
    },
  );

  test('on a parent\'s device, the monitor stops at once', () async {
    await store.saveSettings(
      const AppSettings(
        deviceId: 'papa',
        language: 'fr',
        setupDone: true,
        parentDevice: true,
      ),
    );
    calls.clear();
    final other = Monitor(store);
    await other.start();
    expect(calls.map((c) => c.method), ['unwanted']);
    other.dispose();
  });

  test('a phone call\'s screen is never closed, whatever the maker', () async {
    // Out of time on every app.
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        state: family.state.copyWith(
          rules: [
            ...family.state.rules,
            Rule(
              id: 'all',
              childId: 'emma',
              schedule: WeeklySchedule(const {}),
            ),
          ],
        ),
      ),
    );
    const platform = MethodChannel('org.familyscreentime/platform');
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method != 'systemPackages') return null;
      return {
        'self': 'org.familyscreentime',
        'launchers': ['launcher'],
        'callScreens': ['com.samsung.android.incallui'],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    monitor.dispose();
    calls.clear();
    monitor = Monitor(store);
    await monitor.start();
    await send('foreground', {'package': 'com.samsung.android.incallui'});
    expect(calls.where((c) => c.method == 'block'), isEmpty);
    // Any other app is closed.
    await send('foreground', {'package': 'youtube'});
    expect(calls.where((c) => c.method == 'block'), hasLength(1));
  });

  test('opening a blocked app shows the block screen', () async {
    await send('foreground', {'package': 'minecraft'});
    final block = calls.where((c) => c.method == 'block').toList();
    expect(block, hasLength(1));
    final args = block.single.arguments as Map<Object?, Object?>;
    expect(args['message'], contains('horaires'));
  });

  test('the block screen goes once the app may open again', () async {
    await send('foreground', {'package': 'minecraft'});
    expect(calls.where((c) => c.method == 'block'), hasLength(1));
    // The block screen in front, or the home screen.
    await send('foreground', {'package': 'launcher'});
    expect(calls.where((c) => c.method == 'unblock'), isEmpty);
    // Its hours begin (here: the rules go).
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(state: const FamilyState(rules: [])),
    );
    await send('reload', null);
    expect(calls.where((c) => c.method == 'unblock'), hasLength(1));
    // Said once.
    await send('reload', null);
    expect(calls.where((c) => c.method == 'unblock'), hasLength(1));
  });

  test('a blocked app beside the one in front is closed too', () async {
    await send('foreground', {'package': 'youtube'});
    expect(calls.where((c) => c.method == 'block'), isEmpty);
    // Split screen: Minecraft, never allowed, in the other half.
    await send('visible', {
      'packages': ['minecraft', 'youtube'],
    });
    final block = calls.where((c) => c.method == 'block').toList();
    expect(block, hasLength(1));
    expect((block.single.arguments as Map)['package'], 'minecraft');
    // Not again at once.
    await send('visible', {
      'packages': ['minecraft', 'youtube'],
    });
    expect(calls.where((c) => c.method == 'block'), hasLength(1));
  });

  test('an app beside the one in front is recorded too', () async {
    await send('foreground', {'package': 'youtube'});
    await send('visible', {
      'packages': ['notes', 'youtube'],
    });
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    // The other half comes in front: both still on screen.
    await send('foreground', {'package': 'notes'});
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send('screen', {'on': false});
    final today = await store.loadUsage(since: DateTime.now());
    final apps = [for (final u in today) u.appId];
    expect(apps.where((a) => a == 'youtube'), hasLength(2));
    expect(apps.where((a) => a == 'notes'), hasLength(2));
  });

  test('an app without rules gets the "no limit" countdown', () async {
    await send('foreground', {'package': 'youtube'});
    expect(calls.where((c) => c.method == 'block'), isEmpty);
    final last = calls.lastWhere((c) => c.method == 'countdown');
    expect(
      (last.arguments as Map<Object?, Object?>)['title'],
      'Pas de limite pour cette appli',
    );
  });

  test('screen off closes the current segment', () async {
    await send('foreground', {'package': 'youtube'});
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send('screen', {'on': false});
    final usage = await store.loadUsage(since: dayOf(DateTime.now()));
    expect(usage.single.appId, 'youtube');
    expect(await store.loadOpen(), isNull);
  });

  test('nothing is recorded while the screen is off', () async {
    await send('screen', {'on': false});
    // An alarm app getting ready during the night.
    await send('foreground', {'package': 'clock'});
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send('screen', {'on': true});
    await send('foreground', {'package': 'youtube'});
    final usage = await store.loadUsage(since: dayOf(DateTime.now()));
    expect(usage.where((u) => u.appId == 'clock'), isEmpty);
  });

  test('an app installed is shared with the family at once', () async {
    const platform = MethodChannel('org.familyscreentime/platform');
    var installed = [
      {'package': 'minecraft', 'label': 'Minecraft'},
    ];
    messenger.setMockMethodCallHandler(platform, (call) async {
      switch (call.method) {
        case 'launcherApps':
          return installed;
        case 'appInfo':
          final wanted = (call.arguments as Map)['packages'] as List;
          return {
            for (final a in installed)
              if (wanted.contains(a['package']))
                a['package']: {'label': a['label']},
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    final (ui, _) = await FamilySync.create(
      store: store,
      settings: await store.loadSettings(),
      family: await store.loadFamily(),
      parentCode: '123456',
      deviceName: 'Tablette',
    );
    await send('reload', null);
    expect(ui.sharedAppNames(), {'minecraft': 'Minecraft'});
    installed = [
      ...installed,
      {'package': 'roblox', 'label': 'Roblox'},
    ];
    await send('appsChanged', null);
    expect(ui.sharedAppNames(), {'minecraft': 'Minecraft', 'roblox': 'Roblox'});
  });

  test('with a family log, use goes into it, history once', () async {
    if (dayOf(DateTime.now()) != dayOf(cursor)) {
      return markTestSkipped('too close to midnight');
    }
    await use(10);
    final (ui, _) = await FamilySync.create(
      store: store,
      settings: await store.loadSettings(),
      family: await store.loadFamily(),
      parentCode: '123456',
      deviceName: 'Tablette',
    );
    await send('reload', null);
    await send('reload', null);
    final logged = await ui.readOthers();
    // The 10 minutes recorded before the family existed, once.
    expect(logged.map((e) => e.data['appId']), ['minecraft']);
    // Then use as it is recorded.
    await send('foreground', {'package': 'youtube'});
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send('screen', {'on': false});
    final live = await ui.readOthers();
    expect(live.single.data['appId'], 'youtube');
    expect(live.single.origin, 'tablet@emma#usage');
  });

  test('a reload picks up new rules', () async {
    await send('foreground', {'package': 'youtube'});
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        state: FamilyState(
          rules: [
            ...family.state.rules,
            Rule(
              id: 'all',
              childId: 'emma',
              schedule: WeeklySchedule(const {}),
            ),
          ],
        ),
      ),
    );
    await send('reload', null);
    expect(calls.where((c) => c.method == 'block'), hasLength(1));
  });

  test('the volume caps go to Android, once per change', () async {
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        children: const [Child(id: 'emma', name: 'Emma', volumeHeadphones: 60)],
      ),
    );
    await send('reload', null);
    final sent = calls.where((c) => c.method == 'volumeCap').toList();
    final args = sent.last.arguments as Map<Object?, Object?>;
    expect(args['headphones'], 60);
    expect(args['speaker'], isNull);
    expect(args['message'], 'Volume limité à {percent} %');
    await send('reload', null);
    expect(calls.where((c) => c.method == 'volumeCap'), hasLength(sent.length));
  });

  test('the floating countdown follows the child\'s choice', () async {
    final settings = await store.loadSettings();
    await store.saveSettings(settings.copyWith(overlay: 'disc'));
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        state: const FamilyState(
          rules: [
            Rule(
              id: 'r',
              childId: 'emma',
              appTarget: AppTarget.group('games'),
              dailyQuota: Duration(minutes: 60),
            ),
          ],
        ),
      ),
    );
    await send('reload', null);
    await send('foreground', {'package': 'minecraft'});
    final shown = calls.lastWhere((c) => c.method == 'overlay');
    final args = shown.arguments as Map<Object?, Object?>;
    expect(args['style'], 'disc');
    final endsAt = DateTime.fromMillisecondsSinceEpoch(args['endsAt'] as int);
    expect(
      endsAt.difference(DateTime.now()).inMinutes,
      inInclusiveRange(58, 60),
    );

    await send('foreground', {'package': 'youtube'});
    expect(
      calls.last.method == 'overlayHide' ||
          calls.any((c) => c.method == 'overlayHide'),
      isTrue,
    );

    await store.saveSettings(settings.copyWith(overlay: 'off'));
    await send('foreground', {'package': 'minecraft'});
    await send('reload', null);
    final overlays = calls.where((c) => c.method == 'overlay').length;
    await send('foreground', {'package': 'youtube'});
    await send('foreground', {'package': 'minecraft'});
    expect(calls.where((c) => c.method == 'overlay').length, overlays);
  });

  test('the countdown leaves out the limits the child chose', () async {
    final settings = await store.loadSettings();
    await store.saveSettings(
      settings.copyWith(overlay: 'digits', hiddenCountdowns: {'group:games'}),
    );
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        state: const FamilyState(
          rules: [
            Rule(
              id: 'r',
              childId: 'emma',
              appTarget: AppTarget.group('games'),
              dailyQuota: Duration(minutes: 60),
            ),
            Rule(id: 'all', childId: 'emma', dailyQuota: Duration(hours: 2)),
          ],
        ),
      ),
    );
    await send('reload', null);
    await send('foreground', {'package': 'minecraft'});
    int minutesShown() {
      final args =
          calls.lastWhere((c) => c.method == 'overlay').arguments
              as Map<Object?, Object?>;
      return DateTime.fromMillisecondsSinceEpoch(args['endsAt'] as int)
          .difference(DateTime.now())
          .inMinutes;
    }

    // Games left out: the total time, though the games end sooner.
    expect(minutesShown(), inInclusiveRange(118, 120));
    final countdown = calls.lastWhere((c) => c.method == 'countdown');
    expect(
      (countdown.arguments as Map<Object?, Object?>)['title'],
      contains('Jeux'),
    );

    // Everything left out: no floating countdown.
    await store.saveSettings(
      settings.copyWith(
        overlay: 'digits',
        hiddenCountdowns: {'group:games', 'all'},
      ),
    );
    await send('reload', null);
    expect(calls.last.method, 'overlayHide');
  });

  group('listen only', () {
    final today = DateTime.now();
    final tooEarly =
        today.difference(dayOf(today)) < const Duration(minutes: 20);

    Future<void> prepare(List<UsageSegment> usage) async {
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          config: family.config.copyWith(
            appGroups: {
              'music': {'spotify'},
            },
          ),
          groupNames: const {'music': 'Musique'},
          state: const FamilyState(
            rules: [
              Rule(
                id: 'clips',
                childId: 'emma',
                appTarget: AppTarget.group('music'),
                dailyQuota: Duration(minutes: 10),
                listenOnly: ListenOnlyPolicy(),
              ),
            ],
          ),
        ),
      );
      for (final u in usage) {
        await store.appendUsage(u);
      }
      await send('reload', null);
    }

    UsageSegment spotify(String app, int fromMinutes, int toMinutes) {
      final now = DateTime.now();
      return UsageSegment.device(
        childId: 'emma',
        deviceId: 'tablet',
        appId: app,
        start: now.subtract(Duration(minutes: fromMinutes)),
        end: now.subtract(Duration(minutes: toMinutes)),
      );
    }

    test('the app opens to pick the music, recorded apart', () async {
      if (tooEarly) return markTestSkipped('too close to midnight');
      await prepare([spotify('spotify', 15, 5)]);
      await send('foreground', {'package': 'spotify'});
      expect(calls.where((c) => c.method == 'block'), isEmpty);
      final warn = calls.lastWhere((c) => c.method == 'warn');
      expect(
        (warn.arguments as Map<Object?, Object?>)['title'],
        'Écoute seule : 1 min pour choisir ta musique',
      );
      final countdown = calls.lastWhere((c) => c.method == 'countdown');
      expect(
        (countdown.arguments as Map<Object?, Object?>)['title'],
        'Musique : écoute seule',
      );
      expect((await store.loadOpen())!.appId, listenOnlyUse('spotify'));
      // Said once per opening.
      await send('reload', null);
      expect(calls.where((c) => c.method == 'warn'), hasLength(1));
    });

    test('reopened too soon: closed, the music goes on', () async {
      if (tooEarly) return markTestSkipped('too close to midnight');
      await prepare([
        spotify('spotify', 15, 5),
        spotify(listenOnlyUse('spotify'), 2, 1),
      ]);
      await send('foreground', {'package': 'spotify'});
      final block = calls.lastWhere((c) => c.method == 'block');
      final args = block.arguments as Map<Object?, Object?>;
      expect(args['title'], 'Écoute seule');
      // The music goes on: not paused with the app.
      expect(args['keepPlaying'], isTrue);
      expect(
        args['message'] as String,
        startsWith(
          'Musique : la musique continue en arrière-plan. '
          'L\'appli pourra se rouvrir à ',
        ),
      );
    });
  });

  group('warnings', () {
    final now = DateTime.now();
    // Usage written before the test, within today.
    final todayOnly =
        dayOf(now.subtract(const Duration(minutes: 70))) == dayOf(now);

    /// Minecraft used [minutes] earlier today, an hour ago, apart from the
    /// use going on.
    Future<void> earlier(int minutes) {
      final end = DateTime.now().subtract(const Duration(minutes: 60));
      return store.appendUsage(
        UsageSegment.device(
          childId: 'emma',
          deviceId: 'tablet',
          appId: 'minecraft',
          start: end.subtract(Duration(minutes: minutes)),
          end: end,
        ),
      );
    }

    Future<void> prepare({
      required int usedMinutes,
      List<int>? warnings,
      int graceReminders = 1,
    }) async {
      final settings = await store.loadSettings();
      await store.saveSettings(settings.copyWith(warningMinutes: warnings));
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          graceReminderMinutes: graceReminders,
          state: const FamilyState(
            rules: [
              Rule(
                id: 'r',
                childId: 'emma',
                appTarget: AppTarget.group('games'),
                dailyQuota: Duration(minutes: 30),
                grace: GracePolicy(length: Duration(minutes: 10)),
              ),
            ],
          ),
        ),
      );
      // Minecraft in use until now: the time ran out while playing.
      cursor = DateTime.now().subtract(Duration(minutes: usedMinutes));
      await use(usedMinutes);
      await send('reload', null);
    }

    List<String> warnings() => [
      for (final c in calls)
        if (c.method == 'warn')
          (c.arguments as Map<Object?, Object?>)['title'] as String,
    ];

    test('before the end, at the times the child chose', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 28, warnings: [3]);
      await send('foreground', {'package': 'minecraft'});
      expect(warnings(), ['Plus que 2 min']);
      await send('foreground', {'package': 'minecraft'});
      expect(warnings(), hasLength(1));
    });

    test('none when the child chose none', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 28, warnings: []);
      await send('foreground', {'package': 'minecraft'});
      expect(warnings(), isEmpty);
    });

    test('grace time says the time is up, then reminds', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 32, warnings: [], graceReminders: 2);
      await send('foreground', {'package': 'minecraft'});
      // Announced on entering grace time, whatever the child chose.
      expect(warnings(), ['Temps dépassé : fermeture dans 8 min']);
      final countdown = calls.lastWhere((c) => c.method == 'countdown');
      expect(
        (countdown.arguments as Map<Object?, Object?>)['title'],
        'Jeux : temps dépassé',
      );
      // Two more minutes of grace used: the next reminder, at 6 minutes left.
      await earlier(2);
      await send('reload', null);
      expect(warnings(), [
        'Temps dépassé : fermeture dans 8 min',
        'Temps dépassé : fermeture dans 6 min',
      ]);
    });

    test('out of time, the block says so and names the app', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 41);
      await send('foreground', {'package': 'minecraft'});
      final block = calls.lastWhere((c) => c.method == 'block');
      final args = block.arguments as Map<Object?, Object?>;
      expect(args['title'], 'Le temps est écoulé');
      expect(args['message'], 'Jeux : plus de temps disponible.');
      // Android fills in the app's name.
      expect(args['closed'], 'L\'appli {app} a été fermée.');
      expect(args['package'], 'minecraft');
    });

    test('out of screen time: when it comes back, and what closes', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          outOfTime: OutOfTime.device,
          state: const FamilyState(
            rules: [
              Rule(
                id: 'all',
                childId: 'emma',
                dailyQuota: Duration(minutes: 30),
              ),
            ],
          ),
        ),
      );
      await use(31);
      await send('reload', null);
      await send('foreground', {'package': 'youtube'});
      final block = calls.lastWhere((c) => c.method == 'block');
      final args = block.arguments as Map<Object?, Object?>;
      expect(args['title'], 'Le temps est écoulé');
      expect(
        args['message'],
        'Ton temps d\'aujourd\'hui est écoulé. On se retrouve demain.',
      );
      final lock =
          calls.lastWhere((c) => c.method == 'lockState').arguments
              as Map<Object?, Object?>;
      expect(lock['deviceLocked'], isTrue);
      expect(lock['settingsLocked'], isTrue);
      expect(lock['message'], args['message']);
    });

    test('the lock screen offers only the apps installed here', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      const platform = MethodChannel('org.familyscreentime/platform');
      messenger.setMockMethodCallHandler(platform, (call) async {
        if (call.method != 'appInfo') return null;
        final wanted = (call.arguments as Map)['packages'] as List;
        return {
          // The dialer of the child's tablet is not on this PC.
          for (final a in wanted)
            if (a == 'notepad.exe') a: {'label': 'Bloc-notes'},
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          outOfTime: OutOfTime.device,
          config: family.config.copyWith(
            alwaysAllowed: {'com.google.android.dialer', 'notepad.exe'},
          ),
          state: const FamilyState(
            rules: [
              Rule(
                id: 'all',
                childId: 'emma',
                dailyQuota: Duration(minutes: 30),
              ),
            ],
          ),
        ),
      );
      await use(31);
      await send('reload', null);
      await send('foreground', {'package': 'youtube'});
      final lock =
          calls.lastWhere((c) => c.method == 'lockState').arguments
              as Map<Object?, Object?>;
      expect(lock['deviceLocked'], isTrue);
      expect(lock['exempt'], ['notepad.exe']);
    });

    test('a locked device leaves open the apps with added hours', () async {
      final family = await store.loadFamily();
      final always = WeeklySchedule.everyDay(const [TimeRange(0, 1440)]);
      await store.saveFamily(
        family.copyWith(
          outOfTime: OutOfTime.device,
          state: FamilyState(
            rules: [
              Rule(
                id: 'all',
                childId: 'emma',
                schedule: WeeklySchedule(const {}),
              ),
              Rule(
                id: 'games',
                childId: 'emma',
                appTarget: const AppTarget.group('games'),
                extraHours: always,
              ),
              // No time left for it: closed all the same.
              Rule(
                id: 'books',
                childId: 'emma',
                appTarget: const AppTarget.app('books'),
                dailyQuota: Duration.zero,
                extraHours: always,
              ),
              // Another child's.
              Rule(
                id: 'other',
                childId: 'tom',
                appTarget: const AppTarget.app('music'),
                extraHours: always,
              ),
            ],
          ),
        ),
      );
      await send('reload', null);
      await send('foreground', {'package': 'youtube'});
      expect(calls.where((c) => c.method == 'block'), isNotEmpty);
      final lock =
          calls.lastWhere((c) => c.method == 'lockState').arguments
              as Map<Object?, Object?>;
      expect(lock['deviceLocked'], isTrue);
      expect(lock['exempt'], contains('minecraft'));
      expect(lock['exempt'], isNot(contains('books')));
      expect(lock['exempt'], isNot(contains('music')));
      calls.clear();
      await send('foreground', {'package': 'minecraft'});
      expect(calls.where((c) => c.method == 'block'), isEmpty);
    });

    test('time on top is recorded apart, and stays so', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      final family = await store.loadFamily();
      const all = Rule(
        id: 'all',
        childId: 'emma',
        dailyQuota: Duration(minutes: 30),
      );
      Future<void> rules(List<Rule> rules) async {
        await store.saveFamily(
          family.copyWith(
            outOfTime: OutOfTime.device,
            state: FamilyState(rules: rules),
          ),
        );
        await send('reload', null);
      }

      await use(31);
      await rules([
        all,
        Rule(
          id: 'books',
          childId: 'emma',
          appTarget: const AppTarget.app('books'),
          extraHours: WeeklySchedule.everyDay(const [TimeRange(0, 1440)]),
          extraTime: true,
        ),
      ]);
      calls.clear();
      await send('foreground', {'package': 'books'});
      expect(calls.where((c) => c.method == 'block'), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      // The rule goes: closed, but the time stays on top.
      await rules([all]);
      expect(calls.where((c) => c.method == 'block'), isNotEmpty);
      final books = [
        for (final u in await store.loadUsage(
          since: DateTime.now().subtract(const Duration(days: 1)),
        ))
          if (u.appId == 'books') u,
      ];
      expect(books, isNotEmpty);
      expect(books.first.onTopFor, TargetKind.single);
    });

    test('the device locks only once the app in grace is left', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          outOfTime: OutOfTime.device,
          state: const FamilyState(
            rules: [
              Rule(
                id: 'all',
                childId: 'emma',
                dailyQuota: Duration(minutes: 30),
                grace: GracePolicy(length: Duration(minutes: 10)),
              ),
            ],
          ),
        ),
      );
      cursor = DateTime.now().subtract(const Duration(minutes: 32));
      await use(32);
      await send('reload', null);
      await send('foreground', {'package': 'minecraft'});
      Map<Object?, Object?> lock() =>
          calls.lastWhere((c) => c.method == 'lockState').arguments
              as Map<Object?, Object?>;
      expect(lock()['deviceLocked'], isFalse);
      expect(calls.where((c) => c.method == 'block'), isEmpty);
      await send('foreground', {'package': 'launcher'});
      expect(lock()['deviceLocked'], isTrue);
    });

    test(
      'with time left, the settings stay open unless for the parent only',
      () async {
        await send('foreground', {'package': 'youtube'});
        var lock =
            calls.lastWhere((c) => c.method == 'lockState').arguments
                as Map<Object?, Object?>;
        expect(lock['settingsLocked'], isFalse);
        expect(lock['deviceLocked'], isFalse);

        final family = await store.loadFamily();
        await store.saveFamily(family.copyWith(settingsParentOnly: true));
        await send('reload', null);
        lock =
            calls.lastWhere((c) => c.method == 'lockState').arguments
                as Map<Object?, Object?>;
        expect(lock['settingsLocked'], isTrue);
        expect(
          lock['settingsMessage'],
          'Les paramètres sont réservés au parent.',
        );
      },
    );

    test('each child\'s own setting before the family\'s', () async {
      Future<Map<Object?, Object?>> lockWith(bool family, bool? emma) async {
        final f = await store.loadFamily();
        await store.saveFamily(
          f.copyWith(
            settingsParentOnly: family,
            children: [
              for (final c in f.children)
                c.id == 'emma'
                    ? Child.fromJson({
                        ...c.toJson(),
                        'settingsParentOnly': emma,
                      })
                    : c,
            ],
          ),
        );
        await send('reload', null);
        await send('foreground', {'package': 'youtube'});
        return calls.lastWhere((c) => c.method == 'lockState').arguments
            as Map<Object?, Object?>;
      }

      // Not set for Emma: the family's, as before 0.30.
      expect((await lockWith(true, null))['settingsLocked'], isTrue);
      expect((await lockWith(true, false))['settingsLocked'], isFalse);
      expect((await lockWith(false, true))['settingsLocked'], isTrue);
    });

    test(
      'the supervision\'s lock screen never counts, even recorded before',
      () async {
        if (!todayOnly) return markTestSkipped('too close to midnight');
        final family = await store.loadFamily();
        await store.saveFamily(
          family.copyWith(
            state: const FamilyState(
              rules: [
                Rule(
                  id: 'all',
                  childId: 'emma',
                  dailyQuota: Duration(minutes: 30),
                ),
              ],
            ),
          ),
        );
        // Recorded by an earlier version, which counted it.
        await store.appendUsage(
          UsageSegment.device(
            childId: 'emma',
            deviceId: 'tablet',
            appId: 'com.google.android.gms.supervision',
            start: DateTime.now().subtract(const Duration(minutes: 44)),
            end: DateTime.now().subtract(const Duration(minutes: 2)),
          ),
        );
        await send('reload', null);
        await send('foreground', {'package': 'youtube'});
        expect(calls.where((c) => c.method == 'block'), isEmpty);
      },
    );

    test('a break the child took is called a break', () async {
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          state: FamilyState(
            rules: family.state.rules,
            temporaryBlocks: [
              TemporaryBlock(
                id: 'p',
                childId: 'emma',
                from: DateTime.now().subtract(const Duration(minutes: 1)),
                until: DateTime.now().add(const Duration(minutes: 14)),
                voluntary: true,
              ),
            ],
          ),
        ),
      );
      await send('reload', null);
      await send('foreground', {'package': 'youtube'});
      final block = calls.lastWhere((c) => c.method == 'block');
      final args = block.arguments as Map<Object?, Object?>;
      expect(args['title'], 'Pause');
      expect(args['message'], startsWith('Tu fais une pause jusqu\'à'));
    });

    test('grace reminders can be limited to the start', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 32, graceReminders: 0);
      await send('foreground', {'package': 'minecraft'});
      await earlier(4);
      await send('reload', null);
      expect(warnings(), ['Temps dépassé : fermeture dans 8 min']);
    });

    test('no eye break during grace: the time to finish is kept', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      // More than 20 minutes in a row: an eye break is due as well.
      await prepare(usedMinutes: 32);
      await send('foreground', {'package': 'minecraft'});
      expect(warnings(), ['Temps dépassé : fermeture dans 8 min']);
      expect(calls.where((c) => c.method == 'eyeNotice'), isEmpty);
      await send('eyeBreak', {'action': 'now'});
      expect(calls.where((c) => c.method == 'eyeVeil'), isEmpty);
      await Future<void>.delayed(const Duration(seconds: 6));
      await send('reload', null);
      expect(calls.where((c) => c.method == 'block'), isEmpty);
    });

    test('grace is only for the app in use when time ran out', () async {
      if (!todayOnly) return markTestSkipped('too close to midnight');
      await prepare(usedMinutes: 32);
      await send('foreground', {'package': 'minecraft'});
      expect(calls.where((c) => c.method == 'block'), isEmpty);
      // Leaving Minecraft for a few seconds and coming back: grace is over.
      await send('foreground', {'package': 'launcher'});
      final back = DateTime.now();
      await store.appendUsage(
        UsageSegment.device(
          childId: 'emma',
          deviceId: 'tablet',
          appId: 'launcher',
          start: back.subtract(const Duration(seconds: 3)),
          end: back,
        ),
      );
      await send('reload', null);
      await send('foreground', {'package': 'minecraft'});
      final block = calls.lastWhere((c) => c.method == 'block');
      expect(
        (block.arguments as Map<Object?, Object?>)['message'],
        'Jeux : plus de temps disponible.',
      );
    });
  });

  test('a block shows the parent\'s message', () async {
    final family = await store.loadFamily();
    await store.saveFamily(
      family.copyWith(
        state: family.state.copyWith(
          temporaryBlocks: [
            TemporaryBlock(
              id: 'dinner',
              childId: 'emma',
              from: DateTime.now().subtract(const Duration(minutes: 1)),
              message: 'À table !',
            ),
          ],
        ),
      ),
    );
    await send('reload', null);
    await send('foreground', {'package': 'youtube'});
    final block = calls.lastWhere((c) => c.method == 'block');
    expect((block.arguments as Map)['message'], startsWith('À table !\n'));
  });

  group('videos in the browser', () {
    /// Videos (YouTube and the browsers' videos): 30 minutes a day, of
    /// which [watched] already watched in Firefox.
    Future<void> limit(int watched) async {
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          config: family.config.copyWith(
            appGroups: {
              ...family.config.appGroups,
              'video': {'youtube', browserVideoApp},
            },
          ),
          groupNames: {...family.groupNames, 'video': 'Vidéos'},
          state: family.state.copyWith(
            rules: [
              ...family.state.rules,
              const Rule(
                id: 'v',
                childId: 'emma',
                appTarget: AppTarget.group('video'),
                dailyQuota: Duration(minutes: 30),
              ),
            ],
          ),
        ),
      );
      if (watched > 0) {
        final now = DateTime.now();
        await store.appendUsage(
          UsageSegment.device(
            childId: 'emma',
            deviceId: 'tablet',
            appId: 'org.mozilla.firefox',
            start: now.subtract(Duration(minutes: watched + 1)),
            end: now.subtract(const Duration(minutes: 1)),
            activity: UsageActivity.video,
          ),
        );
      }
      await send('reload', null);
    }

    Future<void> play() => send('browserMedia', {
      'package': 'org.mozilla.firefox',
      'playing': true,
    });

    test('out of time: the video is paused, the browser stays', () async {
      if (DateTime.now().hour == 0 && DateTime.now().minute < 35) {
        return markTestSkipped('too close to midnight');
      }
      await limit(30);
      await send('foreground', {'package': 'org.mozilla.firefox'});
      calls.clear();
      await play();
      final pause = calls.where((c) => c.method == 'pauseMedia').toList();
      expect(pause, hasLength(1));
      expect(
        (pause.single.arguments as Map)['title'],
        'Vidéos : plus de temps',
      );
      expect(calls.where((c) => c.method == 'block'), isEmpty);
      // Paused: the browser goes on as before.
      await send('browserMedia', {
        'package': 'org.mozilla.firefox',
        'playing': false,
      });
      expect(calls.where((c) => c.method == 'pauseMedia'), hasLength(1));
    });

    test('time left: counted as video, the countdown says so', () async {
      await limit(0);
      await send('foreground', {'package': 'org.mozilla.firefox'});
      await play();
      expect(calls.where((c) => c.method == 'pauseMedia'), isEmpty);
      final countdown = calls.lastWhere((c) => c.method == 'countdown');
      expect((countdown.arguments as Map)['title'], contains('Vidéos'));
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await send('screen', {'on': false});
      final usage = await store.loadUsage(since: dayOf(DateTime.now()));
      expect(
        usage
            .where((u) => u.appId == 'org.mozilla.firefox')
            .map((u) => u.activity),
        contains(UsageActivity.video),
      );
    });
  });

  test('a browser\'s use is recorded with what it was used for', () async {
    await send('foreground', {'package': 'com.android.chrome'});
    final now = DateTime.now();
    // Android measured a video playing for the last 15 seconds.
    await send('browserActivity', {
      'package': 'com.android.chrome',
      'start': now.millisecondsSinceEpoch,
      'end': now.add(const Duration(seconds: 15)).millisecondsSinceEpoch,
      'scrolls': 0,
      'bursts': 0,
      'scrollDistance': 0,
      'mediaMs': 15000,
      'otherMediaMs': 0,
    });
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send('screen', {'on': false});
    final usage = await store.loadUsage(since: dayOf(DateTime.now()));
    final chrome = usage.where((u) => u.appId == 'com.android.chrome');
    expect(chrome.map((u) => u.activity), contains(UsageActivity.video));
    expect(
      await store.loadBrowserSamples(since: dayOf(DateTime.now())),
      hasLength(1),
    );
  });

  group('eye breaks', () {
    /// 25 minutes of YouTube (no limit) on this device, up to now.
    Future<void> watched() async {
      final now = DateTime.now();
      await store.appendUsage(
        UsageSegment.device(
          childId: 'emma',
          deviceId: 'tablet',
          appId: 'youtube',
          start: now.subtract(const Duration(minutes: 25)),
          end: now,
        ),
      );
      await send('reload', null);
    }

    Iterable<MethodCall> sent(String method) =>
        calls.where((c) => c.method == method);

    test('after 20 minutes of screen, announced with a put-off', () async {
      await watched();
      await send('foreground', {'package': 'youtube'});
      final notice = sent('eyeNotice').single.arguments as Map;
      expect(
        notice['title'],
        'Il va être temps de faire une pause pour les yeux',
      );
      expect(notice['text'], contains('encore 3 fois'));
      expect(notice['later'], 'Dans 1 min');
      expect(sent('eyeVeil'), isEmpty);
    });

    test('"now": the veil, not counted as screen time', () async {
      await watched();
      await send('foreground', {'package': 'youtube'});
      final before = DateTime.now();
      await send('eyeBreak', {'action': 'now'});
      final veil = sent('eyeVeil').single.arguments as Map;
      final ends = DateTime.fromMillisecondsSinceEpoch(veil['endsAt'] as int);
      // 25 minutes of screen: 25 seconds.
      expect(ends.difference(before).inSeconds, inInclusiveRange(24, 26));
      expect(veil['title'], 'Regarde au loin');
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await send('screen', {'on': false});
      expect(sent('eyeHide'), hasLength(1));
      final usage = await store.loadUsage(since: dayOf(DateTime.now()));
      expect(usage.where((u) => !u.start.isBefore(before)), isEmpty);
    });

    test('put off: no veil for a minute, the notice goes', () async {
      await watched();
      await send('foreground', {'package': 'youtube'});
      await send('eyeBreak', {'action': 'later'});
      expect(sent('eyeVeil'), isEmpty);
      expect(sent('eyeNotice'), hasLength(1));
    });

    test('none when the parent turned them off', () async {
      final family = await store.loadFamily();
      await store.saveFamily(
        family.copyWith(
          children: const [
            Child(
              id: 'emma',
              name: 'Emma',
              eyeBreak: EyeBreakPolicy(enabled: false),
            ),
          ],
        ),
      );
      await watched();
      await send('foreground', {'package': 'youtube'});
      expect(sent('eyeNotice'), isEmpty);
    });
  });
}
