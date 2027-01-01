# Family Screen Time — Android client

First version of the child-device client. It runs on its own, without a
server or another device: the parent sets the rules on the child's device,
behind the parent code.

## What it does

- Detects the app in the foreground (accessibility service, with usage
  statistics as a fallback) and records usage per day. Every few seconds,
  the app in front is checked against the one whose window has the focus,
  so that a window change missed or misread is corrected within seconds.
- Evaluates the rules with `screentime_engine` and enforces them: the
  child is sent home and a notice says why ("Time is up", the app that was
  closed), drawn over the home screen so the closing is not taken for a
  crash; a full-screen activity without the accessibility service; a countdown in a persistent notification, and
  warnings before time runs out (10, 5 and 1 minute by default; the child
  picks them). Once grace time starts, the message says the time is up and
  when the app closes, at the start and then at an interval only the
  parent sets (every minute by default).
- Warnings and the floating countdown are drawn by the app in the
  accessibility service's overlay layer, so they show over full-screen
  games and whatever the notification settings (Do Not Disturb, game
  modes); the warning is also kept, quietly, in the notifications. Without
  the accessibility service, the countdown uses "display over other apps"
  and warnings fall back to pop-up notifications.
- Parent mode behind a 6-digit code (PBKDF2, throttled after 5 failures,
  closes after 5 minutes without a touch).
- Quick actions in parent mode: extra time on a limit until midnight (the
  limit closest to running out is offered first; a bonus can be taken
  back), lifting every restriction until midnight, blocking all apps or a
  group now (15 min to 2 h, until a given time, or until lifted). The
  child's home screen shows the blocks in force, and restrictions a parent
  lifted (for today, or hours opened early) in a band at the top, with
  until when and a "Lock" button that puts them back after the parent code.
- Parent screen organised by kind of time: one line for total screen time,
  then one per app group, each leading to its rules (which can be turned
  off without being deleted) and, for a group, its apps. In the group
  editor, the group's apps come first.
- App groups chosen from the installed apps, and rules per group or for
  total screen time: time per day (one value, or one per weekday), time per week,
  allowed hours set day by day (a day without any range is blocked all day;
  one day's ranges can be copied to others).
- Rule settings for a maximum over a rolling period of several days, a
  mandatory break after continuous use, and carrying overruns over to the
  next day or spreading them over several days.
- Special periods (holidays, exams, study leave, a week at the
  grandparents', Lent…): named by the parent, each with its dates; each
  rule applies always, in normal times, or only during one of them. When
  periods overlap, the first in the list wins (drag to reorder). The child
  sees which period is running.
- Rules on all the child's devices, or on some of them only (a rule can
  aim at the PC, or at the tablet and the phone): it counts the time spent
  on those devices and blocks only them. The rule says which devices, on
  the parent's screens and on the child's home. Several devices make a
  group of devices of the rule's own, which goes with it.
- Limits on a single app, besides total screen time and groups (from the
  parent screen or from the app's detail in the usage screen).
- Limits the child sets for themselves, freely and without the code (an
  app, a group or total screen time, a time per day), shown with "my
  limit" on their home screen. The parent sees the facts, with no
  judgement: days kept and exceeded, changes and removals, average lifetime
  and gap to the limit, over 7 or 30 days. The child is told this view
  exists.
- When there is no screen time left at all, the message says when it comes
  back ("Your time for today is up. See you tomorrow from 9.", "in 3 days"),
  on the block notice and the child's home screen. The parent chooses, for
  each child, what happens then: the apps close; the Android settings and wallpaper close
  too (default); or the whole device is locked, behind a
  screen that only opens the phone, messages and this app (never over the
  lock screen or a call). Meanwhile no media plays but from the apps
  kept available: music started from the player of Android's lock screen
  or of the notifications is paused at once. The settings can also be kept for the parent only
  at all times, and reminders during grace time come as often as set; both
  for each child too. A child whose settings were never changed keeps the
  family's ones from earlier versions (older versions still use those).
- A rule belongs to the kind of time it was created for (total screen
  time, a group or an app). Its time per day can be 0 min: the apps are then
  only open with extra time from the parent.
- Extra time can go to one or more limits at once (game time without
  raising total screen time); the child's card shows it apart ("30 min
  planned + 15 min bonus"). Every duration offered in one tap has an
  "Other…" choice for any length.
- Outside its hours, a rule can be opened early from quick actions until
  the end of its next range (at 9:20, open until 12:00 for hours from 10
  to 12); its time limits still apply. The opening shows in quick actions,
  with "Close", until the hours start.
- A rule on a group or an app can extend the hours ("Extend the hours"):
  its apps stay open at the hours it adds, day by day, outside the general
  hours (an audiobook app until 21:00 when everything else stops at 20:00).
  Breaks and blocks still apply. Each rule says whether the time used then
  counts towards the general limits (and stops with them), or comes on top
  ("Time on top"): not counted, and open even when they are used up.
  On a locked device, these apps are offered on the lock screen meanwhile,
  and the child's home says what is still open. Older versions ignore
  these hours: the general ones then apply.
- Extra time given outside a rule's hours opens them while it lasts (a
  rule of hours only included): 30 min at 20:00 lets the child in for 30
  min, the day's time limit still applying. The extra-time sheet then
  offers and preselects the rules closed at that moment.
- Always available apps are chosen by the parent for each child, each
  either at any hour (the phone: even during blocks and on a locked device)
  or within the hours only (messages); never limited by time nor counted.
  A child whose list was never changed keeps the family's list of earlier
  versions (synced as `access/<child>` from 0.30; older versions still use
  the family's list).
- Outside the hours set for all apps, this app itself only opens parent
  mode.
- A notification shows while parent mode is on, with a button to leave it.
  On a child's device, the whole interface turns orange in parent mode, and
  a band above every screen says that nothing is limited on this device,
  with "Leave parent mode".
- Durations offered in one tap, chosen per child by the parent (e.g. 15,
  25, 35 and 45 min): extra time, blocks, time away from the devices,
  breaks, and the length of a mandatory break.
- The child can take a break of their own: every app is blocked (phone and
  messages aside) for the chosen time, which only a parent can cut short;
  messages say "break" rather than "blocked".
- Eye breaks, on by default and set per child: every 20 minutes of screen
  on a device, a notice at the top of the screen, then a veil with a
  countdown asking the child to look into the distance for 20 seconds. The
  child may put it off by a minute, three times; a later break lasts
  longer, in proportion (23 s after 23 min). Nothing is blocked, the time
  under the veil is not screen time, and the break waits for a call to end.
  A video pauses under the veil: the veil takes the audio focus, as a call
  does, so players pause by themselves and play again when it is given
  back (the pause key does not reach every video player). Should Android
  refuse the focus, the pause key, then the play key at the end of the
  countdown if the same app is still in front. Music started in another app
  goes on: Android does not say which app plays, but says when each player
  starts, so a sound started while the app in front was there is taken as
  that app's (unless it is a music app); before Android 8, any sound pauses.
- Time away from the devices (console, TV), entered by the parent in quick
  actions, counts for total screen time or a group. It is kept as long as
  the use of apps, and shown in the usage statistics, the analysis and
  the export as a device of its own ("Hors appareil"), one line for each
  kind of time it counted as ("Hors appareil · Jeux"); it adds to the
  total even when time on several devices at once counts once, as the
  rules add it.
- Rule settings for grace time (with an optional firm limit after repeated
  overruns, which can also deduct those overruns from the following days)
  and for keeping unused daily time.
- Child's home screen: total screen time first, set apart, then each
  group: time left of the day's total with a progress bar, and the apps
  used today in it (not for total screen time: the usage screen has them).
- Per rule with a daily limit, the child's history of overruns and savings,
  day by day over the firm limit's window (7 days otherwise), with where the
  firm limit stands.
- Child's settings: floating countdown (digits, or a Time Timer-style disc
  on a 60-minute dial, shown over limited apps and draggable) and the
  warnings before time runs out. Tapping the countdown opens the app.
- Group labels next to each app (usage list and detail, group editor); in
  parent mode they lead to the group's rules. The group list shows the time
  spent today in each group.
- Apps can be renamed; the name is used everywhere in the app.
- Usage screen, whatever the rules: time per app by day, week (from the
  family's first day of the week) or month, today's or an earlier one with
  the arrows beside its name ("Hier", "Semaine dernière", "Octobre 2026"),
  back to the first day recorded; by day and by hour, the average per day
  over the days gone by, with flags for apps worth a look (first used in the
  last 7 days, not limited by any rule, used between 22:00 and 06:00). From
  parent mode, an app can be put in groups straight from its detail.
  On first use, Android's own usage history is imported (it keeps about ten
  days in detail), for statistics only: the rules never see it. From that
  history (and for the use while the monitor was stopped), only the time
  the screen is on and unlocked counts: an app that came in front over the
  lock screen, the screen off (a maker's update check), is not counted
  until the device is unlocked.
  The screens of a call (the maker's in-call screen) count as the phone
  app of their device: each device shares its phone app and its call
  screens with its system components, and Samsung's is known by name.
- A parent's device, locked: only the app's name and the unlock button.
  Unlocked: each child by name with their total screen time today, in red
  when a limit on it has no time left, and below, smaller, each group of
  apps with a time limit in force used today, with its time (red alike). Then
  extra time, and a padlock showing the state by the action that changes
  it: unlocking total screen time (until the end of the next allowed hours
  today, which start early, or until midnight when none are left or the
  time is used up), or blocking now. Unlocking only lifts the rules and
  blocks on all apps: the limits, hours and blocks of a group or an app
  still apply (lifting everything stays in the child's quick actions). With several children, "Lock everything" or
  "Unlock everything". Then the linked devices and the family's settings.
- On a parent's device, parent mode can open with a fingerprint or the
  face (Android 10 and later, strong biometrics only), offered once after
  the code is typed and turned on or off in the family's settings. The
  code itself is kept encrypted by a key of Android's keystore that only
  the biometric opens, each time; a finger or face added to the device
  makes it unusable and the code is asked again, as it is after the code
  changed. The device's own screen lock never replaces the biometric, and
  a child's device never offers it.
- Browsers (any app that opens every web link: Chrome and those built on
  it, Firefox…) measured without reading the pages: every 15 seconds, the
  scroll events the accessibility service receives and the sound playing.
  Their time is classed as video, quick scrolling or reading and other,
  shown in the app's usage detail. Measured only for now: nothing is
  limited by it.
- Videos in the browser, as an app of their own ("Videos in the
  browser", listed first among the apps): the parent puts them in a group
  (with YouTube, say) or limits them alone. The time a browser plays a
  video counts for them, from the moment it starts. Out of time, the video
  is paused and the child told; the browser stays open for the rest. A
  site that ignores the pause has the browser left after three tries.
  Not seen: a video playing without sound.
- On a child's device, a notification says which of the child's rules a
  parent added, changed or removed on another device (one notification,
  replaced by the next; the child's own limits are left out).
- Phone calls are never covered nor closed: the screens of a call are
  found whatever the maker (every app providing Android's in-call screen,
  and the phone app), and the device lock steps aside while a phone call
  rings or goes on.
- Nothing is counted while the screen is off or locked, whatever windows
  Android reports then (an alarm getting ready, say).
- Each device says which version of the app it runs, in its receipts
  (the one entry every version lets a device write about itself); the
  linked devices list shows it, and flags a device behind the newest. A
  child's device gets only its own receipts, so shows only its own.
- A block can carry a short message for the child ("Dinner's ready!"),
  shown on the block screen; the messages written before are offered again.
- Family settings (special periods, devices used at the same time, how long
  use is kept, parent code): their own page on a parent's device, at the
  end of parent mode's settings on a child's device.
- Interface in French, Dutch and English.

This completes the features planned for phase 1 on Android; the next step
is a period of real use before the Windows client.

## How it fits together

```
MainActivity ── Flutter UI (lib/src/ui) ── writes settings.json, family.json
                                              │
MonitorService (foreground service)           │ reads
  └─ headless Flutter engine: monitorMain() ──┘
       lib/src/monitor.dart ── writes usage/YYYY-MM-DD.jsonl
         ▲ foreground app, screen on/off      │ countdown, warn, block
         │                                     ▼
ForegroundAccessibilityService            overlays (notice, banner, countdown),
                                          BlockActivity, notifications
```

- `MonitorService` starts at boot, when the app opens and when the
  accessibility service connects. It runs the Dart entry point
  `monitorMain` in its own Flutter engine, so the rules are evaluated by the
  same Dart code as everywhere else.
- Files are JSON in the app's private folder, each with a single writer.
  Usage is append-only, one file per day. The segment in progress is saved
  every 30 seconds in `open.json`, so a crash loses at most that much.
- Time in "always allowed" apps and in system components (home screens,
  settings, Google's parental supervision and its lock screen, Google Play
  services, this
  app) is never blocked and never counted; nor is the time the lock screen
  is shown (counting starts at unlock). Each device shares its own system
  components, and the usual makers' home screens are known, so the time of
  a child's device is counted alike on every device: the child's, the
  others of that child, and the parent's.
- The usage statistics show a chip per device used in the period; a device
  unlinked since keeps its time, under its last name followed by
  "(unlinked)".

## Permissions

| Permission | Why | Required |
| --- | --- | --- |
| Accessibility service | Knows the app on screen at once, can send the child home, and shows warnings and the countdown over full-screen apps | Yes |
| Display over other apps | Opens the block screen from the background | Yes |
| Notifications | Countdown and warnings | Yes |
| No battery optimisation | Keeps the monitor alive | Strongly advised |
| Usage access | Fallback detection when accessibility is off; with uninstall protection, closes the safety center | Advised |
| Device administrator | Uninstall protection: see below | Optional |
| Biometrics | Opens parent mode with a fingerprint or the face, on a parent's device | Optional |

On Android 13+, a sideloaded app needs "Allow restricted settings" before
its accessibility service can be turned on.

## Build and test

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi
```

`flutter run` with a phone connected installs a debug build.

The demonstration build is an app of its own (`org.familyscreentime.demo`),
beside the real one: a parent's device with a made-up family of two
children, linked to nothing and started afresh at each launch, to check
the screens and take screenshots. Its parent code is 1234.

```sh
flutter build apk --release -t lib/main_demo.dart -P demo=true
```

The calibration build, for checking how browser use is classed on a few
devices, is the full app as an app of its own (`org.familyscreentime.calibration`,
"FST calibrage"), installed beside the one from Google Play. A browser's
usage page then offers an export of the raw measures. To be removed once
the thresholds are set.

```sh
flutter build apk --release -P calibration=true
```

Release builds are signed with the upload key named in `android/key.properties`
(not in the repository: `storePassword`, `keyPassword`, `keyAlias`, and
`storeFile`, relative to `android/`). Without that file they are signed with
the debug key, for local testing only. For Google Play:

```sh
flutter build appbundle --release   # build/app/outputs/bundle/release/app-release.aab
```

Google Play re-signs the app with its own key (Play App Signing): an APK
installed by hand cannot be updated from Play, and the reverse, without
uninstalling first.

## Uninstall protection

Android has no way to ask for a code in its own settings, so the
protection has two parts:

- The app is a device administrator (with no policies): Android refuses to
  uninstall it while that is on.
- While it is on, the accessibility service closes at once, with a notice,
  the settings pages that could switch the app off: turning off device
  administrators, and every settings or installer page about this app (app
  info with force stop and uninstall, its accessibility service, its
  permissions), recognised by their title, the app's name; and Android's
  security pages when they name the app (the safety center's "Review this
  app with full access to the device", which offers to remove its access).
  To find those, the screen content is read on the security and permission
  pages, and nowhere else. Since Android 14 the safety center ("Security &
  privacy") sends nothing to accessibility services that are not assistive
  tools, so it is recognised from the usage statistics instead (checked
  every second, needs usage access) and closed whatever it shows.

Updating is not affected: the installer's update screens are left alone
(versions 0.7.1 and 0.7.2 closed them too; with those, switch to parent mode
before installing an APK update). Google Play updates show no installer
screen and go through either way.

Those pages open normally while parent mode is on, and for three minutes
after the app itself opened one (permissions screen). To uninstall, turn
the protection off in parent mode (Permissions › Uninstall protection ›
Turn off), then uninstall as usual.

## Diagnostic log

Each process (the interface and accessibility service, the monitor) keeps
on the device a log of what it saw and did: the screen on or off and
unlocked, the app in front and where it was seen from, the accessibility
service, decisions, blocks, errors, why its processes last ended, and a
line every half hour while the monitor runs. At most about 1 MB per
process (`files/diagnostics/main.log`, `monitor.log`, the older half in
`.log.1`); also in Android's log under the `FamilyScreenTime` tag. From
parent mode, Permissions › "Partager le journal de diagnostic" puts it all
in one text file for Android's share menu. Nothing leaves the device
otherwise.

## Known limits of this version

- One child per device, no synchronisation between devices yet.
- Usage is only known for this device, from about ten days before
  installation onwards. Android also keeps weekly totals for four weeks,
  which are not imported.
- Apps without a launcher icon show their package name instead of their
  name and icon (Android's package visibility).
- Without the accessibility service, a blocked app is detected within about
  3 seconds and the block screen is shown again every 10 seconds. That
  screen opens as no move of the child's, so that a video app does not
  float into a small window (which only the accessibility service can
  close); what the blocked app still plays is paused (but in listen only).
- Some makers (Xiaomi's "SwipeUpClean") stop the app's processes when its
  card is swiped away from the recent apps, after which Android does not
  start the accessibility service again until the app is updated or the
  service switched off and on. On a child's device, once the service is
  on, the app leaves no card in the recent apps.
- A child who is a device administrator, or who reaches the settings by a
  path the guard does not recognise (manufacturer screens, safe mode,
  a computer with adb), can still stop the monitor. Tamper alerts come
  with sync.
