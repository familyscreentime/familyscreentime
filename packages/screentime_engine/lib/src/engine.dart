/// Rule engine: evaluation order and available-time computation.
library;

import 'calendar.dart';
import 'modifiers.dart';
import 'rules.dart';
import 'schedule.dart';
import 'targets.dart';
import 'usage.dart';

/// How simultaneous use on several devices is counted.
enum SimultaneousCounting {
  /// Every device counts: 10 min on two devices at once = 20 min (two
  /// apps on one screen at once count once).
  sum,

  /// Only elapsed time counts: overlapping minutes are counted once.
  elapsed,
}

/// Family-wide settings.
class FamilyConfig {
  /// App group → apps. An app may belong to several groups.
  final Map<String, Set<String>> appGroups;

  /// Device group → devices.
  final Map<String, Set<String>> deviceGroups;

  /// "Always allowed" apps of the children who have no list of their own
  /// (phone and SMS by default): the family's list before 0.30, kept for
  /// them. See [alwaysAllowedFor].
  final Set<String> alwaysAllowed;

  /// System components that are never blocked (launcher, system UI,
  /// Google's parental supervision, Google Play services…). Internal list,
  /// separate from [alwaysAllowed].
  final Set<String> neverBlocked;

  /// Apps never counted nor limited by time (messages, say), but only open
  /// within the hours and outside blocks, unlike [alwaysAllowed].
  final Set<String> allowedInHours;

  /// Each child's own apps always allowed, and allowed within the hours,
  /// by child: a child found in either has their own lists, in place of
  /// the family's [alwaysAllowed] and [allowedInHours].
  final Map<String, Set<String>> alwaysAllowedByChild;
  final Map<String, Set<String>> allowedInHoursByChild;

  final List<Profile> profiles;

  /// First day of the week, using the [DateTime.weekday] convention.
  final int weekStart;

  final SimultaneousCounting counting;

  const FamilyConfig({
    this.appGroups = const {},
    this.deviceGroups = const {},
    this.alwaysAllowed = const {},
    this.neverBlocked = const {},
    this.allowedInHours = const {},
    this.alwaysAllowedByChild = const {},
    this.allowedInHoursByChild = const {},
    this.profiles = const [],
    this.weekStart = DateTime.monday,
    this.counting = SimultaneousCounting.sum,
  });

  FamilyConfig copyWith({
    Map<String, Set<String>>? appGroups,
    Map<String, Set<String>>? deviceGroups,
    Set<String>? alwaysAllowed,
    Set<String>? neverBlocked,
    Set<String>? allowedInHours,
    Map<String, Set<String>>? alwaysAllowedByChild,
    Map<String, Set<String>>? allowedInHoursByChild,
    List<Profile>? profiles,
    int? weekStart,
    SimultaneousCounting? counting,
  }) => FamilyConfig(
    appGroups: appGroups ?? this.appGroups,
    deviceGroups: deviceGroups ?? this.deviceGroups,
    alwaysAllowed: alwaysAllowed ?? this.alwaysAllowed,
    neverBlocked: neverBlocked ?? this.neverBlocked,
    allowedInHours: allowedInHours ?? this.allowedInHours,
    alwaysAllowedByChild: alwaysAllowedByChild ?? this.alwaysAllowedByChild,
    allowedInHoursByChild: allowedInHoursByChild ?? this.allowedInHoursByChild,
    profiles: profiles ?? this.profiles,
    weekStart: weekStart ?? this.weekStart,
    counting: counting ?? this.counting,
  );

  /// Whether [childId] has lists of their own.
  bool hasOwnAccess(String? childId) =>
      alwaysAllowedByChild.containsKey(childId) ||
      allowedInHoursByChild.containsKey(childId);

  /// The apps [childId] may use at any time, never limited by time.
  Set<String> alwaysAllowedFor(String? childId) => hasOwnAccess(childId)
      ? alwaysAllowedByChild[childId] ?? const {}
      : alwaysAllowed;

  /// The apps [childId] may use within the hours, never limited by time.
  Set<String> allowedInHoursFor(String? childId) => hasOwnAccess(childId)
      ? allowedInHoursByChild[childId] ?? const {}
      : allowedInHours;

  /// [childId] with these lists of their own.
  FamilyConfig withAccess(
    String childId, {
    required Set<String> alwaysAllowed,
    required Set<String> allowedInHours,
  }) => copyWith(
    alwaysAllowedByChild: {...alwaysAllowedByChild, childId: alwaysAllowed},
    allowedInHoursByChild: {...allowedInHoursByChild, childId: allowedInHours},
  );
}

/// Family state rebuilt from the event log.
class FamilyState {
  final List<Rule> rules;
  final List<UsageSegment> usage;
  final List<Bonus> bonuses;
  final List<TemporaryBlock> temporaryBlocks;
  final List<DayUnlock> dayUnlocks;
  final List<FamilyBlock> familyBlocks;
  final List<HoursUnlock> hoursUnlocks;
  final List<PastLift> pastLifts;

  const FamilyState({
    this.rules = const [],
    this.usage = const [],
    this.bonuses = const [],
    this.temporaryBlocks = const [],
    this.dayUnlocks = const [],
    this.familyBlocks = const [],
    this.hoursUnlocks = const [],
    this.pastLifts = const [],
  });

  FamilyState copyWith({
    List<Rule>? rules,
    List<UsageSegment>? usage,
    List<Bonus>? bonuses,
    List<TemporaryBlock>? temporaryBlocks,
    List<DayUnlock>? dayUnlocks,
    List<FamilyBlock>? familyBlocks,
    List<HoursUnlock>? hoursUnlocks,
    List<PastLift>? pastLifts,
  }) => FamilyState(
    rules: rules ?? this.rules,
    usage: usage ?? this.usage,
    bonuses: bonuses ?? this.bonuses,
    temporaryBlocks: temporaryBlocks ?? this.temporaryBlocks,
    dayUnlocks: dayUnlocks ?? this.dayUnlocks,
    familyBlocks: familyBlocks ?? this.familyBlocks,
    hoursUnlocks: hoursUnlocks ?? this.hoursUnlocks,
    pastLifts: pastLifts ?? this.pastLifts,
  );
}

/// Reason for a decision, in evaluation order.
enum Reason {
  alwaysAllowed,
  familyBlock,
  temporaryBlock,
  dayUnlocked,
  noRule,
  outsideSchedule,
  mandatoryBreak,
  quotaExhausted,
  gracePeriod,

  /// Time used up, but the app opens briefly to pick the music
  /// ([Rule.listenOnly]).
  listenOnly,
  withinLimits,
}

/// What sets the remaining time shown by the countdown.
enum Limiter { quota, schedule, breakDue, grace, listenOnly }

/// Decision for an app on a device at a given instant.
class Decision {
  final bool allowed;
  final Reason reason;

  /// Time before the next block, when use is allowed and limited.
  final Duration? remaining;

  /// What sets [remaining].
  final Limiter? limiter;

  /// When the decision changes by itself, if known (end of a block or a
  /// break, start of the next allowed time range).
  final DateTime? until;

  /// Rule behind the decision or the remaining time.
  final String? ruleId;

  const Decision({
    required this.allowed,
    required this.reason,
    this.remaining,
    this.limiter,
    this.until,
    this.ruleId,
  });

  @override
  String toString() =>
      'Decision(${allowed ? 'allowed' : 'blocked'}, '
      '$reason, remaining: $remaining, limiter: $limiter, '
      'until: $until, rule: $ruleId)';
}

/// One day's account of a rule's daily limit.
class DayLedger {
  final DateTime day;

  /// False when the rule was not in force that day (another profile).
  final bool active;
  final bool unlocked;
  final Duration quota;
  final Duration bonus;

  /// Time already over the limit when the bonuses were given, added so that
  /// each one can be used whole (see [RuleEngine.remainingQuota]). It stays
  /// an [overrun], unless [excused].
  final Duration caughtUp;

  /// The day's own time, savings excluded:
  /// max(0, quota − carry-over − deducted overruns) + bonus + [caughtUp].
  final Duration allowance;

  /// Past overruns carried over and deducted that day.
  final Duration carriedIn;

  /// Overruns that turned the limit firm, deducted that day.
  final Duration deducted;
  final Duration consumed;

  /// Savings usable that day, before any consumption.
  final Duration savingsAvailable;

  /// Part of those savings consumed that day.
  final Duration savingsUsed;

  /// Savings built up that day, usable on the following days.
  final Duration saved;

  /// Overrun beyond the quota, bonuses and savings used, [excused] left out.
  final Duration overrun;

  /// Time over the limit while the parent had lifted it ([DayUnlock],
  /// [PastLift]): no overrun.
  final Duration excused;

  const DayLedger({
    required this.day,
    required this.active,
    required this.unlocked,
    required this.quota,
    required this.bonus,
    this.caughtUp = Duration.zero,
    required this.allowance,
    required this.carriedIn,
    this.deducted = Duration.zero,
    required this.consumed,
    required this.savingsAvailable,
    required this.savingsUsed,
    required this.saved,
    required this.overrun,
    this.excused = Duration.zero,
  });

  DayLedger.inactive(this.day)
    : active = false,
      unlocked = false,
      quota = Duration.zero,
      bonus = Duration.zero,
      caughtUp = Duration.zero,
      allowance = Duration.zero,
      carriedIn = Duration.zero,
      deducted = Duration.zero,
      consumed = Duration.zero,
      savingsAvailable = Duration.zero,
      savingsUsed = Duration.zero,
      saved = Duration.zero,
      overrun = Duration.zero,
      excused = Duration.zero;
}

/// Where a rule's quota stands over a period, bonuses included.
typedef _Balance = ({
  /// Time left, savings excluded; negative when overrun.
  Duration left,

  /// The bonuses, as given or, for those of other devices, as used.
  Duration bonus,

  /// Overrun, savings deducted, without what was made while lifted.
  Duration overrun,

  /// Overrun made while the rule was lifted ([DayUnlock], [PastLift]).
  Duration excused,

  /// Time used while lifted beyond the time left, savings not deducted.
  Duration liftedExcess,
});

/// One day's savings, identified by its position in the simulation.
class _SavingsPot {
  final int index;
  Duration left;

  _SavingsPot(this.index, this.left);
}

/// Mandatory-break state of a rule.
class BreakStatus {
  /// End of the current break, or `null` when there is none.
  final DateTime? breakUntil;

  /// Use left before the next break (zero during a break).
  final Duration untilBreak;

  const BreakStatus({this.breakUntil, required this.untilBreak});

  bool get inBreak => breakUntil != null;
}

/// Computes decisions. Stateless: everything comes from [FamilyState] and
/// the instant passed in, so every device holding the same log reaches the
/// same decision.
class RuleEngine {
  final FamilyConfig config;

  const RuleEngine(this.config);

  /// How far back continuous use is examined for mandatory breaks.
  static const _breakLookback = Duration(hours: 24);

  Decision evaluate(
    FamilyState state, {
    required String childId,
    required String deviceId,
    required String appId,
    required DateTime now,
  }) {
    // 1. Always allowed, even during a family block.
    if (config.neverBlocked.contains(appId) ||
        config.alwaysAllowedFor(childId).contains(appId)) {
      return const Decision(allowed: true, reason: Reason.alwaysAllowed);
    }

    // 2. Family block.
    final family = state.familyBlocks.where((b) => b.isActiveAt(now)).toList();
    if (family.isNotEmpty) {
      return Decision(
        allowed: false,
        reason: Reason.familyBlock,
        until: _latestEnd(family.map((b) => b.until)),
      );
    }

    // 3. Temporary block on the app, the device or the child.
    final blocks = state.temporaryBlocks
        .where(
          (b) =>
              b.childId == childId &&
              b.isActiveAt(now) &&
              b.appTarget.covers(appId, config.appGroups) &&
              b.deviceTarget.covers(deviceId, config.deviceGroups),
        )
        .toList();
    if (blocks.isNotEmpty) {
      return Decision(
        allowed: false,
        reason: Reason.temporaryBlock,
        until: _latestEnd(blocks.map((b) => b.until)),
      );
    }

    // 4. Every restriction lifted for the day.
    if (isDayUnlocked(state, childId, now)) {
      return Decision(
        allowed: true,
        reason: Reason.dayUnlocked,
        until: addDays(dayOf(now), 1),
      );
    }

    // 5. Today's profile and the applicable rules.
    final applicable = applicableRules(
      state,
      childId: childId,
      deviceId: deviceId,
      appId: appId,
      now: now,
    );
    if (applicable.isEmpty) {
      return const Decision(allowed: true, reason: Reason.noRule);
    }
    // Those lifted for the day no longer count; the others still do.
    final rules = [
      for (final r in applicable)
        if (!isRuleUnlocked(state, r, now)) r,
    ];
    if (rules.isEmpty) {
      return Decision(
        allowed: true,
        reason: Reason.dayUnlocked,
        until: addDays(dayOf(now), 1),
      );
    }

    // 6. Schedules, unless another rule adds hours for this app, the parent
    // opened a rule's hours early, or gave extra time outside them: the
    // hours are then open while it lasts.
    final opened = <Rule, Duration>{};
    final outside = rules.where((r) {
      if (r.schedule == null ||
          _hoursOf(r, rules).any((h) => h.$1.allows(now)) ||
          hoursUnlockEnd(state, r, now) != null) {
        return false;
      }
      final left = bonusOutsideHours(
        state,
        r,
        childId: childId,
        deviceId: deviceId,
        now: now,
      );
      if (left != null && left > Duration.zero) {
        opened[r] = left;
        return false;
      }
      return true;
    }).toList();
    if (outside.isNotEmpty) {
      DateTime? until;
      for (final r in outside) {
        DateTime? next;
        for (final (hours, _) in _hoursOf(r, rules)) {
          final start = hours.nextStart(now);
          if (start != null && (next == null || start.isBefore(next))) {
            next = start;
          }
        }
        if (next != null && (until == null || next.isAfter(until))) {
          until = next;
        }
      }
      return Decision(
        allowed: false,
        reason: Reason.outsideSchedule,
        until: until,
        ruleId: outside.first.id,
      );
    }

    // Apps open within the hours but never limited by time.
    if (config.allowedInHoursFor(childId).contains(appId)) {
      return const Decision(allowed: true, reason: Reason.alwaysAllowed);
    }

    // 7. Mandatory breaks.
    final breaks = <Rule, BreakStatus>{};
    for (final r in rules.where((r) => r.breakPolicy != null)) {
      final status = breakStatus(state, r, childId: childId, now: now);
      if (status.inBreak) {
        return Decision(
          allowed: false,
          reason: Reason.mandatoryBreak,
          until: status.breakUntil,
          ruleId: r.id,
        );
      }
      breaks[r] = status;
    }

    // 8. Quotas, then grace period. A quota does not run during the hours
    // another rule gives on top of it: what is left of it then waits.
    final remainingByRule = <Rule, Duration>{};
    final onTop = <(Duration, Limiter, String)>[];
    for (final r in rules.where((r) => r.hasQuota)) {
      final remaining = remainingQuota(
        state,
        r,
        childId: childId,
        deviceId: deviceId,
        now: now,
      );
      if (remaining == null) continue;
      final free = _onTopLeft(r, rules, now);
      if (free == null) {
        remainingByRule[r] = remaining;
      } else {
        onTop.add(
          remaining > Duration.zero
              ? (free.$1 + remaining, Limiter.quota, r.id)
              : (free.$1, Limiter.schedule, free.$2.id),
        );
      }
    }
    // Nearest quota limit among the rules that are not exhausted.
    (Duration, String)? quota;
    for (final e in remainingByRule.entries) {
      if (e.value <= Duration.zero) continue;
      if (quota == null || e.value < quota.$1) quota = (e.value, e.key.id);
    }
    final exhausted = remainingByRule.entries.where(
      (e) => e.value <= Duration.zero,
    );
    if (exhausted.isNotEmpty) {
      Duration? graceLeft;
      String? graceRule;
      Rule? listening;
      // Grace lets the child finish what they were doing, not start
      // something new: only the app already in use when time ran out.
      final session = sessionStart(
        state,
        childId: childId,
        deviceId: deviceId,
        appId: appId,
        now: now,
      );
      for (final e in exhausted) {
        final overrun = -e.value;
        final left =
            effectiveGrace(state, e.key, childId: childId, now: now) - overrun;
        final ranOut = now.subtract(overrun);
        if (left <= Duration.zero ||
            session == null ||
            !session.isBefore(ranOut)) {
          // Listen only: the app may still open briefly.
          if (e.key.listenOnly != null) {
            listening ??= e.key;
            continue;
          }
          return Decision(
            allowed: false,
            reason: Reason.quotaExhausted,
            ruleId: e.key.id,
          );
        }
        if (graceLeft == null || left < graceLeft) {
          graceLeft = left;
          graceRule = e.key.id;
        }
      }
      if (listening != null) {
        final open = listenOnlyLeft(
          state,
          listening,
          childId: childId,
          deviceId: deviceId,
          appId: appId,
          now: now,
        );
        if (open.$1 <= Duration.zero) {
          return Decision(
            allowed: false,
            reason: Reason.quotaExhausted,
            ruleId: listening.id,
            until: open.$2,
          );
        }
        final limit = _tightest(
          state: state,
          quota: quota,
          grace: graceLeft != null && graceLeft < open.$1
              ? (graceLeft, graceRule!)
              : (open.$1, listening.id),
          rules: rules,
          breaks: breaks,
          opened: opened,
          onTop: onTop,
          now: now,
        );
        return Decision(
          allowed: true,
          reason: Reason.listenOnly,
          remaining: limit.$1,
          limiter: limit.$2 == Limiter.grace ? Limiter.listenOnly : limit.$2,
          ruleId: limit.$3,
        );
      }
      final limit = _tightest(
        state: state,
        quota: quota,
        grace: (graceLeft!, graceRule!),
        rules: rules,
        breaks: breaks,
        opened: opened,
        onTop: onTop,
        now: now,
      );
      return Decision(
        allowed: true,
        reason: Reason.gracePeriod,
        remaining: limit.$1,
        limiter: limit.$2,
        ruleId: limit.$3,
      );
    }

    // 9. Allowed: the countdown shows the nearest limit.
    final limit = _tightest(
      state: state,
      quota: quota,
      grace: null,
      rules: rules,
      breaks: breaks,
      opened: opened,
      onTop: onTop,
      now: now,
    );
    return Decision(
      allowed: true,
      reason: Reason.withinLimits,
      remaining: limit.$1,
      limiter: limit.$2,
      ruleId: limit.$3,
    );
  }

  /// The child's rules that target this app on this device, in the active
  /// profile.
  List<Rule> applicableRules(
    FamilyState state, {
    required String childId,
    required String deviceId,
    required String appId,
    required DateTime now,
  }) {
    final profileId = activeProfileId(config.profiles, now);
    return state.rules
        .where(
          (r) =>
              r.enabled &&
              r.childId == childId &&
              _profileMatches(r, profileId) &&
              r.appTarget.covers(appId, config.appGroups) &&
              r.deviceTarget.covers(deviceId, config.deviceGroups),
        )
        .toList();
  }

  bool _profileMatches(Rule r, String? activeProfile) {
    if (r.profileId == null) return true;
    if (config.profiles.isEmpty) return true;
    return r.profileId == activeProfile;
  }

  /// Start of the use of [appId] going on at [now] on [deviceId], joining
  /// back-to-back segments; `null` when the app is not in use. A pause of
  /// more than a few seconds, or another app used in between, ends it.
  DateTime? sessionStart(
    FamilyState state, {
    required String childId,
    required String deviceId,
    required String appId,
    required DateTime now,
  }) {
    const gap = Duration(seconds: 5);
    final onDevice = [
      for (final s in state.usage)
        if (s.childId == childId &&
            s.deviceId == deviceId &&
            s.injectedTarget == null)
          s,
    ]..sort((a, b) => b.end.compareTo(a.end));
    DateTime? start;
    var edge = now;
    for (final s in onDevice) {
      if (s.end.isBefore(edge.subtract(gap))) break;
      // Another app used since: the session is over.
      if (s.appId != appId) break;
      if (start == null || s.start.isBefore(start)) start = s.start;
      if (s.start.isBefore(edge)) edge = s.start;
    }
    return start;
  }

  /// "Listen only" for [appId] under [r]: the time it may stay open now,
  /// and when it opens again once that is over. The opening is recorded as
  /// [listenOnlyUse]; it starts when the app comes to the front, at the
  /// earliest [ListenOnlyPolicy.reopenAfter] after the last one ended.
  (Duration, DateTime?) listenOnlyLeft(
    FamilyState state,
    Rule r, {
    required String childId,
    required String deviceId,
    required String appId,
    required DateTime now,
  }) {
    final policy = r.listenOnly!;
    final listen = listenOnlyUse(appId);
    final start = sessionStart(
      state,
      childId: childId,
      deviceId: deviceId,
      appId: listen,
      now: now,
    );
    if (start != null) {
      final left = policy.openFor - now.difference(start);
      // Over: it opens again once left for the delay.
      return (left, left > Duration.zero ? null : now.add(policy.reopenAfter));
    }
    DateTime? lastEnd;
    for (final s in state.usage) {
      if (s.childId != childId || s.deviceId != deviceId || s.appId != listen) {
        continue;
      }
      if (lastEnd == null || s.end.isAfter(lastEnd)) lastEnd = s.end;
    }
    final reopen = lastEnd?.add(policy.reopenAfter);
    if (reopen != null && reopen.isAfter(now)) return (Duration.zero, reopen);
    return (policy.openFor, null);
  }

  /// The hours when [r] leaves its apps open: its own, and those that the
  /// other [rules] applying to the app add ([Rule.extraHours]), each with
  /// the rule it comes from. Empty when [r] has no hours.
  List<(WeeklySchedule, Rule)> _hoursOf(Rule r, List<Rule> rules) => [
    if (r.schedule != null) ...[
      (r.schedule!, r),
      for (final e in rules)
        if (e.extendsHoursOf(r)) (e.extraHours!, e),
    ],
  ];

  /// When [r]'s hours end for an app under [rules], and the rule whose
  /// hours come last: its own hours, the hours added to them and an early
  /// opening follow one another. `null` when nothing keeps them open.
  (DateTime, Rule)? _hoursEnd(
    FamilyState state,
    Rule r,
    List<Rule> rules,
    DateTime now,
  ) {
    final hours = _hoursOf(r, rules);
    if (hours.isEmpty) return null;
    (DateTime, Rule)? end;
    final unlocked = hoursUnlockEnd(state, r, now);
    if (unlocked != null) end = (unlocked, r);
    // Enough steps for a week of hours in several pieces.
    for (var guard = 0; guard < 64; guard++) {
      final from = end?.$1 ?? now;
      var further = false;
      for (final (h, rule) in hours) {
        final left = h.untilEnd(from);
        if (left == null) continue;
        final e = from.add(left);
        if (end == null || e.isAfter(end.$1)) {
          end = (e, rule);
          further = true;
        }
      }
      if (!further) break;
    }
    return end;
  }

  /// The time left at [now] of the hours given on top of [r]'s time by one
  /// of [rules] ([Rule.extraTime]), and that rule; `null` outside them.
  (Duration, Rule)? _onTopLeft(Rule r, List<Rule> rules, DateTime now) {
    (Duration, Rule)? most;
    for (final e in rules) {
      if (!e.extendsTimeOf(r)) continue;
      final left = e.extraHours!.untilEnd(now);
      if (left != null && (most == null || left > most.$1)) most = (left, e);
    }
    return most;
  }

  /// [s] as it is to be recorded: in pieces, those within the hours given
  /// on top of the general time marked as such ([UsageSegment.onTopFor]),
  /// by the rules as they are now.
  List<UsageSegment> markOnTop(FamilyState state, UsageSegment s) {
    final app = s.appId;
    if (app == null || s.onTopFor != null) return [s];
    if (!state.rules.any((r) => r.extraTime && r.childId == s.childId)) {
      return [s];
    }
    final pieces = <(DateTime, TargetKind?)>[];
    var from = s.start;
    while (from.isBefore(s.end)) {
      // The rules in force may change at midnight (special periods).
      var next = addDays(dayOf(from), 1);
      TargetKind? kind;
      for (final r in applicableRules(
        state,
        childId: s.childId,
        deviceId: s.deviceId!,
        appId: usedApp(app),
        now: from,
      )) {
        final hours = r.extraHours;
        if (!r.extraTime || r.setByChild || hours == null) continue;
        final left = hours.untilEnd(from);
        final change = left == null ? hours.nextStart(from) : from.add(left);
        if (change != null && change.isBefore(next)) next = change;
        if (left == null) continue;
        if (kind == null || r.appTarget.precision > kind.precision) {
          kind = r.appTarget.kind;
        }
      }
      if (pieces.isEmpty || pieces.last.$2 != kind) pieces.add((from, kind));
      from = next;
    }
    return [
      for (final (i, (start, kind)) in pieces.indexed)
        UsageSegment.device(
          childId: s.childId,
          deviceId: s.deviceId!,
          appId: app,
          start: start,
          end: i + 1 < pieces.length ? pieces[i + 1].$1 : s.end,
          activity: s.activity,
          onTopFor: kind,
        ),
    ];
  }

  /// End of an early opening of [r]'s hours in force at [now], if any.
  DateTime? hoursUnlockEnd(FamilyState state, Rule r, DateTime now) {
    DateTime? end;
    for (final u in state.hoursUnlocks) {
      if (u.ruleId == r.id && u.isActiveAt(now)) {
        if (end == null || u.until.isAfter(end)) end = u.until;
      }
    }
    return end;
  }

  /// Extra time given today for [r] while outside its hours, still left at
  /// [now] (negative once overrun): the hours are open while it lasts.
  /// What is used from the first of those grants counts against it, but
  /// each grant starts from zero again if the ones before are overrun.
  /// `null` when none was given outside the hours.
  ///
  /// Time given on some devices only opens the hours on those devices
  /// ([deviceId]), and nowhere when no device is named.
  Duration? bonusOutsideHours(
    FamilyState state,
    Rule r, {
    required String childId,
    String? deviceId,
    required DateTime now,
  }) {
    final schedule = r.schedule;
    if (schedule == null) return null;
    final today = dayOf(now);
    final given = <Bonus>[];
    for (final b in state.bonuses) {
      if (b.childId != childId || !b.isValidAt(now)) continue;
      if (!_bonusApplies(b, r)) continue;
      if (!b.onAllDevices &&
          (deviceId == null ||
              !b.deviceTarget.covers(deviceId, config.deviceGroups))) {
        continue;
      }
      if (b.grantedAt.isAfter(now) || b.grantedAt.isBefore(today)) continue;
      if (schedule.allows(b.grantedAt)) continue;
      given.add(b);
    }
    if (given.isEmpty) return null;
    given.sort((a, b) => a.grantedAt.compareTo(b.grantedAt));
    var left = Duration.zero;
    var from = given.first.grantedAt;
    for (final b in given) {
      left -= consumption(
        state,
        r,
        childId: childId,
        from: from,
        to: b.grantedAt,
      );
      if (left < Duration.zero) left = Duration.zero;
      left += b.amount;
      from = b.grantedAt;
    }
    return left - consumption(state, r, childId: childId, from: from, to: now);
  }

  /// Whether every rule of [childId] is lifted on [t]'s day.
  bool isDayUnlocked(FamilyState state, String childId, DateTime t) =>
      state.dayUnlocks.any(
        (u) => u.childId == childId && u.appTarget == null && u.coversDay(t),
      );

  /// Whether [r] is lifted on [t]'s day, with every other or on its own.
  bool isRuleUnlocked(FamilyState state, Rule r, DateTime t) =>
      state.dayUnlocks.any(
        (u) =>
            u.childId == r.childId &&
            (u.appTarget == null || u.appTarget == r.appTarget) &&
            u.coversDay(t),
      );

  /// True when the segment counts towards the rule.
  ///
  /// A browser's video time also counts for the rules covering
  /// [browserVideoApp]. Time in "always allowed" apps and never-blocked system components does
  /// not count. Injected time has no device: it counts towards rules that
  /// target all devices and whose app target is "All", the same target, or a
  /// group containing the injected app.
  ///
  /// Time used in hours given on top ([UsageSegment.onTopFor]) does not
  /// count for broader rules, except [forBreaks]: it is no rest.
  bool segmentCounts(Rule r, UsageSegment s, {bool forBreaks = false}) {
    final onTop = s.onTopFor;
    if (!forBreaks &&
        onTop != null &&
        r.appTarget.precision < onTop.precision) {
      return false;
    }
    // A video in a browser counts for the rules naming the browser's
    // videos, even when the browser itself is never limited.
    if (s.activity == UsageActivity.video &&
        r.appTarget.kind != TargetKind.all &&
        r.appTarget.covers(browserVideoApp, config.appGroups)) {
      return r.deviceTarget.covers(s.deviceId!, config.deviceGroups);
    }
    final app = s.appId;
    if (app != null &&
        (config.alwaysAllowedFor(s.childId).contains(app) ||
            config.allowedInHoursFor(s.childId).contains(app) ||
            config.neverBlocked.contains(app))) {
      return false;
    }
    final target = s.injectedTarget;
    if (target != null) {
      if (r.deviceTarget != const DeviceTarget.all()) return false;
      if (r.appTarget == const AppTarget.all() || r.appTarget == target) {
        return true;
      }
      return target.kind == TargetKind.single &&
          r.appTarget.covers(target.id!, config.appGroups);
    }
    return r.appTarget.covers(s.appId!, config.appGroups) &&
        r.deviceTarget.covers(s.deviceId!, config.deviceGroups);
  }

  /// Time the child consumed for the rule over [from, to); with
  /// [devices], only on those devices (time entered by hand excluded).
  Duration consumption(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime from,
    required DateTime to,
    DeviceTarget? devices,
  }) {
    final parts = <Interval>[];
    // Sum: each device counts on its own, but on one device, apps on
    // screen together (split screen, floating video) count once. Time
    // entered by hand adds up as it is.
    final byDevice = <String, List<Interval>>{};
    for (final s in state.usage) {
      if (s.childId != childId || !segmentCounts(r, s)) continue;
      if (devices != null &&
          (s.deviceId == null ||
              !devices.covers(s.deviceId!, config.deviceGroups))) {
        continue;
      }
      final part = s.clip(from, to);
      if (part == null) continue;
      final device = s.deviceId;
      if (config.counting == SimultaneousCounting.sum && device != null) {
        byDevice.putIfAbsent(device, () => []).add(part);
      } else {
        parts.add(part);
      }
    }
    if (config.counting == SimultaneousCounting.elapsed) {
      return totalLength(mergeIntervals(parts));
    }
    var total = totalLength(parts);
    for (final l in byDevice.values) {
      total += totalLength(mergeIntervals(l));
    }
    return total;
  }

  bool _bonusApplies(Bonus b, Rule r) =>
      b.ruleId == r.id || (b.appTarget != null && b.appTarget == r.appTarget);

  /// Where the rule stands at the end of [from, to], starting with [own]
  /// time (plus [savings], spent last), given its bonuses, valued at [to].
  ///
  /// A bonus counts from the situation when it is given: if the time was
  /// already overrun then (limits lifted for a while, grace), that is added
  /// first, so that its whole amount can be used. The overrun remains one.
  ///
  /// A bonus that is still valid counts in full. An expired bonus only
  /// counts for the part consumed while it was valid (at most its amount),
  /// so an unused bonus does not inflate the week.
  ///
  /// Given on some devices only, it counts in full on [deviceId] if it
  /// covers it. Anywhere else (or with no device named, for the parent's
  /// view), it only counts for what was used of it: time on its devices
  /// since it was granted, beyond what the limit allowed. The other devices
  /// thus stay where they were, and the time it gave is not counted as an
  /// overrun.
  ///
  /// The overrun starts [margin] beyond [own] (savings, and what was taken
  /// from the day's quota). Its part made while the rule was lifted is given
  /// apart.
  _Balance _balance(
    FamilyState state,
    Rule r, {
    required String childId,
    String? deviceId,
    required DateTime from,
    required DateTime to,
    required Duration own,
    Duration savings = Duration.zero,
    Duration margin = Duration.zero,
  }) {
    final given = [
      for (final b in state.bonuses)
        if (b.childId == childId &&
            _bonusApplies(b, r) &&
            !b.grantedAt.isBefore(from) &&
            !b.grantedAt.isAfter(to))
          b,
    ]..sort((a, b) => a.grantedAt.compareTo(b.grantedAt));

    Duration used(DateTime from, DateTime to, [DeviceTarget? devices]) =>
        consumption(
          state,
          r,
          childId: childId,
          from: from,
          to: to,
          devices: devices,
        );
    DateTime endOf(Bonus b, DateTime t) =>
        b.validUntil.isBefore(t) ? b.validUntil : t;
    bool here(Bonus b) =>
        deviceId != null &&
        b.isValidAt(to) &&
        b.deviceTarget.covers(deviceId, config.deviceGroups);
    Duration raised(Duration left, Duration amount) =>
        (left < -savings ? -savings : left) + amount;

    // Time left on [deviceId], and where no bonus of some devices applies.
    var left = own;
    var elsewhere = own;
    var bonus = Duration.zero;
    // Bonuses of some devices given so far, and what was used of them.
    final onDevices = <Bonus, Duration>{};

    void advance(DateTime from, DateTime to) {
      final spent = used(from, to);
      final before = elsewhere;
      left -= spent;
      elsewhere -= spent;
      if (elsewhere >= Duration.zero) return;
      // Newly beyond the limit: taken from those bonuses first.
      var over = before < Duration.zero ? spent : -elsewhere;
      for (final e in onDevices.entries.toList()) {
        if (over <= Duration.zero) break;
        final b = e.key;
        var part = used(b.grantedAt, endOf(b, to), b.deviceTarget);
        if (part > b.amount) part = b.amount;
        part -= e.value;
        if (part > over) part = over;
        if (part <= Duration.zero) continue;
        onDevices[b] = e.value + part;
        over -= part;
        elsewhere += part;
        if (!here(b)) {
          left += part;
          bonus += part;
        }
      }
    }

    final lifts = mergeIntervals([
      for (final l in _lifts(state, r)) ?l.clip(from, to),
    ]);
    Duration positive(Duration d) => d > Duration.zero ? d : Duration.zero;
    Duration excess() => positive(-left);
    // Since the last bonus.
    var slack = margin;
    Duration overrun() => positive(-left - slack);
    var excused = Duration.zero;
    var liftedExcess = Duration.zero;
    // Before it.
    var overrunBefore = Duration.zero;
    var excusedBefore = Duration.zero;

    // [advance], noting what goes over while lifted.
    void run(DateTime from, DateTime to) {
      var t = from;
      for (final l in lifts) {
        final start = l.start.isBefore(t) ? t : l.start;
        final end = l.end.isAfter(to) ? to : l.end;
        if (!start.isBefore(end)) continue;
        advance(t, start);
        final (over, beyond) = (overrun(), excess());
        advance(start, end);
        excused += overrun() - over;
        liftedExcess += excess() - beyond;
        t = end;
      }
      advance(t, to);
    }

    var since = from;
    for (final b in given) {
      run(since, b.grantedAt);
      since = b.grantedAt;
      if (b.onAllDevices || here(b)) {
        // The time starts again from zero, not the overrun.
        overrunBefore += overrun() - excused;
        excusedBefore += excused;
        excused = Duration.zero;
        final over = positive(-left - savings);
        slack -= over < slack - savings ? over : slack - savings;
      }
      if (b.onAllDevices) {
        var amount = b.amount;
        if (!b.isValidAt(to)) {
          final part = used(b.grantedAt, b.validUntil);
          if (part < amount) amount = part;
        }
        left = raised(left, amount);
        elsewhere = raised(elsewhere, amount);
        bonus += amount;
      } else {
        onDevices[b] = Duration.zero;
        if (here(b)) {
          left = raised(left, b.amount);
          bonus += b.amount;
        }
      }
      if (liftedExcess > excess()) liftedExcess = excess();
    }
    run(since, to);
    return (
      left: left,
      bonus: bonus,
      overrun: overrunBefore + overrun() - excused,
      excused: excusedBefore + excused,
      liftedExcess: liftedExcess,
    );
  }

  /// When [r] was lifted: until midnight, or until put back.
  Iterable<Interval> _lifts(FamilyState state, Rule r) sync* {
    bool lifts(String childId, AppTarget? target) =>
        childId == r.childId && (target == null || target == r.appTarget);
    for (final u in state.dayUnlocks) {
      if (!lifts(u.childId, u.appTarget)) continue;
      yield Interval(u.from ?? u.day, addDays(u.day, 1));
    }
    for (final l in state.pastLifts) {
      if (lifts(l.childId, l.appTarget)) yield Interval(l.from, l.until);
    }
  }

  /// Time available for the rule: the minimum over the day, the week and the
  /// rolling window. Negative when overrun; `null` when no quota applies
  /// right now (e.g. no daily time set for today's weekday).
  ///
  /// Day: max(0, quota − carry-over) + bonus + savings − consumed.
  /// Week and rolling window: quota + bonus − consumed. Carry-over and
  /// savings only affect the daily period.
  ///
  /// A bonus counts from the situation when it is given: 15 more minutes are
  /// 15 minutes to use, even when the time is already overrun (which still
  /// counts as an overrun for the following days).
  ///
  /// On [deviceId], the bonuses given on that device count in full; with no
  /// device named, as far as they were used.
  Duration? remainingQuota(
    FamilyState state,
    Rule r, {
    required String childId,
    String? deviceId,
    required DateTime now,
  }) {
    final today = dayOf(now);
    Duration? best;

    void consider(Duration rem) {
      if (best == null || rem < best!) best = rem;
    }

    if (r.hasDailyQuota) {
      final day = dailyLedger(
        state,
        r,
        childId: childId,
        deviceId: deviceId,
        now: now,
      ).last;
      // Inactive: no daily limit today (another profile, or none set for
      // this weekday).
      if (day.active) {
        consider(day.allowance + day.savingsAvailable - day.consumed);
      }
    }

    void period(Duration quota, DateTime from) => consider(
      _balance(
        state,
        r,
        childId: childId,
        deviceId: deviceId,
        from: from,
        to: now,
        own: quota,
      ).left,
    );

    if (r.weeklyQuota != null) {
      period(r.weeklyQuota!, startOfWeek(now, config.weekStart));
    }
    if (r.rollingQuota != null) {
      final q = r.rollingQuota!;
      period(q.quota, addDays(today, -(q.days - 1)));
    }
    return best;
  }

  /// Day-by-day account of the rule's daily limit, from the earliest
  /// relevant day up to today (last element, stopped at [now]).
  ///
  /// Each past day is judged by the daily limit in force that day
  /// ([Rule.history]): the limit at the end of the day sets the time
  /// allowed (today: the current limit, always); a day when the limit changed only overruns the most generous
  /// of its limits, and a day with no limit for part of it overruns
  /// nothing. A stricter limit is thus never applied to the time used
  /// before it.
  ///
  /// Days are simulated in order because carry-over and savings depend on
  /// it: a day's carry-over comes from the previous days' overruns, and
  /// savings build up and are spent over time. The oldest savings are
  /// spent first, after the day's own quota. Days when the rule is not in
  /// force (another profile) or has no daily limit (none set for that
  /// weekday) are inactive: they produce neither savings nor overruns, and
  /// take no carry-over.
  ///
  /// At least [history] days before today are included, for display.
  ///
  /// Today's bonuses given on [deviceId] count in full there; past days,
  /// and today with no device named, count the bonuses given on some
  /// devices as far as they were used.
  ///
  /// Empty when the rule has no daily limit on any day.
  List<DayLedger> dailyLedger(
    FamilyState state,
    Rule r, {
    required String childId,
    String? deviceId,
    required DateTime now,
    int history = 0,
  }) {
    if (!r.hasDailyQuota) return const [];
    final today = dayOf(now);
    final carryDays = r.carryOver.mode == CarryOverMode.none
        ? 0
        : r.carryOver.days;
    final hardening = r.grace?.hardening;
    final window = hardening?.window ?? 0;
    final keep = r.rollover?.days ?? 0;
    final cap = r.rollover?.cap;
    // Deducting the overruns that made the limit firm; not combined with a
    // carry-over, which already deducts every overrun.
    final deduct =
        hardening != null &&
        hardening.deductOverruns &&
        r.carryOver.mode == CarryOverMode.none;
    // Read here, once: in the loop, the AOT compiler for x64 (Dart 3.13)
    // hoisted these reads above the `deduct` test, reading the fields of
    // null when the rule has no hardening, and the app crashed on Windows.
    final hardDays = hardening?.days ?? 0;
    final hardThreshold = hardening?.threshold ?? Duration.zero;
    // Enough days for the days we look at to no longer depend on where the
    // simulation starts.
    final needed = window * (deduct ? 3 : 1) + carryDays + 4 * keep + 1;
    final span = needed > history ? needed : history;
    final start = addDays(today, -span);

    final overruns = <Duration>[];
    Duration overrunBack(int index, int back) {
      final j = index - back;
      if (j >= 0) return overruns[j];
      return _standaloneOverrun(state, r, childId, addDays(start, j));
    }

    final pots = <_SavingsPot>[];
    final ledger = <DayLedger>[];
    var debt = Duration.zero;
    final billed = <int>{};
    for (var i = 0; i <= span; i++) {
      final day = addDays(start, i);
      final isToday = i == span;
      final end = isToday ? now : addDays(day, 1);
      pots.removeWhere((p) => p.index < i - keep);

      // Today: the rule as it is now, whatever the clock says (a clock set
      // back to before a change does not bring the former limit back).
      final quota = isToday
          ? r.dailyQuotaOn(day)
          : r.dailyQuotaAt(end.subtract(_instant));
      final overrunQuota = _overrunQuota(r, day, end);
      if (quota == null || !_ruleActiveOn(r, day)) {
        overruns.add(Duration.zero);
        ledger.add(DayLedger.inactive(day));
        continue;
      }

      final unlocked = isRuleUnlocked(state, r, day);
      final carry = _carry(r.carryOver, (back) => overrunBack(i, back));
      final used = consumption(state, r, childId: childId, from: day, to: end);
      final available = pots.fold(Duration.zero, (sum, p) => sum + p.left);

      var deducted = Duration.zero;
      if (deduct) {
        // When the limit turns firm, the overruns of its window become a
        // debt, each one once, paid from the following days' time.
        var count = 0;
        for (var k = 1; k <= window && i - k >= 0; k++) {
          if (overruns[i - k] > hardThreshold) count++;
        }
        if (count >= hardDays) {
          for (var k = 1; k <= window && i - k >= 0; k++) {
            if (overruns[i - k] > Duration.zero && billed.add(i - k)) {
              debt += overruns[i - k];
            }
          }
        }
        // Extra time given is not taken by the debt.
        var room = quota - carry;
        if (room < Duration.zero) room = Duration.zero;
        deducted = debt < room ? debt : room;
        debt -= deducted;
      }

      var own = quota - carry - deducted;
      if (own < Duration.zero) own = Duration.zero;
      final balance = _balance(
        state,
        r,
        childId: childId,
        deviceId: isToday ? deviceId : null,
        from: day,
        to: end,
        own: own,
        savings: available,
        margin: (overrunQuota ?? quota) - own + available,
      );
      final allowance = balance.left + used;
      final extra = allowance - own;

      var drawn = Duration.zero;
      if (used > allowance) {
        // Still lifted: savings are only spent on what came before.
        var need =
            used -
            allowance -
            (unlocked ? balance.liftedExcess : Duration.zero);
        for (final p in pots) {
          if (need <= Duration.zero) break;
          final take = p.left < need ? p.left : need;
          p.left -= take;
          need -= take;
          drawn += take;
        }
        pots.removeWhere((p) => p.left <= Duration.zero);
      }

      // Overrun is measured against the nominal quota so that carry-overs
      // do not snowball, and against the most generous limit of the day.
      final over = overrunQuota == null ? Duration.zero : balance.overrun;
      overruns.add(over);

      // Savings: what is left of the day's quota, carry-over deducted,
      // bonuses excluded, within the optional cap on the balance.
      var saved = Duration.zero;
      if (keep > 0 && !isToday) {
        if (own > used) saved = own - used;
        if (cap != null) {
          // Pots that expire tonight do not count against the cap.
          final kept = pots
              .where((p) => p.index > i - keep)
              .fold(Duration.zero, (sum, p) => sum + p.left);
          final room = cap - kept;
          if (saved > room) saved = room > Duration.zero ? room : Duration.zero;
        }
        if (saved > Duration.zero) pots.add(_SavingsPot(i, saved));
      }

      ledger.add(
        DayLedger(
          day: day,
          active: true,
          unlocked: unlocked,
          quota: quota,
          bonus: balance.bonus,
          caughtUp: extra - balance.bonus,
          allowance: allowance,
          carriedIn: carry,
          deducted: deducted,
          consumed: used,
          savingsAvailable: available,
          savingsUsed: drawn,
          saved: saved,
          overrun: over,
          excused: overrunQuota == null ? Duration.zero : balance.excused,
        ),
      );
    }
    return ledger;
  }

  bool _ruleActiveOn(Rule r, DateTime day) =>
      _profileMatches(r, activeProfileId(config.profiles, day));

  static const _instant = Duration(microseconds: 1);

  /// The limit a day's overrun is measured against: the most generous of
  /// those in force from [day] to [end]; `null` when there was no limit
  /// for part of it.
  Duration? _overrunQuota(Rule r, DateTime day, DateTime end) {
    Duration? most;
    for (final q in r.dailyQuotasDuring(day, end)) {
      if (q == null) return null;
      if (most == null || q > most) most = q;
    }
    return most;
  }

  /// A day's overrun computed on its own (without savings), for days before
  /// the start of the simulation.
  Duration _standaloneOverrun(
    FamilyState state,
    Rule r,
    String childId,
    DateTime day,
  ) {
    final end = addDays(day, 1);
    final quota = _overrunQuota(r, day, end);
    if (quota == null || !_ruleActiveOn(r, day)) return Duration.zero;
    return _balance(
      state,
      r,
      childId: childId,
      from: day,
      to: end,
      own: quota,
    ).overrun;
  }

  /// Carry-over due for a day, from the previous days' overruns
  /// ([overrunBack] (1) = the day before).
  Duration _carry(
    CarryOverPolicy policy,
    Duration Function(int back) overrunBack,
  ) {
    switch (policy.mode) {
      case CarryOverMode.none:
        return Duration.zero;
      case CarryOverMode.nextDay:
        return overrunBack(1);
      case CarryOverMode.spread:
        var total = Duration.zero;
        for (var i = 1; i <= policy.days; i++) {
          final over = overrunBack(i).inMicroseconds;
          // Equal shares; the division remainder goes to the first day.
          var share = over ~/ policy.days;
          if (i == 1) share += over % policy.days;
          total += Duration(microseconds: share);
        }
        return total;
    }
  }

  DayLedger? _ledgerDay(
    FamilyState state,
    Rule r,
    String childId,
    DateTime day,
  ) {
    final d = dayOf(day);
    final ledger = dailyLedger(state, r, childId: childId, now: addDays(d, 1));
    for (final e in ledger) {
      if (sameDay(e.day, d)) return e;
    }
    return null;
  }

  /// Daily-limit overrun on a given day, beyond the nominal quota, bonuses
  /// and savings used. Zero when the rule has no daily limit or was not in
  /// force; what went over while it was lifted is left out.
  Duration dailyOverrun(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime day,
  }) => _ledgerDay(state, r, childId, day)?.overrun ?? Duration.zero;

  /// Share of past overruns deducted from [day].
  Duration carriedOver(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime day,
  }) {
    final ledger = dailyLedger(state, r, childId: childId, now: dayOf(day));
    return ledger.isEmpty ? Duration.zero : ledger.last.carriedIn;
  }

  /// Savings still available at [now], for display.
  Duration savingsLeft(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime now,
  }) {
    final ledger = dailyLedger(state, r, childId: childId, now: now);
    if (ledger.isEmpty) return Duration.zero;
    return ledger.last.savingsAvailable - ledger.last.savingsUsed;
  }

  /// Grace available today, taking hardening into account.
  Duration effectiveGrace(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime now,
  }) {
    final grace = r.grace;
    if (grace == null) return Duration.zero;
    final h = grace.hardening;
    if (h == null) return grace.length;
    final count = hardeningCount(state, r, childId: childId, now: now);
    return count >= h.days ? Duration.zero : grace.length;
  }

  /// Number of days whose overrun exceeded the hardening threshold, within
  /// its window (today excluded). Lets the UI warn before the limit turns
  /// firm.
  int hardeningCount(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime now,
  }) {
    final h = r.grace?.hardening;
    if (h == null) return 0;
    final ledger = dailyLedger(state, r, childId: childId, now: now);
    if (ledger.isEmpty) return 0;
    var count = 0;
    final last = ledger.length - 1;
    for (var i = 1; i <= h.window && last - i >= 0; i++) {
      if (ledger[last - i].overrun > h.threshold) count++;
    }
    return count;
  }

  /// The rule's mandatory-break state at [now].
  ///
  /// Use on all covered devices is merged (two devices at once = a single
  /// continuous session). Injected time is ignored. A gap at least as long
  /// as the break resets the counter.
  BreakStatus breakStatus(
    FamilyState state,
    Rule r, {
    required String childId,
    required DateTime now,
  }) {
    final policy = r.breakPolicy;
    if (policy == null ||
        policy.after <= Duration.zero ||
        policy.length <= Duration.zero) {
      return const BreakStatus(untilBreak: Duration(days: 365));
    }
    final from = now.subtract(_breakLookback);
    final parts = <Interval>[];
    for (final s in state.usage) {
      if (s.childId != childId ||
          s.isInjected ||
          !segmentCounts(r, s, forBreaks: true)) {
        continue;
      }
      final part = s.clip(from, now);
      if (part != null) parts.add(part);
    }

    var run = Duration.zero;
    DateTime? lastEnd;
    DateTime? breakUntil;
    for (final interval in mergeIntervals(parts)) {
      var start = interval.start;
      final end = interval.end;
      if (breakUntil != null) {
        if (!end.isAfter(breakUntil)) continue;
        if (start.isBefore(breakUntil)) start = breakUntil;
      }
      if (lastEnd != null && start.difference(lastEnd) >= policy.length) {
        run = Duration.zero;
      }
      while (true) {
        final need = policy.after - run;
        final available = end.difference(start);
        if (available < need) {
          run += available;
          lastEnd = end;
          break;
        }
        final reached = start.add(need);
        breakUntil = reached.add(policy.length);
        run = Duration.zero;
        lastEnd = breakUntil;
        if (!end.isAfter(breakUntil)) break;
        start = breakUntil;
      }
    }

    if (breakUntil != null && now.isBefore(breakUntil)) {
      return BreakStatus(breakUntil: breakUntil, untilBreak: Duration.zero);
    }
    if (lastEnd != null && now.difference(lastEnd) >= policy.length) {
      run = Duration.zero;
    }
    return BreakStatus(untilBreak: policy.after - run);
  }

  /// Nearest limit among quota (or grace), end of the time range and next
  /// break.
  (Duration?, Limiter?, String?) _tightest({
    required FamilyState state,
    required (Duration, String)? quota,
    required (Duration, String)? grace,
    required List<Rule> rules,
    required Map<Rule, BreakStatus> breaks,
    Map<Rule, Duration> opened = const {},
    List<(Duration, Limiter, String)> onTop = const [],
    required DateTime now,
  }) {
    Duration? best;
    Limiter? limiter;
    String? ruleId;

    void consider(Duration d, Limiter l, String id) {
      if (best == null || d < best!) {
        best = d;
        limiter = l;
        ruleId = id;
      }
    }

    if (quota != null) consider(quota.$1, Limiter.quota, quota.$2);
    if (grace != null) consider(grace.$1, Limiter.grace, grace.$2);
    for (final r in rules) {
      // Hours opened early or added by another rule included.
      final end = _hoursEnd(state, r, rules, now);
      if (end != null) {
        consider(end.$1.difference(now), Limiter.schedule, end.$2.id);
      }
    }
    for (final e in breaks.entries) {
      consider(e.value.untilBreak, Limiter.breakDue, e.key.id);
    }
    // Hours on top of a quota, then what is left of it.
    for (final (left, l, id) in onTop) {
      consider(left, l, id);
    }
    // Outside the hours, the extra time given then.
    for (final e in opened.entries) {
      consider(e.value, Limiter.quota, e.key.id);
    }
    return (best, limiter, ruleId);
  }

  /// Latest end; `null` when one of the blocks has no end.
  DateTime? _latestEnd(Iterable<DateTime?> ends) {
    DateTime? latest;
    for (final e in ends) {
      if (e == null) return null;
      if (latest == null || e.isAfter(latest)) latest = e;
    }
    return latest;
  }
}
