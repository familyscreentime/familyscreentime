/// App usage, whatever the rules: list of apps by time over a period, with
/// flags that help spot apps worth a closer look, and a detail per app.
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screentime_engine/screentime_engine.dart';

import '../away_usage.dart';
import '../browser_activity.dart';
import '../call_screens.dart';
import '../controller.dart';
import '../family.dart';
import '../ordering.dart';
import '../platform.dart';
import '../strings.dart';
import '../usage_period.dart';
import '../usage_report.dart';
import 'group_chips.dart';
import 'limit_screen.dart';

class UsageScreen extends StatefulWidget {
  final AppController controller;

  /// Opened from parent mode: apps can be put in groups from here.
  final bool parent;

  const UsageScreen({super.key, required this.controller, this.parent = false});

  @override
  State<UsageScreen> createState() => _UsageScreenState();
}

/// The devices [childId] used in [history], by name.
List<String> devicesOf(
  List<UsageSegment> history,
  String childId,
  Map<String, String> names,
) {
  final ids = {
    for (final s in history)
      if (s.childId == childId && !s.isInjected && s.deviceId != null)
        s.deviceId!,
  }.toList();
  return ids..sort((a, b) {
    final c = compareNames(names[a] ?? a, names[b] ?? b);
    return c != 0 ? c : a.compareTo(b);
  });
}

/// Name of device [id], or the start of its id.
String deviceLabel(Map<String, String> names, String id) =>
    names[id] ?? (id.length > 8 ? id.substring(0, 8) : id);

/// One chip per device, and one for all of them ([selected] `null`);
/// [totals], when given, after each name.
Widget deviceChips(
  S s, {
  required List<String> devices,
  required Map<String, String> names,
  required String? selected,
  required void Function(String?) onSelected,
  Map<String?, Duration> totals = const {},
}) {
  String label(String? id, String name) =>
      totals[id] == null ? name : '$name · ${s.duration(totals[id]!)}';
  return SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        for (final id in <String?>[null, ...devices])
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(
                label(
                  id,
                  id == null ? s.t('allDevices') : deviceLabel(names, id),
                ),
              ),
              selected: selected == id,
              onSelected: (_) => onSelected(id),
            ),
          ),
      ],
    ),
  );
}

class _UsageScreenState extends State<UsageScreen> {
  PeriodKind _kind = PeriodKind.day;

  /// How many periods back from the current one.
  int _back = 0;

  /// Midnight of the first day recorded: the periods go back to it.
  DateTime? _since;

  /// The device shown; `null`: all of them.
  String? _device;
  Map<String, String> _names = const {};
  List<UsageSegment>? _history;
  DateTime? _importedUntil;
  Map<String, AppInfo> _info = const {};

  /// Apps not counted: system components, home screens.
  Set<String>? _excluded;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final c = widget.controller;
    _excluded = await c.usageExcluded();
    _names = await c.deviceNames();
    await c.importHistoryIfNeeded();
    // As far back as use is kept here; the periods go back to the first
    // day recorded.
    final today = dayOf(DateTime.now());
    final first = await c.store.firstUsageDay();
    final oldest = first == null ? today : dayOf(first);
    var since = addDays(today, -usageHistoryDays);
    if (oldest.isBefore(since)) since = oldest;
    final imported = await c.store.loadImported(since: since);
    final calls = await c.callScreenApps();
    final recorded = await c.store.loadUsage(since: since);
    DateTime? importedUntil;
    for (final s in imported) {
      if (importedUntil == null || s.end.isAfter(importedUntil)) {
        importedUntil = s.end;
      }
    }
    if (!mounted) return;
    setState(() {
      _history = [
        ...callScreensAsPhone([...imported, ...recorded], calls),
        // The time the parent entered for away from the devices too.
        ...awaySegments(c.family.injected),
      ];
      _importedUntil = importedUntil;
      _since = oldest;
    });
    final history = _history!;
    final apps = {
      for (final s in history)
        if (s.appId != null && !isAwayApp(s.appId!)) usedApp(s.appId!),
    };
    try {
      final info = await c.appInfo(apps);
      if (mounted) setState(() => _info = info);
    } on Object {
      // Names fall back to package names.
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.s;
    final history = _history;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(s.t('usageTitle'))),
      body: history == null
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: c,
              builder: (context, _) {
                final child = c.childId ?? '';
                final now = DateTime.now();
                final weekStart = c.family.config.weekStart;
                final current = UsagePeriod.at(
                  _kind,
                  now,
                  weekStart: weekStart,
                );
                final period = current.shifted(-_back, weekStart: weekStart);
                final since = _since ?? period.first;
                final canGoBack = period.first.isAfter(since);
                final exclude = _excluded ?? c.family.config.neverBlocked;
                UsageReport reportOf(String? device) => buildUsageReport(
                  device == null
                      ? history
                      : [
                          for (final u in history)
                            if (u.deviceId == device) u,
                        ],
                  childId: child,
                  now: now,
                  from: period.first,
                  days: period.length,
                  exclude: exclude,
                  together:
                      c.family.config.counting == SimultaneousCounting.elapsed,
                );
                // Only the devices used in the period: one unlinked long
                // ago keeps its time in the totals, not a chip at 0 min.
                final devices = [
                  for (final d in devicesOf(history, child, _names))
                    if (reportOf(d).total > Duration.zero) d,
                ];
                final device = devices.contains(_device) ? _device : null;
                final report = reportOf(device);
                return RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: SegmentedButton<PeriodKind>(
                          segments: [
                            for (final k in PeriodKind.values)
                              ButtonSegment(
                                value: k,
                                label: Text(s.t('period_${k.name}')),
                              ),
                          ],
                          selected: {_kind},
                          onSelectionChanged: (v) => setState(() {
                            _kind = v.first;
                            _back = 0;
                          }),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(Icons.chevron_left),
                              tooltip: s.t('periodPrevious'),
                              onPressed: canGoBack
                                  ? () => setState(() => _back++)
                                  : null,
                            ),
                            Expanded(
                              child: Text(
                                period.label(s, now),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.chevron_right),
                              tooltip: s.t('periodNext'),
                              onPressed: _back > 0
                                  ? () => setState(() => _back--)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                      // Several devices: each one's time, and its apps.
                      if (devices.length > 1) ...[
                        const SizedBox(height: 12),
                        deviceChips(
                          s,
                          devices: devices,
                          names: _names,
                          selected: device,
                          onSelected: (d) => setState(() => _device = d),
                          totals: {
                            for (final d in <String?>[null, ...devices])
                              d: d == device ? report.total : reportOf(d).total,
                          },
                        ),
                      ],
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          s.t('usageTotal', {'time': s.duration(report.total)}),
                          style: theme.textTheme.headlineSmall,
                        ),
                      ),
                      if (_kind != PeriodKind.day)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            s.t('usageAverage', {
                              'time': s.duration(report.dailyAverage),
                            }),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: _kind == PeriodKind.day
                            ? hourChart(context, s, report.totalByHour)
                            : dayChart(
                                context,
                                s,
                                report.days,
                                report.totalByDay,
                              ),
                      ),
                      if (report.apps.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(s.t('usageEmpty')),
                        ),
                      for (final app in report.apps)
                        _AppTile(
                          controller: c,
                          parent: widget.parent,
                          app: app,
                          info: _info[app.appId],
                          share: report.total == Duration.zero
                              ? 0
                              : app.total.inSeconds / report.total.inSeconds,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => AppUsageScreen(
                                controller: c,
                                app: app,
                                days: report.days,
                                info: _info[app.appId],
                                parent: widget.parent,
                              ),
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          [
                            s.t('usageLegend'),
                            if (report.historyStart != null)
                              s.t('usageSince', {
                                'date': s.date(report.historyStart!),
                              }),
                            if (_importedUntil != null)
                              s.t('usageImported', {
                                'date': s.date(_importedUntil!),
                              }),
                          ].join('\n\n'),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

/// Labels flagging an app; empty when there is nothing to point out.
List<String> appBadges(AppController c, AppUsage app) {
  if (isAwayApp(app.appId)) return const [];
  final s = c.s;
  final config = c.family.config;
  final allowed = c.alwaysAllowed.contains(app.appId);
  final limited = c.activeChildRules.any(
    (r) =>
        (r.hasQuota || r.schedule != null) &&
        r.appTarget.covers(app.appId, config.appGroups),
  );
  return [
    if (app.isNew) s.t('badgeNew'),
    if (allowed) s.t('badgeAlwaysAllowed'),
    if (!allowed && !limited) s.t('badgeNoLimit'),
    if (app.night >= const Duration(minutes: 1)) s.t('badgeNight'),
  ];
}

Widget appIcon(AppInfo? info, {double size = 40, String? package}) {
  final icon = info?.icon;
  if (icon != null) {
    return Image.memory(icon, width: size, height: size, gaplessPlayback: true);
  }
  if (package == browserVideoApp) {
    return Icon(Icons.ondemand_video, size: size);
  }
  if (package != null && isAwayApp(package)) return Icon(Icons.tv, size: size);
  return Icon(Icons.apps, size: size);
}

class _AppTile extends StatelessWidget {
  final AppController controller;
  final bool parent;
  final AppUsage app;
  final AppInfo? info;
  final double share;
  final VoidCallback onTap;

  const _AppTile({
    required this.controller,
    required this.parent,
    required this.app,
    required this.info,
    required this.share,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = controller.s;
    final badges = appBadges(controller, app);
    final theme = Theme.of(context);
    final away = isAwayApp(app.appId);
    return ListTile(
      leading: appIcon(info, package: app.appId),
      title: Text(controller.appName(app.appId, androidLabel: info?.label)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 4),
          LinearProgressIndicator(value: share, minHeight: 4),
          if (badges.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final b in badges)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      b,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (!away) ...[
            const SizedBox(height: 4),
            GroupChips(
              controller: controller,
              appId: app.appId,
              interactive: parent,
            ),
          ],
        ],
      ),
      trailing: Text(s.duration(app.total), style: theme.textTheme.titleSmall),
      onTap: onTap,
    );
  }
}

/// Detail of one app over the chosen period.
class AppUsageScreen extends StatelessWidget {
  final AppController controller;
  final AppUsage app;
  final List<DateTime> days;
  final AppInfo? info;
  final bool parent;

  const AppUsageScreen({
    super.key,
    required this.controller,
    required this.app,
    required this.days,
    required this.info,
    required this.parent,
  });

  /// Shares what the browsers measured, for the calibration of the
  /// thresholds. To be removed once they are set.
  Future<void> _exportBrowserSamples(BuildContext context) async {
    final c = controller;
    final messenger = ScaffoldMessenger.of(context);
    final samples = await c.store.loadBrowserSamples(
      since: addDays(dayOf(DateTime.now()), -365),
    );
    if (samples.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(c.s.t('exportEmpty'))));
      return;
    }
    await c.loadLabels({for (final b in samples) b.package});
    final csv = browserSamplesCsv(
      samples,
      (p) => c.appName(p, androidLabel: c.androidLabels[p]),
    );
    final dir = Directory('${(await getTemporaryDirectory()).path}/exports');
    await dir.create(recursive: true);
    final file = File(
      '${dir.path}/browser-measures-${dayToJson(DateTime.now())}.csv',
    );
    await file.writeAsString(csv, flush: true);
    final shared = await c.platform.shareFile(
      file.path,
      'text/csv',
      c.s.t('browserExport'),
    );
    if (!shared) {
      messenger.showSnackBar(
        SnackBar(content: Text(c.s.t('exportSaved', {'path': file.path}))),
      );
    }
  }

  Future<void> _rename(BuildContext context) async {
    final c = controller;
    final s = c.s;
    final field = TextEditingController(text: c.family.appNames[app.appId]);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.t('renameApp')),
        content: TextField(
          controller: field,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: s.t('appNameLabel'),
            hintText: info?.label ?? app.appId,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.t('cancel')),
          ),
          TextButton(
            // An empty name brings back Android's name.
            onPressed: () => Navigator.pop(context, ''),
            child: Text(s.t('resetName')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, field.text),
            child: Text(s.t('save')),
          ),
        ],
      ),
    );
    if (result != null) await c.renameApp(app.appId, result);
  }

  Future<void> _editGroups(BuildContext context) async {
    final c = controller;
    final groups = c.family.config.appGroups;
    final mine = c.childGroups;
    final chosen = {...c.groupsOf(app.appId)};
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(c.s.t('appEditGroups')),
          content: mine.isEmpty
              ? Text(c.s.t('noGroups'))
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final e in mine.entries)
                      CheckboxListTile(
                        value: chosen.contains(e.key),
                        title: Text(e.value),
                        onChanged: (v) => setState(() {
                          if (v == true) {
                            chosen.add(e.key);
                          } else {
                            chosen.remove(e.key);
                          }
                        }),
                      ),
                  ],
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(c.s.t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, chosen),
              child: Text(c.s.t('save')),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    // Only this child's groups change.
    final updated = {
      ...groups,
      for (final id in mine.keys)
        id: {
          ...?groups[id]?.where((p) => p != app.appId),
          if (result.contains(id)) app.appId,
        },
    };
    await c.updateFamily(
      c.family.copyWith(config: configWithGroups(c.family.config, updated)),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final s = c.s;
      final theme = Theme.of(context);
      final groups = [for (final id in c.groupsOf(app.appId)) c.groupName(id)];
      final limitedBy = [
        for (final r in c.activeChildRules)
          if ((r.hasQuota || r.schedule != null) &&
              r.appTarget.covers(app.appId, c.family.config.appGroups))
            c.labelOf(r),
      ];
      final badges = appBadges(c, app);
      final name = c.appName(app.appId, androidLabel: info?.label);
      final originalName = info?.label ?? app.appId;
      // Time the parent entered: no app to rename, group or limit.
      final away = isAwayApp(app.appId);
      return Scaffold(
        appBar: AppBar(
          title: Text(name),
          actions: [
            if (parent && !away)
              IconButton(
                tooltip: s.t('renameApp'),
                icon: const Icon(Icons.edit),
                onPressed: () => _rename(context),
              ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                appIcon(info, size: 48, package: app.appId),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.duration(app.total),
                        style: theme.textTheme.headlineSmall,
                      ),
                      if (!away && name != originalName)
                        Text(
                          s.t('originalName', {'name': originalName}),
                          style: theme.textTheme.bodySmall,
                        ),
                      if (away)
                        Text(
                          s.t('awayStatHint'),
                          style: theme.textTheme.bodySmall,
                        )
                      else
                        Text(app.appId, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            if (badges.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                children: [for (final b in badges) Chip(label: Text(b))],
              ),
            ],
            const SizedBox(height: 12),
            Text(s.t('appSessions', {'count': '${app.sessions}'})),
            if (app.night > Duration.zero)
              Text(s.t('appNight', {'time': s.duration(app.night)})),
            Text(
              s.t('appFirstSeen', {
                'date': '${s.date(app.firstSeen)} ${s.time(app.firstSeen)}',
              }),
            ),
            Text(
              s.t('appLastSeen', {
                'date': '${s.date(app.lastSeen)} ${s.time(app.lastSeen)}',
              }),
            ),
            if (days.length > 1) ...[
              const SizedBox(height: 20),
              Text(s.t('appByDay'), style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              dayChart(context, s, days, app.byDay),
            ],
            if (app.byActivity.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(s.t('appByActivity'), style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              for (final kind in UsageActivity.all)
                if (app.byActivity[kind] case final time?)
                  Text(
                    s.t('activityLine', {
                      'kind': s.t('activity_$kind'),
                      'time': s.duration(time),
                    }),
                  ),
              Text(
                s.t('appByActivityHint', {
                  'time': s.duration(
                    app.total -
                        app.byActivity.values.fold(
                          Duration.zero,
                          (a, b) => a + b,
                        ),
                  ),
                }),
                style: theme.textTheme.bodySmall,
              ),
              // For the calibration only: the raw measures are kept on the
              // child's device.
              if (parent && !c.settings.parentDevice)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.file_download_outlined),
                    label: Text(s.t('browserExport')),
                    onPressed: () => _exportBrowserSamples(context),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            Text(s.t('appByHour'), style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            hourChart(context, s, app.byHour),
            if (!away) ...[
              const SizedBox(height: 20),
              Text(s.t('appGroups'), style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              if (groups.isEmpty)
                Text(s.t('appNoGroup'))
              else
                GroupChips(
                  controller: c,
                  appId: app.appId,
                  interactive: parent,
                ),
              if (limitedBy.isNotEmpty)
                Text(s.t('appLimitedBy', {'rules': limitedBy.join(', ')})),
              if (parent) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.apps),
                        label: Text(s.t('appEditGroups')),
                        onPressed: () => _editGroups(context),
                      ),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.timer_outlined),
                        label: Text(s.t('appOwnLimits')),
                        onPressed: () async {
                          if (info != null) {
                            c.androidLabels[app.appId] = info!.label;
                          }
                          await openLimit(context, c, AppTarget.app(app.appId));
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
      );
    },
  );
}

// --- Charts -----------------------------------------------------------------

/// Bars for each hour of the day; night hours in another colour.
Widget hourChart(BuildContext context, S s, List<Duration> byHour) => _Bars(
  values: byHour,
  labels: [for (var h = 0; h < 24; h++) h % 6 == 0 ? '$h' : null],
  highlight: [for (var h = 0; h < 24; h++) isNightHour(h)],
  s: s,
);

/// Bars for each day; weekday initials for a week, day numbers otherwise.
Widget dayChart(
  BuildContext context,
  S s,
  List<DateTime> days,
  Map<DateTime, Duration> byDay,
) => _Bars(
  values: [for (final d in days) byDay[d] ?? Duration.zero],
  labels: [
    for (var i = 0; i < days.length; i++)
      days.length <= 7
          ? s.t('weekdayShort${days[i].weekday}')
          : (i % 5 == 0 || i == days.length - 1)
          ? '${days[i].day}'
          : null,
  ],
  highlight: [for (final d in days) d.weekday >= DateTime.saturday],
  s: s,
);

/// Bars for [values], with [labels] under some of them.
Widget barChart(S s, List<Duration> values, List<String?> labels) => _Bars(
  values: values,
  labels: labels,
  highlight: List.filled(values.length, false),
  s: s,
);

class _Bars extends StatelessWidget {
  final List<Duration> values;
  final List<String?> labels;
  final List<bool> highlight;
  final S s;

  const _Bars({
    required this.values,
    required this.labels,
    required this.highlight,
    required this.s,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final max = values.fold(Duration.zero, (a, b) => b > a ? b : a);
    const height = 110.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          max == Duration.zero ? '' : s.duration(max),
          style: theme.textTheme.labelSmall,
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < values.length; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1),
                    child: Container(
                      height: max == Duration.zero
                          ? 0
                          : height * values[i].inSeconds / max.inSeconds,
                      decoration: BoxDecoration(
                        color: highlight[i]
                            ? theme.colorScheme.tertiary
                            : theme.colorScheme.primary,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        const SizedBox(height: 2),
        Row(
          children: [
            for (final l in labels)
              Expanded(
                child: Text(
                  l ?? '',
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.visible,
                  softWrap: false,
                  style: theme.textTheme.labelSmall,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
