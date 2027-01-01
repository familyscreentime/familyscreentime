/// One-off actions: bonuses, blocks, day unlocks, family blocks.
library;

import 'calendar.dart';
import 'targets.dart';

/// Extra time granted to a child, to use from the moment it is given, even
/// when the time is already overrun (see [RuleEngine.remainingQuota]).
///
/// It targets either one rule ([ruleId]: the UI default, which offers the
/// limit currently blocking), or every rule of the child with exactly the
/// same app target ([appTarget]).
///
/// [deviceTarget] limits it to some of the child's devices (homework on
/// the PC once the day's time is used up): there, the limit allows that
/// much more time; elsewhere, only what was used of it on those devices
/// counts.
class Bonus {
  final String id;
  final String childId;
  final String? ruleId;
  final AppTarget? appTarget;
  final DeviceTarget deviceTarget;
  final Duration amount;
  final DateTime grantedAt;

  /// End of validity, usually midnight of the day it was granted.
  final DateTime validUntil;

  const Bonus.forRule({
    required this.id,
    required this.childId,
    required String this.ruleId,
    this.deviceTarget = const DeviceTarget.all(),
    required this.amount,
    required this.grantedAt,
    required this.validUntil,
  }) : appTarget = null;

  const Bonus.forTarget({
    required this.id,
    required this.childId,
    required AppTarget this.appTarget,
    this.deviceTarget = const DeviceTarget.all(),
    required this.amount,
    required this.grantedAt,
    required this.validUntil,
  }) : ruleId = null;

  bool isValidAt(DateTime t) => t.isBefore(validUntil);

  /// Given for every device of the child.
  bool get onAllDevices => deviceTarget == const DeviceTarget.all();
}

/// Temporary block of a target, a device, a device group or the whole child,
/// until [until] (`null`: until explicitly lifted, which produces a new
/// version with [until] set).
///
/// A [voluntary] block is a break the child chose to take: it blocks the
/// same way, and only the wording differs.
///
/// [message]: a few words from the parent shown with the block ("Dinner's
/// ready!").
class TemporaryBlock {
  final String id;
  final String childId;
  final AppTarget appTarget;
  final DeviceTarget deviceTarget;
  final DateTime from;
  final DateTime? until;
  final bool voluntary;
  final String? message;

  const TemporaryBlock({
    required this.id,
    required this.childId,
    this.appTarget = const AppTarget.all(),
    this.deviceTarget = const DeviceTarget.all(),
    required this.from,
    this.until,
    this.voluntary = false,
    this.message,
  });

  /// The same block, ending at [end].
  TemporaryBlock endingAt(DateTime end) => TemporaryBlock(
    id: id,
    childId: childId,
    appTarget: appTarget,
    deviceTarget: deviceTarget,
    from: from,
    until: end,
    voluntary: voluntary,
    message: message,
  );

  bool isActiveAt(DateTime t) =>
      !t.isBefore(from) && (until == null || t.isBefore(until!));
}

/// Restrictions (schedules, quotas, breaks) lifted until midnight.
/// Usage is still recorded but produces no overrun from then on; what was
/// over the limit before stays an overrun.
///
/// With [appTarget], only the child's rules with exactly that app target
/// are lifted ("All": total screen time, its hours included); the others
/// still apply. Without it, every rule is.
///
/// Put back before midnight, the restrictions apply again: the lift is then
/// replaced by a [PastLift].
class DayUnlock {
  final String id;
  final String childId;
  final DateTime day;
  final AppTarget? appTarget;

  /// When they were lifted (`null` before 0.34: taken as the whole day).
  final DateTime? from;

  DayUnlock({
    required this.id,
    required this.childId,
    required DateTime day,
    this.appTarget,
    this.from,
  }) : day = dayOf(day);

  bool coversDay(DateTime t) => sameDay(day, t);
}

/// Restrictions lifted from [from] to [until], then put back. The time used
/// meanwhile still counts, but what went over the limit then was allowed: it
/// is no overrun for the following days.
///
/// Apart from [DayUnlock], which older versions take as lifted until
/// midnight.
class PastLift {
  final String id;
  final String childId;

  /// The rules lifted, as for [DayUnlock.appTarget].
  final AppTarget? appTarget;
  final DateTime from;
  final DateTime until;

  const PastLift({
    required this.id,
    required this.childId,
    this.appTarget,
    required this.from,
    required this.until,
  });
}

/// A rule's hours opened early by the parent, from [from] to [until]: the
/// rule's schedule does not apply meanwhile (its time limits still do).
class HoursUnlock {
  final String id;
  final String childId;
  final String ruleId;
  final DateTime from;
  final DateTime until;

  const HoursUnlock({
    required this.id,
    required this.childId,
    required this.ruleId,
    required this.from,
    required this.until,
  });

  bool isActiveAt(DateTime t) => !t.isBefore(from) && t.isBefore(until);
}

/// Block of every device of every child.
class FamilyBlock {
  final String id;
  final DateTime from;
  final DateTime? until;

  const FamilyBlock({required this.id, required this.from, this.until});

  bool isActiveAt(DateTime t) =>
      !t.isBefore(from) && (until == null || t.isBefore(until!));
}
