import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/domain/task.dart';

void main() {
  StudyTask task() => StudyTask(id: 'a', title: 'Read', subject: 'English',
    due: DateTime(2026, 11, 3), minutes: 30,
    deferredUntil: DateTime(2026, 11, 4), steps: ['Read notes']);

  test('Nullable copy fields can be cleared without changing the original', () {
    final original = task();
    final cleared = original.copyWith(due: null, deferredUntil: null);
    expect(cleared.due, isNull);
    expect(cleared.deferredUntil, isNull);
    expect(original.due, DateTime(2026, 11, 3));
    expect(original.copyWith(title: 'Edited').due, original.due);
    final timed = original.copyWith(dueTimeKnown: true);
    expect(timed.copyWith(due: null).dueTimeKnown, isFalse);
    final snapshot = StudySnapshot(coursesDate: DateTime(2026, 11, 3));
    expect(snapshot.copyWith(coursesDate: null).coursesDate, isNull);
    expect(snapshot.coursesDate, isNotNull);
  });

  test('Actual focus and remaining work are independent with ceiling minutes', () {
    final studied = task().copyWith(spentSeconds: 3600);
    expect(studied.remainingSeconds, 1800);
    expect(studied.done, isFalse);
    expect(studied.copyWith(remainingSeconds: 1).remaining, 1);
    expect(studied.copyWith(remainingSeconds: 61).remaining, 2);
    final legacy = task().toJson()..remove('remainingSeconds');
    legacy['spentSeconds'] = 65;
    final migrated = StudyTask.fromJson(legacy);
    expect(migrated.remainingSeconds, 1735);
    expect(migrated.remaining, 29);
    legacy['spentSeconds'] = 3600;
    expect(StudyTask.fromJson(legacy).remainingSeconds, 0);
    expect(StudyTask.fromJson(legacy).done, isFalse);
  });

  test('Date-only wire values preserve their written calendar date across offsets', () {
    final json = task().toJson();
    final dateOnly = StudyTask.fromJson({...json, 'due': '2026-11-03T00:00:00+08:00'});
    expect(dateOnly.due, DateTime(2026, 11, 3));
    expect(dateOnly.toJson()['due'], '2026-11-03');
    final timed = StudyTask.fromJson({...json, 'due': '2026-11-03T00:00:00+08:00',
      'dueTimeKnown': true});
    expect(timed.due!.toUtc(), DateTime.utc(2026, 11, 2, 16));
    expect(() => StudyTask.fromJson({...json, 'dueTimeKnown': true}), throwsFormatException);
  });

  test('Explicit malformed optional values are not treated as missing defaults', () {
    for (final entry in {'spentSeconds': null, 'done': null, 'weak': 'yes',
      'kind': 99, 'difficulty': 0, 'remainingSeconds': -1, 'steps': [1]}.entries) {
      expect(() => StudyTask.fromJson({...task().toJson(), entry.key: entry.value}),
        throwsFormatException);
    }
  });

  test('Calendar arithmetic handles month, year, and daylight-saving boundaries', () {
    expect(calendarDayAfter(DateTime(2026, 12, 31, 23)), DateTime(2027, 1, 1));
    expect(calendarDayAfter(DateTime(2028, 2, 28)), DateTime(2028, 2, 29));
    expect(calendarDayAfter(DateTime(2026, 3, 8)), DateTime(2026, 3, 9));
    expect(calendarDayAfter(DateTime(2026, 11, 1)), DateTime(2026, 11, 2));
  });

  test('Calendar fields round-trip and nullable fields can be independently cleared', () async {
    final original = task().copyWith(scheduledFor: DateTime(2026, 12, 31),
      windowStartMinute: 1080, windowEndMinute: 1140,
      editTargetId: 'source', editBaseHash: await taskEditHash(task()));
    final decoded = StudyTask.fromJson(original.toJson());
    expect(decoded.toJson(), original.toJson());
    expect(decoded.toJson()['scheduledFor'], '2026-12-31');
    final cleared = decoded.copyWith(scheduledFor: null,
      windowStartMinute: null, windowEndMinute: null, editTargetId: '', editBaseHash: '');
    expect(cleared.scheduledFor, isNull);
    expect(cleared.windowStartMinute, isNull);
    expect(cleared.windowEndMinute, isNull);
    expect(decoded.scheduledFor, DateTime(2026, 12, 31));
    expect(StudyTask.fromJson(cleared.toJson()).editTargetId, isEmpty);
  });

  test('Calendar windows and edit signatures reject partial or malformed records', () {
    for (final fields in <Map<String, dynamic>>[
      {'scheduledFor': '2026-02-30'},
      {'scheduledFor': '2026-11-03T00:00:00.000'},
      {'windowStartMinute': 960},
      {'windowEndMinute': 1200},
      {'windowStartMinute': -1, 'windowEndMinute': 60},
      {'windowStartMinute': 960, 'windowEndMinute': 960},
      {'windowStartMinute': 1200, 'windowEndMinute': 960},
      {'windowStartMinute': 0, 'windowEndMinute': 1441},
      {'windowStartMinute': 960.5, 'windowEndMinute': 1200},
      {'editTargetId': 'source'},
      {'editBaseHash': 'a' * 64},
      {'editTargetId': 'source', 'editBaseHash': 'bad'},
    ]) {
      expect(() => StudyTask.fromJson({...task().toJson(), ...fields}), throwsFormatException);
    }
    expect(StudyTask.fromJson({...task().toJson(),
      'windowStartMinute': 0, 'windowEndMinute': 1440}).windowEndMinute, 1440);
  });

  test('Old version 2 snapshots default only new optional fields without losing records', () {
    final json = StudySnapshot(tasks: [task()], drafts: [task().copyWith(id: 'draft')],
      adviceByDate: {'2026-11-02': PlanAdvice(order: ['a'], dependencies: {}, reasons: {},
        suggestions: [task().copyWith(id: 'suggestion', suggested: true)])}).toJson();
    void strip(Map<String, dynamic> item) {
      for (final field in ['scheduledFor', 'windowStartMinute', 'windowEndMinute',
        'editTargetId', 'editBaseHash']) {
        item.remove(field);
      }
    }
    strip((json['tasks'] as List).single as Map<String, dynamic>);
    strip((json['drafts'] as List).single as Map<String, dynamic>);
    strip((((json['adviceByDate'] as Map)['2026-11-02'] as Map)['suggestions'] as List)
      .single as Map<String, dynamic>);
    final migrated = StudySnapshot.fromJson(json);
    expect(migrated.tasks.single.scheduledFor, isNull);
    expect(migrated.tasks.single.editTargetId, isEmpty);
    expect(migrated.tasks.single.minutes, 30);
    expect(migrated.drafts.single.id, 'draft');
    expect(migrated.adviceByDate.values.single.suggestions.single.id, 'suggestion');
    (json['tasks'] as List).single.remove('remainingSeconds');
    expect(() => StudySnapshot.fromJson(json), throwsFormatException);
  });

  test('Edit signatures are stable and cover calendar, focus, estimate and source changes', () async {
    final original = task();
    final hash = await taskEditHash(original);
    expect(await taskEditHash(StudyTask.fromJson(original.toJson())), hash);
    for (final edited in [
      original.copyWith(scheduledFor: DateTime(2026, 11, 5)),
      original.copyWith(windowStartMinute: 960, windowEndMinute: 1020),
      original.copyWith(spentSeconds: 1),
      original.copyWith(remainingSeconds: 1),
      original.copyWith(minutes: 31),
      original.copyWith(title: 'Other'),
      original.copyWith(sourceQuote: 'New evidence'),
    ]) {
      expect(await taskEditHash(edited), isNot(hash));
    }
  });

  test('Confirmed records and planning suggestions cannot retain edit metadata', () async {
    final edit = task().copyWith(editTargetId: 'source', editBaseHash: await taskEditHash(task()));
    expect(() => StudySnapshot.fromJson(StudySnapshot(tasks: [edit]).toJson()),
      throwsFormatException);
    expect(() => PlanAdvice.fromJson(PlanAdvice(order: [], dependencies: {},
      reasons: {}, suggestions: [edit]).toJson()), throwsFormatException);
  });

  test('Unknown-duration exams serialize as zero without allowing zero-duration work', () {
    final json = {
      'id': 'exam', 'title': 'Math exam', 'subject': 'Math',
      'due': '2026-11-03', 'minutes': 0, 'kind': TaskKind.exam.index,
    };
    final event = StudyTask.fromJson(json);
    expect(event.minutes, 0);
    expect(event.remainingSeconds, 0);
    expect(event.spentSeconds, 0);
    final restored = StudySnapshot.fromJson(StudySnapshot(tasks: [event]).toJson());
    expect(restored.tasks.single.toJson(), event.toJson());
    for (final kind in TaskKind.values.where((kind) => kind != TaskKind.exam)) {
      expect(() => StudyTask.fromJson({...json, 'kind': kind.index}), throwsFormatException);
    }
    expect(() => StudyTask.fromJson({...json, 'minutes': -1}), throwsFormatException);
  });
}
