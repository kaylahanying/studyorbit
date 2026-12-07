import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:studyorbit/data/local_repository.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/domain/task.dart';
import 'package:studyorbit/services/hosted_ai.dart';
import 'package:studyorbit/services/study_controller.dart';

class MemoryRepository extends LocalRepository {
  MemoryRepository([StudySnapshot? initial]) : saved = initial ?? StudySnapshot();
  StudySnapshot saved;
  bool failSave = false, failLoad = false;
  int writes = 0;
  Completer<void>? saveGate;
  Object? deleteError;
  Completer<void>? deleteGate;
  @override
  Future<StudySnapshot> load() async {
    if (failLoad) throw const RepositoryException('corrupt', 'Cannot read saved records.');
    return saved;
  }
  @override
  Future<void> save(StudySnapshot snapshot) async {
    writes++;
    final gate = saveGate;
    saveGate = null;
    if (gate != null) await gate.future;
    if (failSave) throw const RepositoryException('save_failed', 'Storage is full.');
    saved = snapshot;
  }
  @override
  Future<void> replace(StudySnapshot snapshot) => save(snapshot);
  @override
  Future<void> deleteAll() async {
    saved = StudySnapshot();
    if (deleteGate != null) await deleteGate!.future;
    if (deleteError != null) throw deleteError!;
  }
  @override
  Future<void> close() async {}
}

class OfflineGateway extends HostedAiGateway {
  OfflineGateway() : super(origin: Uri.parse('https://example.invalid'));
  bool signedOut = false;
  @override
  Future<void> signOut() async {
    signedOut = true;
    throw const HostedAiException('network', 'Offline');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final day = DateTime(2026, 11, 2);
  StudyTask task(String id, {int remaining = 1800}) => StudyTask(id: id,
    title: id, subject: 'Math', due: null, minutes: 30, remainingSeconds: remaining);
  late MemoryRepository repository;
  late OfflineGateway gateway;
  late StudyController controller;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    repository = MemoryRepository();
    gateway = OfflineGateway();
    controller = StudyController(repository: repository, gateway: gateway);
    await controller.load();
  });
  tearDown(() {
    controller.dispose();
    gateway.close();
  });

  test('Failed save publishes no task, draft removal, or activity', () async {
    await controller.saveDrafts([task('a')]);
    final before = controller.snapshot;
    repository.failSave = true;
    await expectLater(controller.add([task('a')]), throwsA(isA<RepositoryException>()));
    expect(identical(controller.snapshot, before), isTrue);
    expect(controller.tasks, isEmpty);
    expect(controller.drafts.single.id, 'a');
    expect(controller.history, isEmpty);
    expect(controller.error, 'Storage is full.');
    repository.failSave = false;
    await controller.add([task('a')]);
    expect(controller.tasks.single.id, 'a');
    expect(controller.drafts, isEmpty);
    expect(controller.error, isNull);
  });

  test('Queued writes compose on committed state and do not publish early', () async {
    final gate = Completer<void>();
    repository.saveGate = gate;
    final first = controller.add([task('a')]);
    final second = controller.updateCourses({'Physics'}, calendarDayAfter(day));
    await Future<void>.delayed(Duration.zero);
    expect(controller.tasks, isEmpty);
    expect(controller.tomorrowSubjects, isEmpty);
    expect(controller.busy, isTrue);
    gate.complete();
    await Future.wait([first, second]);
    expect(controller.tasks.single.id, 'a');
    expect(controller.tomorrowSubjects, {'Physics'});
    expect(repository.saved.tasks.single.id, 'a');
    expect(repository.saved.tomorrowSubjects, {'Physics'});
    expect(controller.busy, isFalse);
  });

  test('A busy-state listener cannot bypass mutation serialization', () async {
    final gate = Completer<void>();
    repository.saveGate = gate;
    Future<void>? reentrant;
    var queued = false;
    void listener() {
      if (!queued && controller.busy) {
        queued = true;
        reentrant = controller.updateCourses({'English'}, calendarDayAfter(day));
      }
    }
    controller.addListener(listener);
    final first = controller.add([task('a')]);
    await Future<void>.delayed(Duration.zero);
    expect(repository.writes, 1);
    gate.complete();
    await first;
    await reentrant;
    controller.removeListener(listener);
    expect(controller.tasks.single.id, 'a');
    expect(controller.tomorrowSubjects, {'English'});
    expect(repository.saved.tasks.single.id, 'a');
  });

  test('A failed queued operation does not poison later mutations', () async {
    final first = controller.add([task('a'), task('a')]);
    final second = controller.add([task('b')]);
    await expectLater(first, throwsA(isA<RepositoryException>()));
    await second;
    expect(controller.tasks.map((task) => task.id), ['b']);
  });

  test('Load failure retains prior snapshot and blocks accidental overwrite', () async {
    await controller.add([task('a')]);
    final before = controller.snapshot;
    repository.failLoad = true;
    await controller.load();
    expect(identical(controller.snapshot, before), isTrue);
    final writes = repository.writes;
    await expectLater(controller.add([task('b')]), throwsA(isA<RepositoryException>()));
    expect(repository.writes, writes);
    repository.failLoad = false;
    await controller.load();
    await controller.add([task('b')]);
    expect(controller.tasks.length, 2);
  });

  test('Focus retries atomically count actual seconds exactly once', () async {
    await controller.add([task('a', remaining: 60)]);
    Future<void> record() => controller.recordFocus(recordId: 'segment', taskId: 'a',
      seconds: 90, startedAt: day, endedAt: day.add(const Duration(seconds: 120)));
    final before = controller.snapshot;
    repository.failSave = true;
    await expectLater(record(), throwsA(isA<RepositoryException>()));
    expect(identical(controller.snapshot, before), isTrue);
    expect(controller.focusRecords, isEmpty);
    expect(controller.tasks.single.spentSeconds, 0);
    repository.failSave = false;
    await Future.wait([record(), record()]);
    expect(controller.focusRecords.length, 1);
    expect(controller.tasks.single.spentSeconds, 90);
    expect(controller.tasks.single.remainingSeconds, 0);
    expect(controller.tasks.single.done, isFalse);
    expect(controller.planFor(day).needsEstimates, ['a']);
    final writes = repository.writes;
    await record();
    expect(repository.writes, writes);
    await expectLater(controller.recordFocus(recordId: 'segment', taskId: 'a',
      seconds: 60, startedAt: day, endedAt: day.add(const Duration(seconds: 120))),
      throwsA(isA<RepositoryException>()));
    expect(controller.tasks.single.spentSeconds, 90);
  });

  test('Focus cannot exceed wall time and feed deletion retains actual time and ids', () async {
    await controller.add([task('a')]);
    await expectLater(controller.recordFocus(recordId: 'bad', taskId: 'a',
      seconds: 61, startedAt: day, endedAt: day.add(const Duration(minutes: 1))),
      throwsA(isA<FormatException>()));
    Future<void> record() => controller.recordFocus(recordId: 'valid', taskId: 'a',
      seconds: 60, startedAt: day, endedAt: day.add(const Duration(minutes: 1)));
    await record();
    await controller.clearHistory();
    await record();
    expect(controller.history, isEmpty);
    expect(controller.tasks.single.spentSeconds, 60);
    expect(controller.focusRecords.length, 1);
    await controller.saveTask(controller.tasks.single.copyWith(remainingSeconds: 2400, spentSeconds: 0));
    expect(controller.tasks.single.spentSeconds, 60);
    expect(controller.tasks.single.remainingSeconds, 2400);
  });

  test('Stale task references cannot undo another toggle', () async {
    await controller.add([task('a')]);
    final stale = controller.tasks.single;
    await Future.wait([controller.toggle(stale), controller.toggle(stale)]);
    expect(controller.tasks.single.done, isFalse);
  });

  test('Draft edits upsert, and confirmation removes only selected ids', () async {
    await controller.saveDrafts([task('a'), task('b')]);
    await controller.saveDrafts([task('a').copyWith(title: 'Edited')]);
    expect(controller.drafts.length, 2);
    expect(controller.drafts.first.title, 'Edited');
    await controller.add([controller.drafts.first]);
    expect(controller.tasks.single.title, 'Edited');
    expect(controller.drafts.single.id, 'b');
    expect(() => controller.tasks.add(task('illegal')), throwsUnsupportedError);
    expect(() => controller.tasks.first.steps.add('illegal'), throwsUnsupportedError);
  });

  test('Dated courses apply only to their exact calendar tomorrow', () async {
    repository.saved = StudySnapshot(tomorrowSubjects: {'Math'});
    await controller.load();
    expect(controller.tomorrowSubjects, {'Math'});
    expect(controller.effectiveTomorrowSubjects(day), isEmpty);
    await controller.updateCourses({'Physics'}, DateTime(2026, 11, 3, 17));
    expect(controller.coursesDate, DateTime(2026, 11, 3));
    expect(controller.effectiveTomorrowSubjects(day), {'Physics'});
    expect(controller.effectiveTomorrowSubjects(calendarDayAfter(day)), isEmpty);
    await controller.updateCourses({'English'}, DateTime(2027, 1, 1));
    expect(controller.effectiveTomorrowSubjects(DateTime(2026, 12, 31)), {'English'});
  });

  test('Advice persists dependencies and deduplicates suggested fingerprints', () async {
    await controller.add([task('a'), task('b')]);
    PlanAdvice advice(String id) => PlanAdvice(order: ['b', 'a'],
      dependencies: {'b': ['a']}, reasons: {'b': 'After a'},
      suggestions: [task(id).copyWith(title: 'Review feedback', suggested: true)]);
    await controller.applyAdvice(day, advice('suggestion-1'), basedOn: controller.snapshot);
    await controller.applyAdvice(day, advice('suggestion-2'), basedOn: controller.snapshot);
    expect(controller.drafts.length, 1);
    expect(controller.drafts.single.suggested, isTrue);
    expect(controller.tasks.length, 2);
    expect(controller.planFor(day).blocks.first.taskId, 'a');
    final reopened = StudyController(repository: repository, gateway: gateway);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.planFor(day).blocks.first.taskId, 'a');
    expect(reopened.snapshot.adviceByDate.containsKey('2026-11-02'), isTrue);
    final before = controller.snapshot;
    await expectLater(controller.applyAdvice(day, PlanAdvice(order: ['missing'],
      dependencies: {}, reasons: {}, suggestions: []), basedOn: controller.snapshot), throwsA(isA<RepositoryException>()));
    expect(identical(controller.snapshot, before), isTrue);
  });

  test('Failed backup replacement preserves the prior committed library', () async {
    await controller.add([task('a')]);
    final before = controller.snapshot;
    repository.failSave = true;
    await expectLater(controller.restoreBackup(StudySnapshot(tasks: [task('b')])),
      throwsA(isA<RepositoryException>()));
    expect(identical(controller.snapshot, before), isTrue);
    expect(repository.saved.tasks.single.id, 'a');
  });

  test('Offline session failure does not prevent local erasure and is visible', () async {
    await controller.add([task('a')]);
    await controller.clear();
    expect(gateway.signedOut, isTrue);
    expect(controller.tasks, isEmpty);
    expect(repository.saved.tasks, isEmpty);
    expect(controller.error, contains('hosted session could not be ended'));
  });

  for (final error in <Object>[
    const RepositoryException('delete_failed', 'Partial deletion'),
    StateError('Unexpected deletion failure'),
  ]) {
    test('Partial clear blocks queued writes and reload until deletion is retried: ${error.runtimeType}', () async {
      await controller.add([task('erased')]);
      final gate = Completer<void>();
      repository.deleteGate = gate;
      repository.deleteError = error;
      final clearing = expectLater(controller.clear(), throwsA(isA<RepositoryException>()));
      final writing = expectLater(controller.add([task('queued')]), throwsA(isA<RepositoryException>()));
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await Future.wait([clearing, writing]);
      final writes = repository.writes;
      expect(repository.saved.tasks, isEmpty);
      await controller.load();
      await expectLater(controller.add([task('later')]), throwsA(isA<RepositoryException>()));
      expect(repository.writes, writes);
      expect(repository.saved.tasks, isEmpty);
      repository.deleteError = null;
      await controller.clear();
      await controller.add([task('fresh')]);
      expect(repository.saved.tasks.single.id, 'fresh');
      expect(controller.tasks.single.id, 'fresh');
    });
  }

  test('Explicit backup recovery can unlock editing after partial erasure', () async {
    await controller.add([task('old')]);
    repository.deleteError = StateError('Partial deletion');
    await expectLater(controller.clear(), throwsA(isA<RepositoryException>()));
    await controller.restoreBackup(StudySnapshot(tasks: [task('restored')]));
    await controller.add([task('new')]);
    expect(repository.saved.tasks.map((item) => item.id), ['restored', 'new']);
  });

  for (final change in <String, StudyTask Function(StudyTask)>{
    'deadline': (item) => item.copyWith(due: DateTime(2026, 11, 2, 17), dueTimeKnown: true),
    'remaining time': (item) => item.copyWith(remainingSeconds: 60),
    'priority': (item) => item.copyWith(weak: true, difficulty: 4),
    'prerequisite steps': (item) => item.copyWith(steps: ['Complete b first']),
  }.entries) {
    test('Editing ${change.key} invalidates saved and in-flight AI advice', () async {
      await controller.add([task('a'), task('b')]);
      final advice = PlanAdvice(order: ['b', 'a'], dependencies: {},
        reasons: {'b': 'Old AI reason'}, suggestions: []);
      await controller.applyAdvice(day, advice, basedOn: controller.snapshot);
      expect(controller.planFor(day).blocks.first.taskId, 'b');
      final requested = controller.snapshot;
      await controller.saveTask(change.value(controller.tasks.first));
      final writes = repository.writes;
      await expectLater(controller.applyAdvice(day, advice, basedOn: requested),
        throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'advice_stale')));
      expect(repository.writes, writes);
      expect(controller.snapshot.adviceByDate, isEmpty);
      expect(controller.planFor(day).blocks.where((block) => block.taskId != null)
        .any((block) => block.subtitle.contains('Old AI reason')), isFalse);
    });
  }

  test('Queued study edits reject old advice and its new suggestions', () async {
    await controller.add([task('a')]);
    final requested = controller.snapshot;
    final gate = Completer<void>();
    repository.saveGate = gate;
    final edited = controller.updateCourses({'Physics'}, calendarDayAfter(day));
    final applied = expectLater(controller.applyAdvice(day, PlanAdvice(order: ['a'],
      dependencies: {}, reasons: {}, suggestions: [task('stale-suggestion')]),
      basedOn: requested), throwsA(isA<RepositoryException>()));
    gate.complete();
    await edited;
    await applied;
    expect(controller.tomorrowSubjects, {'Physics'});
    expect(controller.drafts, isEmpty);
    expect(controller.snapshot.adviceByDate, isEmpty);
  });

  test('Full evidence library permits explicit selected deletion and later capture without losing quotations', () async {
    final records = List.generate(StudySnapshot.maxEvidenceRecords, (i) =>
      TextEvidence(id: 'source-$i', text: 'Source $i', createdAt: day));
    repository.saved = StudySnapshot(evidence: records,
      tasks: [task('a').copyWith(sourceCaptureId: 'source-0', sourceQuote: 'Source 0')],
      drafts: [task('draft').copyWith(sourceCaptureId: 'source-0', sourceQuote: 'Source 0')]);
    await controller.load();
    final next = TextEvidence(id: 'new', text: 'New source', createdAt: day);
    await controller.saveEvidence(records.first);
    await expectLater(controller.saveEvidence(next),
      throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'evidence_limit')));
    expect(controller.evidence.map((item) => item.id), records.map((item) => item.id));
    repository.failSave = true;
    await expectLater(controller.deleteEvidence('source-0'), throwsA(isA<RepositoryException>()));
    expect(controller.evidence.length, StudySnapshot.maxEvidenceRecords);
    repository.failSave = false;
    await controller.deleteEvidence('source-0');
    await controller.saveEvidence(next);
    expect(controller.evidence.length, StudySnapshot.maxEvidenceRecords);
    expect(controller.evidence.any((item) => item.id == 'source-0'), isFalse);
    expect(controller.evidence.last.text, 'New source');
    expect(controller.tasks.single.sourceQuote, 'Source 0');
    expect(controller.drafts.single.sourceQuote, 'Source 0');
    final reopened = StudyController(repository: repository, gateway: gateway);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.evidence.last.id, 'new');
    expect(reopened.tasks.single.sourceQuote, 'Source 0');
  });

  test('Signed confirmation moves the original identity and retains actual focus and remaining work', () async {
    await controller.add([task('original').copyWith(scheduledFor: calendarDayAfter(day))]);
    await controller.recordFocus(recordId: 'studied', taskId: 'original', seconds: 61,
      startedAt: day, endedAt: day.add(const Duration(seconds: 61)));
    final original = controller.tasks.single;
    final edit = original.copyWith(id: 'move-draft', scheduledFor: calendarDayAfter(day, 4),
      windowStartMinute: 1140, windowEndMinute: 1200,
      editTargetId: original.id, editBaseHash: await taskEditHash(original),
      spentSeconds: 0, remainingSeconds: 1800);
    await controller.saveDrafts([edit, task('unselected')]);
    await controller.add([edit]);
    final moved = controller.tasks.single;
    expect(moved.id, 'original');
    expect(moved.minutes, 30);
    expect(moved.spentSeconds, 61);
    expect(moved.remainingSeconds, 1739);
    expect(moved.scheduledFor, calendarDayAfter(day, 4));
    expect(moved.windowStartMinute, 1140);
    expect(moved.editTargetId, isEmpty);
    expect(moved.editBaseHash, isEmpty);
    expect(controller.drafts.single.id, 'unselected');
    expect(controller.focusRecords.single.taskId, moved.id);
    final reopened = StudyController(repository: repository, gateway: gateway);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.tasks.single.toJson(), moved.toJson());
  });

  test('Explicit changed duration updates estimate without resetting actual focus', () async {
    await controller.add([task('original')]);
    await controller.recordFocus(recordId: 'studied', taskId: 'original', seconds: 61,
      startedAt: day, endedAt: day.add(const Duration(seconds: 61)));
    final original = controller.tasks.single;
    await controller.add([original.copyWith(id: 'resize', minutes: 1,
      editTargetId: original.id, editBaseHash: await taskEditHash(original))]);
    expect(controller.tasks.single.id, original.id);
    expect(controller.tasks.single.minutes, 1);
    expect(controller.tasks.single.spentSeconds, 61);
    expect(controller.tasks.single.remainingSeconds, 0);
    expect(controller.tasks.single.done, isFalse);
  });

  for (final change in ['focus', 'edit', 'delete']) {
    test('Stale signed confirmation after $change rejects the entire mixed batch', () async {
      await controller.add([task('original')]);
      final original = controller.tasks.single;
      final edit = original.copyWith(id: 'edit-draft', title: 'Moved',
        editTargetId: original.id, editBaseHash: await taskEditHash(original));
      await controller.saveDrafts([edit, task('new')]);
      if (change == 'focus') {
        await controller.recordFocus(recordId: 'later-focus', taskId: original.id,
          seconds: 1, startedAt: day, endedAt: day.add(const Duration(seconds: 1)));
      } else if (change == 'edit') {
        await controller.saveTask(original.copyWith(windowStartMinute: 960, windowEndMinute: 1020));
      } else {
        await controller.deleteTask(original);
      }
      final before = controller.snapshot;
      final writes = repository.writes;
      await expectLater(controller.add([task('new'), edit]),
        throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'edit_stale')));
      expect(identical(controller.snapshot, before), isTrue);
      expect(repository.writes, writes);
      expect(controller.drafts.map((draft) => draft.id), ['edit-draft', 'new']);
    });
  }

  test('Concurrent signed edits validate after preceding commit and cannot duplicate a target', () async {
    await controller.add([task('original')]);
    final original = controller.tasks.single;
    final signature = await taskEditHash(original);
    StudyTask edit(String id) => original.copyWith(id: id, title: id,
      editTargetId: original.id, editBaseHash: signature);
    await expectLater(controller.add([edit('one'), edit('two')]),
      throwsA(isA<RepositoryException>()));
    expect(controller.tasks.single.title, 'original');
    final first = controller.add([edit('one')]);
    final second = expectLater(controller.add([edit('two')]),
      throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'edit_stale')));
    await first;
    await second;
    expect(controller.tasks.single.id, 'original');
    expect(controller.tasks.single.title, 'one');
  });

  test('Failed signed edit persistence leaves original and draft available for retry', () async {
    await controller.add([task('original')]);
    final original = controller.tasks.single;
    final edit = original.copyWith(id: 'edit', scheduledFor: calendarDayAfter(day),
      editTargetId: original.id, editBaseHash: await taskEditHash(original));
    await controller.saveDrafts([edit]);
    final before = controller.snapshot;
    repository.failSave = true;
    await expectLater(controller.add([edit]), throwsA(isA<RepositoryException>()));
    expect(identical(controller.snapshot, before), isTrue);
    expect(controller.tasks.single.scheduledFor, isNull);
    expect(controller.drafts.single.id, 'edit');
    repository.failSave = false;
    await controller.add([edit]);
    expect(controller.tasks.single.scheduledFor, calendarDayAfter(day));
    expect(controller.drafts, isEmpty);
  });

  test('Calendar events cannot consume actual focus and are excluded from plan advice', () async {
    await controller.add([
      task('exam').copyWith(kind: TaskKind.exam, due: calendarDayAfter(day)),
      task('tomorrow').copyWith(scheduledFor: calendarDayAfter(day)),
      task('expired').copyWith(windowStartMinute: 600, windowEndMinute: 660),
      task('dinner').copyWith(windowStartMinute: 1080, windowEndMinute: 1110),
      task('study'),
    ]);
    final before = controller.snapshot;
    await expectLater(controller.recordFocus(recordId: 'event-focus', taskId: 'exam',
      seconds: 60, startedAt: day, endedAt: day.add(const Duration(minutes: 1))),
      throwsA(isA<RepositoryException>().having((error) => error.code, 'code', 'event_focus')));
    expect(identical(controller.snapshot, before), isTrue);
    expect(controller.focusRecords, isEmpty);
    for (final id in ['exam', 'tomorrow', 'expired', 'dinner']) {
      await expectLater(controller.applyAdvice(day, PlanAdvice(order: [id],
        dependencies: {}, reasons: {}, suggestions: []), basedOn: controller.snapshot),
        throwsA(isA<RepositoryException>()));
    }
    await controller.applyAdvice(day, PlanAdvice(order: ['study'],
      dependencies: {}, reasons: {}, suggestions: []), basedOn: controller.snapshot);
    expect(controller.tasks.first.spentSeconds, 0);
    expect(controller.planFor(day).blocks.where((block) => block.taskId != null)
      .map((block) => block.taskId), ['study']);
  });

  test('Dated recurring suggestions remain separate occurrences instead of title duplicates', () async {
    final first = task('week-1').copyWith(title: 'Weekly review',
      scheduledFor: day, windowStartMinute: 1140, windowEndMinute: 1200);
    final second = first.copyWith(id: 'week-2', scheduledFor: calendarDayAfter(day, 7));
    await controller.applyAdvice(day, PlanAdvice(order: [], dependencies: {},
      reasons: {}, suggestions: [first, second]), basedOn: controller.snapshot);
    expect(controller.drafts.map((draft) => draft.id), ['week-1', 'week-2']);
    await controller.add(controller.drafts);
    expect(controller.planFor(day).blocks.where((block) => block.taskId != null)
      .map((block) => block.taskId), ['week-1']);
    expect(controller.planFor(calendarDayAfter(day, 7)).blocks
      .where((block) => block.taskId != null).map((block) => block.taskId), ['week-2']);
  });
}
