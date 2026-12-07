import 'task.dart';

class PlanBlock {
  const PlanBlock(
    this.start,
    this.end,
    this.title, {
    this.taskId,
    this.subtitle = '',
    this.part = 1,
  });
  final DateTime start, end;
  final String title, subtitle;
  final String? taskId;
  final int part;
  int get minutes => end.difference(start).inMinutes;
}

class EveningPlan {
  EveningPlan(List<PlanBlock> blocks, Map<String, int> unscheduledMinutes,
      {List<String> needsEstimates = const []})
      : blocks = List.unmodifiable(blocks),
        unscheduledMinutes = Map.unmodifiable(unscheduledMinutes),
        needsEstimates = List.unmodifiable(needsEstimates);
  final List<PlanBlock> blocks;
  final Map<String, int> unscheduledMinutes;
  final List<String> needsEstimates;
}

/// Deterministic, inspectable prioritization. Never extends the evening past 21:00.
class Planner {
  double score(StudyTask t, DateTime day, Set<String> tomorrowSubjects) {
    final due = t.due;
    // UTC calendar midnights avoid DST turning tomorrow into zero elapsed days.
    final days = due == null ? null : DateTime.utc(due.year, due.month, due.day)
        .difference(DateTime.utc(day.year, day.month, day.day)).inDays;
    return (days == null
            ? 0
            : days < 0
            ? 150
            : days == 0
            ? 120
            : days == 1
            ? 90
            : 60 / (days + 1)) +
        (t.weak ? 25 : 0) +
        t.difficulty * 4 +
        (tomorrowSubjects.contains(t.subject) ? 12 : 0) +
        10 / (t.remaining + 1);
  }

  EveningPlan generate(
    List<StudyTask> tasks,
    DateTime day, {
    DateTime? from,
    Set<String> tomorrowSubjects = const {},
    List<String> order = const [],
    Map<String, List<String>> dependencies = const {},
    Map<String, String> reasons = const {},
  }) {
    final start = DateTime(day.year, day.month, day.day, 16);
    final end = DateTime(day.year, day.month, day.day, 21);
    var cursor = from != null && from.isAfter(start) ? from : start;
    if (cursor.isAfter(end)) cursor = end;
    final active = tasks.where((t) => !t.done && t.kind != TaskKind.exam &&
        (t.scheduledFor == null || sameCalendarDay(t.scheduledFor!, day)) &&
        (t.deferredUntil == null ||
          !dayOnly(t.deferredUntil!).isAfter(dayOnly(day)))).toList();
    final needsEstimates = active.where((t) => t.remainingSeconds == 0)
        .map((t) => t.id).toList();
    final rank = <String, int>{};
    for (final id in order) {
      rank.putIfAbsent(id, () => rank.length);
    }
    final eligible = active.where((t) => t.remainingSeconds > 0).toList()
      ..sort((a, b) {
        final advice = (rank[a.id] ?? rank.length)
            .compareTo(rank[b.id] ?? rank.length);
        if (advice != 0) return advice;
        final priority = score(b, day, tomorrowSubjects)
            .compareTo(score(a, day, tomorrowSubjects));
        return priority != 0 ? priority : a.id.compareTo(b.id);
      });
    final byId = {for (final task in tasks) task.id: task};
    final remaining = {for (final t in eligible) t.id: t.remaining};
    final blocks = <PlanBlock>[];
    final fixed = [
      PlanBlock(
        DateTime(day.year, day.month, day.day, 18),
        DateTime(day.year, day.month, day.day, 18, 30),
        'Dinner',
        subtitle: 'Put your books away and enjoy your meal',
      ),
      PlanBlock(
        DateTime(day.year, day.month, day.day, 20, 40),
        end,
        'Free time',
        subtitle: 'Wind down at the end of the day',
      ),
    ];
    var studySinceBreak = 0;
    var restMinutes = 0;
    final parts = <String, int>{};
    while (cursor.isBefore(end)) {
      final active = fixed.where(
        (b) => !cursor.isBefore(b.start) && cursor.isBefore(b.end),
      );
      if (active.isNotEmpty) {
        final b = active.first;
        blocks.add(PlanBlock(cursor, b.end, b.title, subtitle: b.subtitle));
        cursor = b.end;
        studySinceBreak = 0;
        restMinutes = 0;
        continue;
      }
      final nextFixed = fixed.firstWhere(
        (b) => b.start.isAfter(cursor),
        orElse: () => PlanBlock(end, end, ''),
      );
      var boundary = nextFixed.start;
      DateTime windowTime(int minute) =>
          DateTime(day.year, day.month, day.day, 0, minute);
      StudyTask? task;
      for (final candidate in eligible) {
        if (remaining[candidate.id]! <= 0 ||
            !(dependencies[candidate.id] ?? const <String>[]).every((id) =>
              byId[id]?.done == true ||
              (remaining.containsKey(id) && remaining[id] == 0))) {
          continue;
        }
        // Reconsider priority at every opening window instead of skipping an
        // entire free period or studying through a later task's requested slot.
        final opening = candidate.windowStartMinute;
        if (opening != null) {
          final time = windowTime(opening);
          if (time.isAfter(cursor)) {
            if (time.isBefore(boundary)) boundary = time;
            continue;
          }
          if (!cursor.isBefore(windowTime(candidate.windowEndMinute!))) continue;
        }
        // Expiring windows precede unconstrained work. Ties preserve advice and
        // score order; unfinished prerequisites above still block the task.
        if (task == null || (candidate.windowEndMinute ?? 1440) <
            (task.windowEndMinute ?? 1440)) {
          task = candidate;
        }
      }
      final available = boundary.difference(cursor).inMinutes;
      // Unknown, deferred, exhausted, or cyclic prerequisites remain blocked;
      // advice never promotes them into an eligible task.
      if (available <= 0 || task == null) {
        blocks.add(
          PlanBlock(
            cursor,
            boundary,
            'Independent study / Free time',
            subtitle: 'Your time, your choice',
          ),
        );
        cursor = boundary;
        // Waiting is a real rest, not accumulated study time.
        restMinutes += available;
        if (restMinutes >= 10) studySinceBreak = 0;
        continue;
      }
      if (studySinceBreak >= 45) {
        final needed = 10 - restMinutes;
        final length = available < needed ? available : needed;
        final until = cursor.add(Duration(minutes: length));
        blocks.add(
          PlanBlock(
            cursor,
            until,
            'Take a break',
            subtitle: 'Look away, drink water, and stretch',
          ),
        );
        cursor = until;
        restMinutes += length;
        if (restMinutes >= 10) studySinceBreak = 0;
        continue;
      }
      final length = [
        remaining[task.id]!,
        45 - studySinceBreak,
        available,
        if (task.windowEndMinute != null)
          windowTime(task.windowEndMinute!).difference(cursor).inMinutes,
      ].reduce((a, b) => a < b ? a : b);
      final until = cursor.add(Duration(minutes: length));
      parts[task.id] = (parts[task.id] ?? 0) + 1;
      blocks.add(
        PlanBlock(
          cursor,
          until,
          task.title,
          taskId: task.id,
          part: parts[task.id]!,
          subtitle: reasons[task.id] ?? '${task.subject} · ${kindName(task.kind)}',
        ),
      );
      remaining[task.id] = remaining[task.id]! - length;
      studySinceBreak += length;
      restMinutes = 0;
      cursor = until;
    }
    return EveningPlan(
      blocks,
      Map.fromEntries(remaining.entries.where((e) => e.value > 0)),
      needsEstimates: needsEstimates,
    );
  }
}
