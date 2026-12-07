import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/domain/task.dart';
import 'package:studyorbit/domain/planner.dart';
import 'package:studyorbit/domain/parser.dart';

void main() {
  final day = DateTime(2026, 11, 2);
  StudyTask task(String id, int minutes, {int due = 1, bool weak = false}) =>
      StudyTask(
        id: id,
        title: id,
        subject: 'Math',
        due: day.add(Duration(days: due)),
        minutes: minutes,
        weak: weak,
      );
  test('Evening stays contiguous in bounds, reserves dinner and leisure, and accounts for overflow', () {
    final tasks = [task('a', 600), task('b', 200)];
    final plan = Planner().generate(tasks, day);
    expect(plan.blocks.first.start, DateTime(2026, 11, 2, 16));
    expect(plan.blocks.last.end, DateTime(2026, 11, 2, 21));
    for (var i = 0; i < plan.blocks.length; i++) {
      final b = plan.blocks[i];
      expect(b.minutes, greaterThan(0));
      if (b.taskId != null) expect(b.minutes, lessThanOrEqualTo(45));
      if (i > 0) expect(b.start, plan.blocks[i - 1].end);
    }
    expect(plan.blocks.singleWhere((b) => b.title == 'Dinner').minutes, 30);
    expect(plan.blocks.singleWhere((b) => b.title == 'Free time').minutes, 20);
    final scheduled = plan.blocks
        .where((b) => b.taskId != null)
        .fold<int>(0, (a, b) => a + b.minutes);
    expect(
      scheduled + plan.unscheduledMinutes.values.fold<int>(0, (a, b) => a + b),
      800,
    );
  });
  test('Urgent deadlines outrank distant tasks and weak subjects win equal deadlines', () {
    final plan = Planner().generate([
      task('far', 30, due: 10, weak: true),
      task('normal', 30),
      task('weak', 30, weak: true),
      task('today', 30, due: 0),
    ], day);
    expect(
      plan.blocks
          .where((b) => b.taskId != null)
          .map((b) => b.taskId)
          .toSet()
          .take(3),
      ['today', 'weak', 'normal'],
    );
  });
  test('Completed and deferred tasks do not enter tonight; recorded study reduces duration', () {
    final complete = task('done', 30).copyWith(done: true);
    final deferred = task('later', 30)
        .copyWith(deferredUntil: calendarDayAfter(day));
    final active = task('active', 30)
        .copyWith(spentSeconds: 600, remainingSeconds: 1200);
    final plan = Planner().generate([complete, deferred, active], day);
    expect(
      plan.blocks.where((b) => b.taskId != null).map((b) => b.taskId).toSet(),
      {'active'},
    );
    expect(
      plan.blocks
          .where((b) => b.taskId == 'active')
          .fold<int>(0, (a, b) => a + b.minutes),
      20,
    );
  });
  test('Replanning during dinner preserves remaining dinner and never schedules in the past', () {
    final from = DateTime(2026, 11, 2, 18, 15);
    final plan = Planner().generate([task('a', 120)], day, from: from);
    expect(plan.blocks.first.start, from);
    expect(plan.blocks.first.title, 'Dinner');
    expect(plan.blocks.first.minutes, 15);
    expect(plan.blocks.every((b) => !b.start.isBefore(from)), isTrue);
  });
  test('After 21:00 all unfinished minutes are reported', () {
    final plan = Planner().generate(
      [task('a', 70)],
      day,
      from: DateTime(2026, 11, 2, 22),
    );
    expect(plan.blocks, isEmpty);
    expect(plan.unscheduledMinutes, {'a': 70});
  });
  test('Tomorrow courses influence equal priority tasks', () {
    final english = task('eng', 30).copyWith(subject: 'English');
    final math = task('math', 30);
    final plan = Planner().generate(
      [math, english],
      day,
      tomorrowSubjects: {'English'},
    );
    expect(plan.blocks.first.taskId, 'eng');
  });
  test('Draft extraction recognizes dates, types and minutes, and keeps duplicate IDs unique', () {
    final drafts = parseDrafts('数学 今天订正 45分钟\n物理 后天考试 90分钟\n英语 预习\n英语 预习', day);
    expect(drafts.length, 4);
    expect(drafts[0].scheduledFor, day);
    expect(drafts[0].due, isNull);
    expect(drafts[0].minutes, 45);
    expect(drafts[0].kind, TaskKind.review);
    expect(drafts[1].due, day.add(const Duration(days: 2)));
    expect(drafts[1].steps, isNotEmpty);
    expect(drafts[2].kind, TaskKind.preview);
    expect(drafts[2].minutes, 30);
    expect(drafts.map((t) => t.id).toSet().length, 4);
  });

  test(
    'English task input recognizes relative dates, subjects and task types',
    () {
      final drafts = parseDrafts(
        'Math review today, 45 mins\n'
        'Physics exam the day after tomorrow, 90 minutes\n'
        'English preview tomorrow, 20 min\n'
        'Chemistry corrections 11/5, 30 minutes',
        day,
      );
      expect(drafts.map((t) => t.subject), [
        'Math',
        'Physics',
        'English',
        'Chemistry',
      ]);
      expect(drafts.map((t) => t.kind), [
        TaskKind.review,
        TaskKind.exam,
        TaskKind.preview,
        TaskKind.review,
      ]);
      expect(drafts.map((t) => t.due), [
        null,
        day.add(const Duration(days: 2)),
        null,
        null,
      ]);
      expect(drafts.map((t) => t.scheduledFor), [
        day,
        null,
        day.add(const Duration(days: 1)),
        DateTime(2026, 11, 5),
      ]);
      expect(drafts.map((t) => t.minutes), [45, 90, 20, 30]);
      expect(drafts[1].steps.first, 'Gather instructions and materials');
    },
  );

  test('Unknown dates and exhausted unfinished tasks remain explicit', () {
    final unknown = task('unknown', 20).copyWith(due: null);
    final exhausted = task('estimate', 20).copyWith(remainingSeconds: 0);
    final plan = Planner().generate([unknown, exhausted], day);
    expect(plan.blocks.where((block) => block.taskId != null)
        .map((block) => block.taskId), ['unknown']);
    expect(plan.needsEstimates, ['estimate']);
    expect(exhausted.done, isFalse);
  });

  test('Advice cannot bypass prerequisites or protected periods', () {
    final plan = Planner().generate([task('a', 70), task('b', 30)], day,
      order: ['b', 'a'], dependencies: {'b': ['a']}, reasons: {'b': 'After practice'});
    final blocks = plan.blocks.where((block) => block.taskId != null).toList();
    expect(blocks.first.taskId, 'a');
    final dependent = blocks.firstWhere((block) => block.taskId == 'b');
    expect(dependent.subtitle, 'After practice');
    expect(blocks.where((block) => block.taskId == 'a')
        .every((block) => !block.end.isAfter(dependent.start)), isTrue);
    for (final block in blocks) {
      expect(block.start.hour, greaterThanOrEqualTo(16));
      expect(block.end.isAfter(DateTime(2026, 11, 2, 21)), isFalse);
      expect(block.start.isBefore(DateTime(2026, 11, 2, 18, 30)) &&
          block.end.isAfter(DateTime(2026, 11, 2, 18)), isFalse);
      expect(block.end.isAfter(DateTime(2026, 11, 2, 20, 40)), isFalse);
    }
  });

  test('Ineligible and cyclic dependencies never become available', () {
    final deferred = task('a', 20).copyWith(deferredUntil: calendarDayAfter(day));
    expect(Planner().generate([deferred, task('b', 20)], day,
      dependencies: {'b': ['a']}).unscheduledMinutes, {'b': 20});
    final cyclic = Planner().generate([task('a', 20), task('b', 20)], day,
      dependencies: {'a': ['b'], 'b': ['a']});
    expect(cyclic.blocks.where((block) => block.taskId != null), isEmpty);
    expect(cyclic.unscheduledMinutes, {'a': 20, 'b': 20});
  });

  test('Basic parsing never invents a due date or turns question ranges into dates', () {
    final drafts = parseDrafts('Math questions 1-8\nHistory essay\nPhysics 2026-02-30', day);
    expect(drafts.every((task) => task.due == null), isTrue);
    expect(parseDrafts('Math tomorrow', DateTime(2026, 12, 31)).single.due,
      DateTime(2027, 1, 1));
    expect(parseDrafts('Math the day after tomorrow', DateTime(2026, 2, 28)).single.due,
      DateTime(2026, 3, 2));
  });

  test('Date-only deadlines remain date-only and clocks require a known date', () {
    final tasks = parseDrafts('Math 11/5\nEnglish tomorrow 14:30\nPhysics at 14:30', day);
    expect(tasks[0].dueTimeKnown, isFalse);
    expect(tasks[0].toJson()['due'], '2026-11-05');
    expect(tasks[1].due, DateTime(2026, 11, 3, 14, 30));
    expect(tasks[1].dueTimeKnown, isTrue);
    expect(tasks[2].due, isNull);
  });

  test('Exam events never consume capacity or request work estimates', () {
    final plan = Planner().generate([
      task('exam', 600, due: 0).copyWith(kind: TaskKind.exam),
      task('exhausted-exam', 30).copyWith(kind: TaskKind.exam, remainingSeconds: 0),
      StudyTask.fromJson({
        'id': 'unknown-duration-exam', 'title': 'Math exam', 'subject': 'Math',
        'due': calendarDateKey(day), 'minutes': 0, 'kind': TaskKind.exam.index,
      }),
      task('study', 30),
    ], day, order: ['exam', 'study']);
    expect(plan.blocks.where((block) => block.taskId != null)
      .map((block) => block.taskId), ['study']);
    expect(plan.unscheduledMinutes, isEmpty);
    expect(plan.needsEstimates, isEmpty);
  });

  test('Desired dates are exact calendar days rather than deadlines or backlog', () {
    final requested = task('review', 30).copyWith(scheduledFor: calendarDayAfter(day),
      windowStartMinute: 19 * 60, windowEndMinute: 20 * 60);
    for (final other in [day, calendarDayAfter(day, 2)]) {
      final plan = Planner().generate([requested], other);
      expect(plan.blocks.where((block) => block.taskId != null), isEmpty);
      expect(plan.unscheduledMinutes, isEmpty);
    }
    final plan = Planner().generate([requested], calendarDayAfter(day));
    final block = plan.blocks.singleWhere((block) => block.taskId == 'review');
    expect(block.start, DateTime(2026, 11, 3, 19));
    expect(block.minutes, 30);
    expect(requested.due, calendarDayAfter(day));
    final yearEnd = task('year-end', 30).copyWith(scheduledFor: DateTime(2027, 1, 1));
    expect(Planner().generate([yearEnd], DateTime(2026, 12, 31))
      .blocks.where((block) => block.taskId != null), isEmpty);
    expect(Planner().generate([yearEnd], DateTime(2027, 1, 1))
      .blocks.first.taskId, 'year-end');
  });

  test('Chronological windows neither skip later work nor leak outside their bounds', () {
    final early = task('early', 20).copyWith(windowStartMinute: 17 * 60,
      windowEndMinute: 17 * 60 + 20);
    final late = task('late', 30).copyWith(windowStartMinute: 19 * 60,
      windowEndMinute: 19 * 60 + 30);
    final plan = Planner().generate([late, early], day, order: ['late', 'early']);
    final work = plan.blocks.where((block) => block.taskId != null).toList();
    expect(work.map((block) => block.taskId), ['early', 'late']);
    expect(work.first.start, DateTime(2026, 11, 2, 17));
    expect(work.last.start, DateTime(2026, 11, 2, 19));
    expect(plan.unscheduledMinutes, isEmpty);
    for (var i = 1; i < plan.blocks.length; i++) {
      expect(plan.blocks[i].start, plan.blocks[i - 1].end);
      expect(plan.blocks[i].minutes, greaterThan(0));
    }
  });

  test('Opening and expiring windows preempt unconstrained higher-ranked work', () {
    final urgent = task('urgent', 600, due: 0);
    final slot = task('slot', 15).copyWith(windowStartMinute: 16 * 60 + 20,
      windowEndMinute: 16 * 60 + 35);
    final plan = Planner().generate([urgent, slot], day, order: ['urgent', 'slot']);
    final slotBlock = plan.blocks.singleWhere((block) => block.taskId == 'slot');
    expect(slotBlock.start, DateTime(2026, 11, 2, 16, 20));
    expect(slotBlock.end, DateTime(2026, 11, 2, 16, 35));
    expect(plan.blocks.first.minutes, 20);
    expect(plan.unscheduledMinutes.containsKey('slot'), isFalse);
    final overlapping = Planner().generate([
      task('wide', 30).copyWith(windowStartMinute: 960, windowEndMinute: 1020),
      task('narrow', 15).copyWith(windowStartMinute: 960, windowEndMinute: 975),
    ], day, order: ['wide', 'narrow']);
    expect(overlapping.blocks.first.taskId, 'narrow');
    expect(overlapping.unscheduledMinutes, isEmpty);
  });

  test('Window overflow respects protected periods, breaks and replan start', () {
    final window = task('window', 120).copyWith(windowStartMinute: 17 * 60 + 45,
      windowEndMinute: 19 * 60);
    final plan = Planner().generate([window], day);
    final work = plan.blocks.where((block) => block.taskId != null).toList();
    expect(work.map((block) => block.minutes), [15, 30]);
    expect(plan.unscheduledMinutes, {'window': 75});
    final after = Planner().generate([window], day, from: DateTime(2026, 11, 2, 18, 45));
    expect(after.blocks.first.minutes, 15);
    expect(after.unscheduledMinutes, {'window': 105});
    final expired = Planner().generate([window], day, from: DateTime(2026, 11, 2, 19));
    expect(expired.blocks.where((block) => block.taskId != null), isEmpty);
    expect(expired.unscheduledMinutes, {'window': 120});
    final dinnerOnly = task('dinner-only', 30).copyWith(
      windowStartMinute: 1080, windowEndMinute: 1110);
    final late = task('late', 30).copyWith(windowStartMinute: 1230, windowEndMinute: 1440);
    final clipped = Planner().generate([dinnerOnly, late], day);
    expect(clipped.blocks.where((block) => block.taskId == 'late').single.minutes, 10);
    expect(clipped.unscheduledMinutes, {'dinner-only': 30, 'late': 20});
  });

  test('Window priority cannot bypass unfinished prerequisites or mandatory rest', () {
    final first = task('first', 45);
    final second = task('second', 15).copyWith(windowStartMinute: 16 * 60 + 45,
      windowEndMinute: 17 * 60 + 10);
    final plan = Planner().generate([first, second], day,
      order: ['second', 'first'], dependencies: {'second': ['first']});
    final work = plan.blocks.where((block) => block.taskId != null).toList();
    expect(work.first.taskId, 'first');
    expect(work.last.start, DateTime(2026, 11, 2, 16, 55));
    expect(plan.blocks.any((block) => block.title == 'Take a break' && block.minutes == 10), isTrue);
    expect(plan.unscheduledMinutes, isEmpty);
    final blocked = Planner().generate([
      first.copyWith(scheduledFor: calendarDayAfter(day)), second,
    ], day, dependencies: {'second': ['first']});
    expect(blocked.blocks.where((block) => block.taskId != null), isEmpty);
    expect(blocked.unscheduledMinutes, {'second': 15});
    final crossing = Planner().generate([
      task('before', 45),
      task('at-break', 15).copyWith(windowStartMinute: 16 * 60 + 50,
        windowEndMinute: 17 * 60 + 10),
    ], day, order: ['before', 'at-break']);
    expect(crossing.blocks.where((block) => block.taskId == 'at-break').single.start,
      DateTime(2026, 11, 2, 16, 55));
    final crossingWork = crossing.blocks.where((block) => block.taskId != null).toList();
    expect(crossingWork.last.start.difference(crossingWork.first.end).inMinutes, 10);
  });
}
