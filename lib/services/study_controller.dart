import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/local_repository.dart';
import '../domain/planner.dart';
import '../domain/study_state.dart';
import '../domain/task.dart';
import 'hosted_ai.dart';
import 'media_cleanup.dart';

/// The only mutation boundary. Candidates are immutable and become visible only
/// after a durable save. Every queued operation reads the last committed state.
class StudyController extends ChangeNotifier {
  StudyController({LocalRepository? repository, HostedAiGateway? gateway})
      : _repository = repository ?? LocalRepository(),
        gateway = gateway ?? HostedAiGateway(),
        _ownsRepository = repository == null, _ownsGateway = gateway == null;
  final LocalRepository _repository;
  final HostedAiGateway gateway;
  final bool _ownsRepository, _ownsGateway;
  StudySnapshot _snapshot = StudySnapshot();
  Future<void> _tail = Future.value();
  bool _ready = false, _blocked = false, _disposed = false;
  bool _erasurePending = false;
  int _pending = 0;
  String? _error;

  StudySnapshot get snapshot => _snapshot;
  List<StudyTask> get tasks => _snapshot.tasks;
  List<StudyTask> get drafts => _snapshot.drafts;
  List<HistoryEntry> get history => _snapshot.history;
  List<TextEvidence> get evidence => _snapshot.evidence;
  List<StudyFocusRecord> get focusRecords => _snapshot.focusRecords;
  Set<String> get tomorrowSubjects => _snapshot.tomorrowSubjects;
  DateTime? get coursesDate => _snapshot.coursesDate;
  bool get deletePhotos => _snapshot.deletePhotos;
  String? get error => _error;
  bool get busy => _pending > 0;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<T> _enqueue<T>(Future<T> Function() action,
      {bool needsLoad = true, bool allowBlocked = false}) {
    _pending++;
    final result = _tail.then((_) async {
      try {
        if (_blocked && !allowBlocked) {
          throw RepositoryException('load_required', _erasurePending
            ? 'Local deletion was incomplete. Retry deleting local data or explicitly restore a backup before editing.'
            : 'Saved records could not be opened safely. Reload, restore a backup, or explicitly clear local data before editing.');
        }
        if (needsLoad && !_ready) await _loadSaved();
        return await action();
      } catch (error) {
        _error = _message(error);
        if (error is RepositoryException &&
            {'commit_uncertain', 'corrupt', 'missing_key', 'open_failed',
              'legacy_invalid', 'legacy_read'}.contains(error.code)) {
          _blocked = true;
        }
        rethrow;
      } finally {
        _pending--;
        _notify();
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _notify();
    return result;
  }

  Future<void> _loadSaved() async {
    if (_erasurePending) {
      throw const RepositoryException('delete_failed',
        'Local deletion was incomplete. Retry deletion or explicitly restore a backup; reloading cannot safely resume editing.');
    }
    try {
      final saved = await _repository.load();
      _snapshot = saved;
      _ready = true;
      _blocked = false;
      _error = _repository.warning;
    } catch (_) {
      _blocked = true;
      rethrow;
    }
  }

  Future<void> load() async {
    try {
      await _enqueue(_loadSaved, needsLoad: false, allowBlocked: true);
    } catch (_) {
      // Startup exposes a safe, actionable error without an unhandled future.
      // The previous in-memory snapshot, if any, remains intact and read-only.
    }
  }

  Future<void> _commit(StudySnapshot next, {bool replace = false}) async {
    // Canonicalize and validate before touching persistence, including dates.
    final candidate = StudySnapshot.fromJson(next.toJson());
    if (replace) {
      await _repository.replace(candidate);
    } else {
      await _repository.save(candidate);
    }
    _snapshot = candidate;
    _ready = true;
    _blocked = false;
    _erasurePending = false;
    _error = _repository.warning;
  }

  Future<void> _mutate(StudySnapshot? Function() change,
      {bool invalidateAdvice = true}) => _enqueue(() async {
    final candidate = change();
    if (candidate != null) {
      await _commit(invalidateAdvice ? candidate.copyWith(adviceByDate: {}) : candidate);
    }
  });

  List<HistoryEntry> _history(String message) =>
      [HistoryEntry(message, DateTime.now()), ...history].take(10000).toList();

  StudyTask _task(String id) => tasks.firstWhere((task) => task.id == id,
    orElse: () => throw const RepositoryException('task_missing',
      'This task no longer exists. Return to the task list.'));

  Set<String> effectiveTomorrowSubjects(DateTime now) =>
      coursesDate != null && sameCalendarDay(coursesDate!, calendarDayAfter(now))
          ? tomorrowSubjects : const <String>{};

  Future<void> add(List<StudyTask> items) {
    final incoming = List<StudyTask>.of(items);
    return _enqueue(() async {
      if (incoming.isEmpty) return;
      final draftIds = incoming.map((task) => task.id).toSet();
      final byId = {for (final task in tasks) task.id: task};
      final changedIds = <String>{};
      final replacements = <String, StudyTask>{};
      final additions = <StudyTask>[];
      if (draftIds.length != incoming.length) {
        throw const RepositoryException('duplicate_task',
          'A task was selected more than once. Review the selected drafts.');
      }
      for (final draft in incoming) {
        StudyTask confirmed;
        if (draft.editTargetId.isNotEmpty) {
          final saved = byId[draft.editTargetId];
          if (saved == null || draft.editBaseHash != await taskEditHash(saved)) {
            throw const RepositoryException('edit_stale',
              'The original task changed or no longer exists. Review it and request the edit again.');
          }
          final durationChanged = draft.minutes != saved.minutes;
          confirmed = draft.copyWith(id: saved.id, spentSeconds: saved.spentSeconds,
            minutes: durationChanged ? draft.minutes : saved.minutes,
            remainingSeconds: durationChanged
              ? max(0, draft.minutes * 60 - saved.spentSeconds) : saved.remainingSeconds,
            done: saved.done, suggested: false, editTargetId: '', editBaseHash: '');
          replacements[saved.id] = confirmed;
        } else {
          if (draft.editBaseHash.isNotEmpty || byId.containsKey(draft.id)) {
            throw const RepositoryException('duplicate_task',
              'A selected task is already confirmed or has an incomplete edit signature.');
          }
          confirmed = draft.copyWith(suggested: false, editTargetId: '', editBaseHash: '');
          additions.add(confirmed);
        }
        if (!changedIds.add(confirmed.id)) {
          throw const RepositoryException('duplicate_task',
            'Multiple selected drafts change the same task. Confirm only one edit per task.');
        }
      }
      await _commit(snapshot.copyWith(
        tasks: [...tasks.map((task) => replacements[task.id] ?? task), ...additions],
        drafts: drafts.where((task) => !draftIds.contains(task.id)).toList(),
        adviceByDate: {},
        history: _history(replacements.isEmpty
          ? 'Added ${additions.length} ${additions.length == 1 ? 'task' : 'tasks'}'
          : 'Confirmed ${incoming.length} task changes')));
    });
  }

  Future<void> saveTask(StudyTask task) => _mutate(() {
    final saved = _task(task.id);
    final edited = task.copyWith(spentSeconds: saved.spentSeconds, suggested: false,
      editTargetId: '', editBaseHash: '');
    return snapshot.copyWith(tasks: tasks.map((item) => item.id == task.id ? edited : item).toList(),
      history: _history('Edited task: ${edited.title}'));
  });

  Future<void> deleteTask(StudyTask task) => _mutate(() {
    final saved = _task(task.id);
    return snapshot.copyWith(tasks: tasks.where((item) => item.id != saved.id).toList(),
      history: _history('Deleted task: ${saved.title}'));
  });

  Future<void> toggle(StudyTask task) => _mutate(() {
    final saved = _task(task.id);
    return snapshot.copyWith(tasks: tasks.map((item) => item.id == saved.id
      ? item.copyWith(done: !saved.done) : item).toList(),
      history: _history('${saved.done ? 'Reopened' : 'Completed'}: ${saved.title}'));
  });

  Future<void> defer(StudyTask task) => _mutate(() {
    final saved = _task(task.id);
    return snapshot.copyWith(tasks: tasks.map((item) => item.id == saved.id
      ? item.copyWith(deferredUntil: calendarDayAfter(DateTime.now())) : item).toList(),
      history: _history('Deferred until tomorrow: ${saved.title}'));
  });

  Future<void> updateCourses(Set<String> subjects, DateTime date) {
    final selected = subjects.map(normalizeSubject).toSet();
    return _mutate(() => snapshot.copyWith(tomorrowSubjects: selected, coursesDate: dayOnly(date)));
  }

  Future<void> setDeletePhotos(bool value) =>
      _mutate(() => snapshot.copyWith(deletePhotos: value), invalidateAdvice: false);

  // Focus records retain their deduplication ids and actual spent time. Clearing
  // the activity feed must never make a retry count a focus segment twice.
  Future<void> clearHistory() => _mutate(() => snapshot.copyWith(history: []), invalidateAdvice: false);

  Future<void> saveEvidence(TextEvidence item) => _mutate(() {
    final existing = evidence.where((entry) => entry.id == item.id);
    if (existing.isNotEmpty) {
      if (existing.first.text != item.text || existing.first.createdAt != item.createdAt ||
          existing.first.feedback != item.feedback) {
        throw const RepositoryException('evidence_conflict', 'This capture identifier already belongs to different evidence. Capture it again.');
      }
      return null;
    }
    if (evidence.length >= StudySnapshot.maxEvidenceRecords) {
      throw const RepositoryException('evidence_limit',
        'Saved sources are full. Use Manage saved sources to delete a selected source, then retry. Your current input is unchanged.');
    }
    return snapshot.copyWith(evidence: [...evidence, item]);
  });

  Future<void> deleteEvidence(String id) => _mutate(() {
    if (!evidence.any((source) => source.id == id)) return null;
    return snapshot.copyWith(evidence: evidence.where((source) => source.id != id).toList());
  });

  /// Upsert only the supplied drafts. Other captures and edits are retained.
  Future<void> saveDrafts(List<StudyTask> items) {
    final incoming = List<StudyTask>.of(items);
    return _mutate(() {
      final updates = {for (final task in incoming) task.id: task};
      if (updates.length != incoming.length || tasks.any((task) => updates.containsKey(task.id))) {
        throw const RepositoryException('duplicate_task', 'Draft identifiers conflict with existing tasks. Review the capture before saving.');
      }
      return snapshot.copyWith(drafts: [
        ...drafts.map((task) => updates.remove(task.id) ?? task), ...updates.values]);
    }, invalidateAdvice: false);
  }

  Future<void> discardDraft(String id) => _mutate(() =>
      snapshot.copyWith(drafts: drafts.where((task) => task.id != id).toList()), invalidateAdvice: false);

  Future<void> applyAdvice(DateTime day, PlanAdvice advice,
      {required StudySnapshot basedOn}) => _mutate(() {
    if (!identical(snapshot, basedOn)) {
      throw const RepositoryException('advice_stale',
        'Your library changed while AI advice was being prepared. Request a new plan; no advice or suggestions were applied.');
    }
    final checked = PlanAdvice.fromJson(advice.toJson());
    final eligible = tasks.where((task) => !task.done && task.kind != TaskKind.exam &&
      task.remainingSeconds > 0 &&
      (task.scheduledFor == null || sameCalendarDay(task.scheduledFor!, day)) &&
      (task.deferredUntil == null || !dayOnly(task.deferredUntil!).isAfter(dayOnly(day))) &&
      (task.windowStartMinute == null ||
        (task.windowEndMinute! > 16 * 60 && task.windowStartMinute! < 20 * 60 + 40 &&
          !(task.windowStartMinute! >= 18 * 60 && task.windowEndMinute! <= 18 * 60 + 30))))
      .map((task) => task.id).toSet();
    if (checked.order.any((id) => !eligible.contains(id)) ||
        checked.reasons.keys.any((id) => !eligible.contains(id)) ||
        checked.dependencies.entries.any((entry) => !eligible.contains(entry.key) ||
          entry.value.any((id) => !eligible.contains(id)))) {
      throw const RepositoryException('advice_stale',
        'Tasks changed while advice was being prepared. Request a new plan before applying it.');
    }
    final fingerprints = [...tasks, ...drafts].map(_fingerprint).toSet();
    final ids = [...tasks, ...drafts].map((task) => task.id).toSet();
    final suggestions = <StudyTask>[];
    for (final item in checked.suggestions) {
      if (!fingerprints.add(_fingerprint(item))) continue;
      if (!ids.add(item.id)) {
        throw const RepositoryException('suggestion_conflict', 'A suggested task identifier conflicts with saved work. Request advice again.');
      }
      suggestions.add(item.copyWith(suggested: true, done: false, spentSeconds: 0));
    }
    return snapshot.copyWith(adviceByDate: {...snapshot.adviceByDate,
      calendarDateKey(day): checked}, drafts: [...drafts, ...suggestions]);
  }, invalidateAdvice: false);

  EveningPlan planFor(DateTime day, {DateTime? from}) {
    final advice = snapshot.adviceByDate[calendarDateKey(day)];
    return Planner().generate(tasks, day, from: from,
      tomorrowSubjects: effectiveTomorrowSubjects(day), order: advice?.order ?? const [],
      dependencies: advice?.dependencies ?? const {}, reasons: advice?.reasons ?? const {});
  }

  Future<void> recordFocus({required String recordId, required String taskId,
    required int seconds, required DateTime startedAt, required DateTime endedAt}) => _mutate(() {
    final previous = focusRecords.where((record) => record.id == recordId);
    if (previous.isNotEmpty) {
      final saved = previous.first;
      if (saved.taskId != taskId || saved.focusedSeconds != seconds ||
          saved.startedAt != startedAt || saved.endedAt != endedAt) {
        throw const RepositoryException('focus_conflict',
          'This focus segment was already saved with different values. Do not reuse its identifier.');
      }
      return null;
    }
    final task = _task(taskId);
    if (task.kind == TaskKind.exam) {
      throw const RepositoryException('event_focus',
        'Exams are calendar events. Select a study task to record focus time.');
    }
    final record = StudyFocusRecord.fromJson(StudyFocusRecord(id: recordId,
      taskId: taskId, taskTitle: task.title, subject: task.subject,
      startedAt: startedAt, endedAt: endedAt, focusedSeconds: seconds).toJson());
    return snapshot.copyWith(tasks: tasks.map((item) => item.id == taskId
      ? item.copyWith(spentSeconds: item.spentSeconds + seconds,
          remainingSeconds: max(0, item.remainingSeconds - seconds)) : item).toList(),
      focusRecords: [...focusRecords, record],
      history: _history('Focused for ${seconds ~/ 60} min ${seconds % 60} sec: ${task.title}'));
  });

  Future<Uint8List> exportBackup(String password) =>
      _enqueue(() => _repository.exportBackup(snapshot, password));
  Future<StudySnapshot> previewBackup(Uint8List bytes, String password) =>
      _enqueue(() => _repository.importBackup(bytes, password),
        needsLoad: false, allowBlocked: true);
  Future<void> restoreBackup(StudySnapshot restored) =>
      _enqueue(() => _commit(restored, replace: true), needsLoad: false, allowBlocked: true);

  Future<void> clear() => _enqueue(() async {
    final warnings = <String>[];
    // Local erasure is never conditional on an available network session.
    try {
      await gateway.signOut();
    } catch (_) {
      warnings.add('Local data was cleared, but the hosted session could not be ended. Reconnect and end the session before sharing this browser or device.');
    }
    Object? deletionError;
    try {
      await _repository.deleteAll();
    } catch (error) {
      deletionError = error;
    }
    try {
      await clearRetainedPhotos();
    } catch (_) {
      warnings.add('Some retained photos could not be removed. Retry clearing local data.');
    }
    if (deletionError != null) {
      _blocked = true;
      _ready = false;
      _erasurePending = true;
      throw const RepositoryException('delete_failed',
        'Local deletion was incomplete. Editing is blocked to avoid restoring erased records. Retry deletion or explicitly restore a backup.');
    }
    _snapshot = StudySnapshot();
    _ready = true;
    _blocked = false;
    _erasurePending = false;
    _error = warnings.isEmpty ? null : warnings.join(' ');
  }, needsLoad: false, allowBlocked: true);

  Future<void> sample() {
    final now = DateTime.now();
    final due = calendarDayAfter(now);
    return add([
      StudyTask(id: '${now.microsecondsSinceEpoch}-a',
        title: 'Quadratic functions · Practice and corrections', subject: 'Math',
        due: due, minutes: 45, weak: true, difficulty: 3,
        steps: ['Correct mistakes from today\'s quiz', 'Complete exercises 1–8', 'Review common mistakes']),
      StudyTask(id: '${now.microsecondsSinceEpoch}-b',
        title: 'Read chapter 3 of The Great Gatsby', subject: 'English',
        due: due, minutes: 30, kind: TaskKind.preview),
      StudyTask(id: '${now.microsecondsSinceEpoch}-c',
        title: 'Force and motion · Exam review', subject: 'Physics',
        due: calendarDayAfter(now, 2), minutes: 60, kind: TaskKind.review,
        difficulty: 3, steps: ['Review formulas', 'Practice example problems', 'Review mistakes']),
    ]);
  }

  static String _fingerprint(StudyTask task) =>
      '${normalizeSubject(task.subject).toLowerCase()}|${task.kind.name}|'
      '${task.title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')}|'
      '${task.due == null ? '' : calendarDateKey(task.due!)}|'
      '${task.scheduledFor == null ? '' : calendarDateKey(task.scheduledFor!)}|'
      '${task.windowStartMinute ?? ''}|${task.windowEndMinute ?? ''}';

  static String _message(Object error) => error is RepositoryException
      ? error.message : 'The change could not be saved. Your previous records are unchanged. Check device storage and try again.';

  @override
  void dispose() {
    _disposed = true;
    if (_ownsGateway) gateway.close();
    if (_ownsRepository) unawaited(_tail.then((_) => _repository.close()).catchError((Object _) {}));
    super.dispose();
  }
}
