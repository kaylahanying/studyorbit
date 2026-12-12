import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../domain/task.dart';
import '../domain/natural_time.dart';
import '../domain/study_state.dart';
import 'hosted_ai.dart';

class AiException implements Exception {
  const AiException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => message;
}

class ClarificationRequired extends AiException {
  ClarificationRequired(List<String> questions)
    : questions = List.unmodifiable(questions),
      super('clarification', questions.join('\n'));
  final List<String> questions;
}

/// Text-only hosted operations. All generated tasks still require local review.
class StudyAiClient {
  StudyAiClient({HostedAiGateway? gateway})
    : gateway = gateway ?? HostedAiGateway(), _ownsGateway = gateway == null;
  final HostedAiGateway gateway;
  final bool _ownsGateway;
  bool _closed = false;
  static final _random = Random.secure();

  Future<List<StudyTask>> extractTasks({
    required String text,
    required String captureId,
    required DateTime now,
    required StudySnapshot context,
    required bool consent,
  }) async {
    _authorize(consent);
    if (text.trim().isEmpty || text.length > 100000 ||
        captureId.isEmpty || captureId.length > 200) {
      _fail('input', 'Provide text of at most 100,000 characters and a valid capture identifier.');
    }
    if (_vagueReview(text, context)) {
      throw ClarificationRequired([_question(text,
        '你想复习哪一科或哪个主题？下一次考试是哪天？',
        'Which subject or topic should you review, and when is the next test?')]);
    }
    final wire = _context(context, now, now, excludeCaptureId: captureId, excludeSourceText: text);
    final response = await _request('extract', {
      'now': now.toIso8601String(), 'captureId': captureId,
      'sourceText': text, 'context': wire,
    });
    _keys(response, {'tasks', 'questions'});
    final questions = _list(response['questions'], 10)
      .map((value) => _string(value, 500)).toList();
    final rawTasks = _list(response['tasks'], 30);
    final clauses = _clauses(text);
    final positive = clauses.where(_actionableClause).toList();
    if (positive.isEmpty && RegExp(
      r"\b(?:not|don't|do not|no|yesterday|was|were|completed)\b|不|没|昨天|已完成|考完",
      caseSensitive: false).hasMatch(text)) {
      return const [];
    }
    if (questions.isNotEmpty) throw ClarificationRequired(questions);
    final tasks = <StudyTask>[];
    for (final value in rawTasks) {
      final raw = _object(value);
      final task = _task(raw, now: now, sourceText: text, captureId: captureId,
        wireContext: wire, suggestionOnly: false);
      if (!_actionableClause(task.sourceQuote)) continue;
      final resolved = await _resolveEdit(task, text, context, now);
      tasks.addAll(_expand(resolved, raw, text, now));
      if (tasks.length > 2000) {
        _fail('response', 'A study request may contain at most 2,000 occurrences. Shorten the requested range.');
      }
    }
    _retainExamFacts(tasks, clauses, now, captureId);
    _retainFocusedReview(tasks, clauses, now, captureId);
    _scheduleRequestedReview(tasks, text, now);
    _checkSharedWindows(tasks, text);
    if (tasks.length > 2000) {
      _fail('response', 'A study request may contain at most 2,000 occurrences. Shorten the requested range.');
    }
    if (tasks.isEmpty && (_reviewIntent.hasMatch(text) || _moveIntent.hasMatch(text))) {
      throw ClarificationRequired([_question(text,
        '请补充要复习的科目或主题，以及希望安排的日期。',
        'What subject or topic should you review, and on which day?')]);
    }
    return List.unmodifiable(tasks);
  }

  Future<PlanAdvice> advisePlan({
    required StudySnapshot context,
    required DateTime day,
    required DateTime now,
    required bool consent,
  }) async {
    _authorize(consent);
    final selected = _dateOnly(day);
    if (selected.isBefore(_dateOnly(now)) ||
        selected.isAfter(DateTime(now.year, now.month, now.day + 30))) {
      _fail('input', 'AI planning is available for today and the next 30 days only.');
    }
    final eligible = context.tasks.where((task) => task.kind != TaskKind.exam &&
      !task.done && task.remainingSeconds > 0 &&
      (task.scheduledFor == null || _sameDay(task.scheduledFor!, selected)) &&
      (task.windowStartMinute == null || task.windowStartMinute! < 1240) &&
      (task.windowEndMinute == null || task.windowEndMinute! >
        (_sameDay(selected, now) ? max(960, now.hour * 60 + now.minute) : 960)) &&
      (task.deferredUntil == null || !_dateOnly(task.deferredUntil!).isAfter(selected))).toList();
    if (eligible.length > 200) {
      _fail('context', 'More than 200 tasks are eligible. Review old work before requesting AI planning.');
    }
    final wire = _context(context, now, selected);
    final response = await _request('plan', {
      'now': now.toIso8601String(), 'day': _dateKey(selected),
      'eligibleTaskIds': eligible.map((task) => task.id).toList(),
      'context': wire,
    });
    _keys(response, {'order', 'dependencies', 'reasons', 'suggestions'});
    final known = eligible.map((task) => task.id).toSet();
    final order = _list(response['order'], 200)
      .map((value) => _string(value, 200)).toList();
    if (order.toSet().length != order.length || order.any((id) => !known.contains(id))) {
      _fail('response', 'The provider returned duplicate or unknown task identifiers. No advice was applied.');
    }
    final dependencies = <String, List<String>>{};
    final rawDependencies = _object(response['dependencies']);
    if (rawDependencies.length > 200) _fail('response', 'Too many dependency records.');
    for (final entry in rawDependencies.entries) {
      final values = _list(entry.value, 200).map((value) => _string(value, 200)).toList();
      if (!known.contains(entry.key) || values.any((id) => !known.contains(id) || id == entry.key) ||
          values.toSet().length != values.length) {
        _fail('response', 'The provider returned an invalid task dependency.');
      }
      dependencies[entry.key] = values;
    }
    final visiting = <String>{};
    final visited = <String>{};
    void visit(String id) {
      if (visited.contains(id)) return;
      if (!visiting.add(id)) _fail('response', 'The provider returned circular dependencies. No advice was applied.');
      for (final dependency in dependencies[id] ?? <String>[]) { visit(dependency); }
      visiting.remove(id);
      visited.add(id);
    }
    for (final id in known) { visit(id); }
    final rawReasons = _object(response['reasons']);
    if (rawReasons.length > 200) _fail('response', 'Too many task explanations.');
    final reasons = <String, String>{};
    for (final entry in rawReasons.entries) {
      if (!known.contains(entry.key)) _fail('response', 'The provider explained an unknown task.');
      reasons[entry.key] = _string(entry.value, 1000);
    }
    return PlanAdvice(
      order: order, dependencies: dependencies, reasons: reasons,
      suggestions: _list(response['suggestions'], 12).map((value) => _task(
        _object(value), now: now, wireContext: wire, suggestionOnly: true,
      )).toList(),
    );
  }

  void _authorize(bool consent) {
    if (_closed) _fail('closed', 'The AI client is closed.');
    if (!consent) _fail('consent', 'Allow text-only AI processing before contacting the hosted provider. This request excludes photos and audio.');
  }

  Future<Map<String, dynamic>> _request(String operation, Map<String, dynamic> input) async {
    try {
      final envelope = await gateway.send(operation, input, consent: true)
        .timeout(const Duration(seconds: 45));
      final choices = _list(envelope['choices'], 8);
      if (choices.isEmpty) _fail('response', 'The provider returned no completion.');
      final choice = _object(choices.first);
      final message = _object(choice['message']);
      if (choice['finish_reason'] != 'stop' || message['refusal'] != null) {
        _fail('response', 'The provider did not complete a safe structured response. No drafts or advice were applied.');
      }
      final content = _string(message['content'], 180000);
      _checkDepth(content);
      return _object(jsonDecode(content));
    } on AiException { rethrow;
    } on HostedAiException catch (error) { _fail(error.code, error.message);
    } on TimeoutException { _fail('timeout', 'The study provider timed out. No drafts or advice were applied.');
    } on FormatException { _fail('response', 'The provider returned malformed JSON. No drafts or advice were applied.');
    } catch (_) { _fail('network', 'The hosted study request failed. No drafts or advice were applied.'); }
  }

  Map<String, dynamic> _context(StudySnapshot state, DateTime now, DateTime day, {String? excludeCaptureId, String? excludeSourceText}) {
    if (state.tasks.length > 1000) _fail('context', 'The confirmed-task context exceeds 1,000 records. Review old work before requesting AI.');
    final ids = state.tasks.map((task) => task.id).toSet();
    if (ids.length != state.tasks.length) _fail('context', 'Confirmed tasks must have unique identifiers.');
    // Current input is already sent verbatim as sourceText. Sending it again as
    // historical evidence invites the provider to use the plan citation mode.
    final evidence = state.evidence.where((item) => item.id != excludeCaptureId &&
      item.text != excludeSourceText && item.text.trim().isNotEmpty && !item.createdAt.isAfter(now)).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final history = state.history.where((item) => !item.time.isAfter(now)).toList()
      ..sort((a, b) => b.time.compareTo(a.time));
    final focus = state.focusRecords.where((item) => !item.endedAt.isAfter(now)).toList()
      ..sort((a, b) => b.endedAt.compareTo(a.endedAt));
    final coursesDate = state.coursesDate;
    final relevantCourses = coursesDate != null &&
      (_sameDay(coursesDate, day) || _sameDay(coursesDate, DateTime(day.year, day.month, day.day + 1))) &&
      !_dateOnly(coursesDate).isBefore(_dateOnly(now));
    return {
      'preferences': {
        'energy': 'steady', 'focusMinutes': 45, 'breakMinutes': 10,
        'mealStartMinute': 1080, 'mealMinutes': 30, 'leisureMinutes': 20,
        'weakSubjects': state.tasks.where((task) => task.weak).map((task) => task.subject).toSet().toList(),
        'weakTopics': <String>[],
        'tomorrowCourses': relevantCourses ? state.tomorrowSubjects.toList() : <String>[],
        'coursesDate': relevantCourses ? _dateKey(coursesDate) : null,
      },
      'confirmedTasks': state.tasks.map((task) => {
        'id': task.id, 'title': task.title, 'subject': task.subject,
        'kind': _wireKind(task.kind),
        'stage': task.done ? 'done' : task.deferredUntil == null ? 'ready' : 'deferred',
        'minutes': task.remaining, 'remainingSeconds': task.remainingSeconds,
        'spentSeconds': task.spentSeconds, 'difficulty': task.difficulty, 'weak': task.weak,
        'dueAt': task.due == null ? null : task.dueTimeKnown ? task.due!.toIso8601String() : _dateKey(task.due!),
        'dueTimeKnown': task.dueTimeKnown, 'deferUntil': task.deferredUntil?.toIso8601String(),
        'scheduledFor': task.scheduledFor == null ? null : _dateKey(task.scheduledFor!),
        'windowStartMinute': task.windowStartMinute,
        'windowEndMinute': task.windowEndMinute,
        'sourceCaptureId': task.sourceCaptureId, 'sourceQuote': task.sourceQuote, 'reason': task.reason,
        'steps': task.steps.asMap().entries.map((entry) => {
          'id': '${task.id}-step-${entry.key}', 'title': entry.value,
        }).toList(),
      }).toList(),
      'recentHistory': history.take(100).toList().asMap().entries.map((entry) => {
        'id': 'history-${entry.key}-${entry.value.time.microsecondsSinceEpoch}',
        'kind': 'localActivity', 'summary': entry.value.message,
        'occurredAt': entry.value.time.toIso8601String(), 'taskId': null,
      }).toList(),
      'recentFocusRecords': focus.take(100).map((record) => {
        'id': record.id, 'taskId': record.taskId, 'taskTitle': record.taskTitle,
        'subject': record.subject, 'startedAt': record.startedAt.toIso8601String(),
        'endedAt': record.endedAt.toIso8601String(), 'focusedSeconds': record.focusedSeconds,
      }).toList(),
      'recentTextEvidence': evidence.take(20).map((item) => {
        'id': item.id, 'createdAt': item.createdAt.toIso8601String(),
        'text': item.text.length <= 12000 ? item.text : item.text.substring(0, 12000),
        'truncated': item.text.length > 12000, 'feedback': item.feedback,
      }).toList(),
      'contextLimits': {
        'historyIncluded': history.length.clamp(0, 100), 'historyTotal': history.length,
        'capturesIncluded': evidence.length.clamp(0, 20), 'capturesTotal': evidence.length,
        'focusIncluded': focus.length.clamp(0, 100), 'focusTotal': focus.length,
      },
    };
  }

  StudyTask _task(Map<String, dynamic> value, {
    required DateTime now, required Map<String, dynamic> wireContext,
    required bool suggestionOnly, String? sourceText, String captureId = '',
  }) {
    _keys(value, {'title', 'subject', 'kind', 'origin', 'minutes', 'difficulty',
      'dueAt', 'dueTimeKnown', 'sourceQuote', 'reason', 'steps', 'evidenceCaptureId', 'basis', 'basisValue',
      'scheduledFor', 'windowStartMinute', 'windowEndMinute', 'editTargetId', 'repeatEveryDays', 'repeatUntil'});
    final title = _string(value['title'], 240);
    final subject = _string(value['subject'], 120);
    final kind = switch (_string(value['kind'], 30)) {
      'homework' => TaskKind.homework, 'exam' => TaskKind.exam,
      'revision' => TaskKind.review, 'preparation' => TaskKind.preview,
      _ => _fail('response', 'The provider returned an unsupported task kind.'),
    };
    final origin = _string(value['origin'], 20);
    if (origin != 'assigned' && origin != 'suggested') _fail('response', 'Assigned work and suggestions must be distinguished.');
    if ((suggestionOnly || origin == 'suggested') &&
        (origin != 'suggested' || (kind != TaskKind.review && kind != TaskKind.preview))) {
      _fail('response', 'Suggested work must be review or preparation, never a fabricated assignment.');
    }
    final quote = _string(value['sourceQuote'], 4000, allowEmpty: true);
    final citedId = _string(value['evidenceCaptureId'], 200, allowEmpty: true);
    final basis = _string(value['basis'], 40, allowEmpty: true);
    final basisValue = _string(value['basisValue'], 240, allowEmpty: true);
    if (suggestionOnly) {
      captureId = citedId;
      if (citedId.isNotEmpty) {
        final evidence = (wireContext['recentTextEvidence'] as List).cast<Map<String, dynamic>>()
          .where((item) => item['id'] == citedId);
        if (evidence.length != 1 || basis.isNotEmpty || basisValue.isNotEmpty) {
          _fail('response', 'A suggestion cited unknown or unsent evidence.');
        }
        sourceText = evidence.single['text'] as String;
      } else {
        final prefs = wireContext['preferences'] as Map<String, dynamic>;
        final values = switch (basis) {
          'weakTopic' => prefs['weakTopics'] as List,
          'weakSubject' => prefs['weakSubjects'] as List,
          'tomorrowCourse' => prefs['tomorrowCourses'] as List,
          _ => <dynamic>[],
        };
        if (!values.contains(basisValue) || quote.isNotEmpty) {
          _fail('response', 'The suggestion is not grounded in shared feedback, weak subjects, or dated courses.');
        }
      }
    } else if (citedId.isNotEmpty || basis.isNotEmpty || basisValue.isNotEmpty) {
      _fail('response', 'Extraction must cite only the current source.');
    }
    if (sourceText != null && (quote.isEmpty || !sourceText.contains(quote))) {
      _fail('response', 'A task quote was not found verbatim in its shared source. No drafts were applied.');
    }
    final targetId = _string(value['editTargetId'], 200, allowEmpty: true);
    final repeat = value['repeatEveryDays'] == null ? null : _integer(value['repeatEveryDays'], 1, 365);
    final repeatUntil = _wireDate(value['repeatUntil']);
    if ((repeat == null) != (repeatUntil == null) ||
        (suggestionOnly && (targetId.isNotEmpty || repeat != null))) {
      _fail('response', 'Plan suggestions cannot edit or repeat tasks; extraction recurrence needs both interval and end date.');
    }
    final linkedQuote = !suggestionOnly && kind == TaskKind.review &&
        sourceText != null && sourceText.length <= 4000
      ? clarifiedStudyQuote(sourceText, quote: quote, subject: subject) : null;
    var groundedQuote = linkedQuote ?? quote;
    final clause = linkedQuote ?? _taskClause(quote, subject, kind);
    final workClauses = kind != TaskKind.exam && sourceText != null
      ? linkedQuote != null ? [linkedQuote] : _studyWorkClauses(sourceText, quote, subject)
      : const <String>[];
    final workClause = workClauses.isEmpty ? null : workClauses.join('; ');
    if (workClause != null && workClauses.any((part) => !quote.contains(part))) {
      if (sourceText!.length > 4000) {
        _fail('response', 'Include the requested study day with its task in a narrower source quote.');
      }
      groundedQuote = sourceText;
    }
    if (kind == TaskKind.exam && !hasPositiveIntent(clause, examIntent)) {
      _fail('response', 'An exam event requires a positive exam statement in its own source clause.');
    }
    final moving = _moveIntent.hasMatch(sourceText ?? '');
    DateTime? scheduled = _wireDate(value['scheduledFor']);
    var windowStart = value['windowStartMinute'] == null ? null : _integer(value['windowStartMinute'], 0, 1439);
    var windowEnd = value['windowEndMinute'] == null ? null : _integer(value['windowEndMinute'], 1, 1440);
    if ((windowStart == null) != (windowEnd == null) ||
        (windowStart != null && windowStart >= windowEnd!)) {
      _fail('response', 'A study window needs an ordered start and end.');
    }
    final studyClause = repeat != null && workClause != null
      ? workClause.split(RegExp(r'\buntil\b|直到|直至', caseSensitive: false)).first : workClause;
    final related = studyClause != null && workClauses.length == 1 && !moving &&
        sourceText != null && sourceText.length <= 4000 && !suggestionOnly
      ? _relatedTiming(sourceText, studyClause, subject) : null;
    if (related != null) groundedQuote = sourceText!;
    final base = related?.anchor ?? studyClause;
    final correction = related?.correction;
    final requestedDay = (correction == null ? null : _groundedDate(correction, now)) ??
      (base == null ? null : _groundedDate(base, now, moveDestination: moving));
    var requestedWindow = correction == null ? null : naturalStudyWindow(correction);
    var clocks = correction == null ? const <int>{} : _clockMinutes(correction);
    if (requestedWindow == null && clocks.isEmpty && base != null) {
      requestedWindow = naturalStudyWindow(base);
      clocks = _clockMinutes(base);
    }
    final requestedClock = clocks.length == 1 ? clocks.single : null;
    if (value['dueTimeKnown'] is! bool) _fail('response', 'The provider omitted deadline precision.');
    final knownTime = value['dueTimeKnown'] as bool;
    DateTime? due;
    if (value['dueAt'] != null) {
      final raw = _string(value['dueAt'], 40);
      due = DateTime.tryParse(raw);
      if (due == null || due.year < 2000 || due.year > 2100 ||
          !_validLocalDate(raw) || sourceText == null ||
          !_supportsDate(clause, due, now, moveDestination: moving) || (knownTime && (!raw.contains('T') || !_supportsTime(clause, due))) ||
          (!knownTime && (due.hour != 0 || due.minute != 0 || due.second != 0))) {
        _fail('response', 'A proposed deadline is not supported by the quoted source. Keep unknown dates empty.');
      }
      if (!knownTime) due = _dateOnly(due);
    } else if (knownTime) { _fail('response', 'A known deadline time needs a supported date.'); }
    final event = kind == TaskKind.exam;
    final proposedMinutes = event && value['minutes'] == null
      ? 0 : _integer(value['minutes'], event ? 0 : 5, 240);
    final statedMinutes = (correction == null ? null : naturalDurationMinutes(correction)) ??
      naturalDurationMinutes(workClause ?? clause);
    final minutes = statedMinutes == null ? proposedMinutes : _integer(statedMinutes, event ? 0 : 5, 240);
    final difficulty = _integer(value['difficulty'], 1, 3);
    final review = kind == TaskKind.review || kind == TaskKind.preview;
    final examReview = review && sourceText != null && _canSuggestExamReview(kind, subject, sourceText, now);
    final supportedWork = workClauses.isNotEmpty || examReview ||
      kind == TaskKind.homework && _actionableClause(clause) && hasPositiveIntent(clause, _workIntent);
    final bound = kind == TaskKind.homework ? due :
      examReview ? _examBoundary(sourceText, now, subject: subject) : null;
    final explicitWindow = requestedWindow != null || requestedClock != null;
    final choosesDay = scheduled != null || windowStart != null || explicitWindow;
    final proposedSchedule = choosesDay && requestedDay == null || windowStart != null && !explicitWindow;
    final effectiveDay = scheduled ?? requestedDay ?? _dateOnly(now);
    if (requestedDay != null && scheduled != null && !_sameDay(scheduled, requestedDay)) {
      _fail('response', 'The proposed study day conflicts with the requested study day.');
    }
    if (proposedSchedule && !supportedWork) {
      _fail('response', 'A study schedule needs a positive source-grounded study request or learning need.');
    }
    if (choosesDay && requestedDay == null &&
        (effectiveDay.isBefore(_dateOnly(now)) || (bound == null
          ? !_sameDay(effectiveDay, now)
          : kind == TaskKind.homework ? effectiveDay.isAfter(_dateOnly(bound))
            : !effectiveDay.isBefore(_dateOnly(bound))))) {
      _fail('response', 'The proposed study day is outside the grounded study goal.');
    }
    if (clocks.length > 1 && requestedWindow == null) {
      _fail('response', 'The requested study clock is ambiguous.');
    }
    if (requestedClock != null) {
      if (requestedWindow != null && (requestedClock < requestedWindow.startMinute ||
          requestedClock >= requestedWindow.endMinute) ||
          windowStart != null && windowStart != requestedClock ||
          windowEnd != null && requestedWindow != null && windowEnd > requestedWindow.endMinute) {
        _fail('response', 'The proposed study window conflicts with the requested study clock.');
      }
      windowStart ??= requestedClock;
      windowEnd ??= requestedWindow?.endMinute ?? min(1440, requestedClock + minutes);
    } else if (requestedWindow != null) {
      if (windowStart != null && (windowStart != requestedWindow.startMinute || windowEnd != requestedWindow.endMinute)) {
        _fail('response', 'The proposed study window conflicts with the requested study window.');
      }
      windowStart ??= requestedWindow.startMinute;
      windowEnd ??= requestedWindow.endMinute;
    }
    scheduled ??= requestedDay ?? (windowStart != null ? effectiveDay : null);
    if (kind == TaskKind.exam && (scheduled != null || windowStart != null || repeat != null)) {
      _fail('response', 'An exam is an event, not a recurring study block.');
    }
    // A requested work day is not an assignment deadline, even if the model
    // placed it in dueAt. Keep the grounded date in the correct calendar field.
    if (kind != TaskKind.exam && due != null && !_deadlineIntent.hasMatch(clause) && requestedDay != null) {
      scheduled ??= _dateOnly(due);
      due = null;
    }
    if (origin == 'suggested' && due != null) _fail('response', 'Suggested work cannot invent an assignment deadline.');
    final reason = _string(value['reason'], 1000);
    final steps = _list(value['steps'], 12).map((item) => _string(item, 240)).toList();
    return StudyTask(
      id: _id(), title: title, subject: subject, kind: kind, due: due,
      minutes: minutes, remainingSeconds: minutes * 60, difficulty: difficulty,
      sourceCaptureId: captureId, sourceQuote: groundedQuote, dueTimeKnown: due != null && knownTime,
      scheduledFor: scheduled, windowStartMinute: windowStart, windowEndMinute: windowEnd,
      editTargetId: targetId,
      suggested: origin == 'suggested' || review && proposedSchedule,
      reason: origin == 'suggested' || review && proposedSchedule
        ? 'Suggested work · proposed study schedule: $reason'
        : 'Assigned work · source review required: $reason',
      steps: steps,
    );
  }

  static String _wireKind(TaskKind kind) => switch (kind) {
    TaskKind.review => 'revision', TaskKind.preview => 'preparation',
    TaskKind.homework => 'homework', TaskKind.exam => 'exam',
  };
  static DateTime _dateOnly(DateTime value) => DateTime(value.year, value.month, value.day);
  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  static String _dateKey(DateTime value) => '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  static bool _validLocalDate(String raw) {
    final match = RegExp(r'^(20\d{2})-(\d{2})-(\d{2})(?:T([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d)(?:\.0{1,6})?)?)?$').firstMatch(raw);
    if (match == null) return false;
    final date = DateTime(int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
    return date.year == int.parse(match[1]!) && date.month == int.parse(match[2]!) && date.day == int.parse(match[3]!);
  }

  bool _supportsDate(String quote, DateTime due, DateTime now, {bool moveDestination = false}) {
    if (RegExp(r'\bnot\s+due\b|\bno\s+deadline\b|\b(?:date|deadline)\s*(?:is|:)?\s*(?:unknown|tbd|unspecified)\b',
      caseSensitive: false).hasMatch(quote)) {
      return false;
    }
    final supported = _groundedDate(quote, now, moveDestination: moveDestination);
    return supported != null && _sameDay(supported, due);
  }

  static DateTime? _groundedDate(String clause, DateTime now, {bool moveDestination = false}) {
    for (final match in RegExp(r'(?<![\d/-])\d{1,2}/\d{1,2}(?![\d/])').allMatches(clause)) {
      if (!RegExp(r'(?:\bdue|\bdeadline|\bby|\bbefore|\bon|\bdate)\s*(?:on|is|:)?\s*$',
        caseSensitive: false).hasMatch(clause.substring(0, match.start))) {
        return null;
      }
    }
    return naturalDate(clause, now, moveDestination: moveDestination);
  }

  static DateTime? _recurrenceEnd(String clause, DateTime now) {
    final cue = RegExp(r'\b(?:until|through|ending)\b|直到|直至|截至|到', caseSensitive: false).firstMatch(clause);
    return cue == null ? null : _groundedDate(clause.substring(cue.end), now);
  }

  static bool _mentionsSubject(String text, String subject) => text.toLowerCase()
    .replaceAllMapped(RegExp(r'数学|英语|物理|化学|生物|历史|语文|其他'),
      (match) => normalizeSubject(match[0]!).toLowerCase())
    .contains(normalizeSubject(subject).toLowerCase());

  static Set<int> _clockMinutes(String quote) {
    final clocks = <int>{};
    for (final m in RegExp(
      r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b|\b([01]?\d|2[0-3]):([0-5]\d)\b',
    ).allMatches(quote.toLowerCase())) {
      var hour = int.parse(m[1] ?? m[4]!);
      final minute = int.parse(m[2] ?? m[5] ?? '0');
      if (minute > 59) continue;
      if (m[3] != null) {
        if (hour < 1 || hour > 12) continue;
        hour = hour % 12 + (m[3] == 'pm' ? 12 : 0);
      }
      clocks.add(hour * 60 + minute);
    }
    return clocks;
  }

  bool _supportsTime(String quote, DateTime due) {
    final clocks = _clockMinutes(quote);
    return clocks.length == 1 && clocks.single == due.hour * 60 + due.minute &&
      due.second == 0 && due.millisecond == 0 && due.microsecond == 0;
  }
  static final _reviewIntent = RegExp(r'\b(?:review|revise|revising|reviewing)\b|复习|複習', caseSensitive: false);
  static final _moveIntent = RegExp(r'\b(?:move|reschedule|postpone)\b|改到|移到|推迟|挪到', caseSensitive: false);
  static final _deadlineIntent = RegExp(r'\b(?:due|deadline|submit|hand\s+in|by)\b|截止|交作业|提交|上交', caseSensitive: false);
  static final _weeklyIntent = RegExp(r'\b(?:weekly|each week|every week|once (?:a|per) week)\b|每周|每週', caseSensitive: false);
  static final _spacedIntent = RegExp(r'\b(?:spaced|spread|not just the night before)\b|每隔|分散|不要都挤|提前复习', caseSensitive: false);
  static final _mistakeIntent = RegExp(r'\b(?:wrong again|repeated mistakes?|keep (?:getting|making)|keep missing (?:[\w-]+ ){0,5}(?:questions?|problems?)|struggl\w*)\b|又.{0,20}错|反复.{0,10}错|总是.{0,10}错', caseSensitive: false);
  static List<String> _clauses(String text) => text
    .split(RegExp(r'[。！？!?；;\n]|(?<!\d)\.(?!\d)|，|,(?!\s*\d{4}\b)'))
    .map((part) => part.trim()).where((part) => part.isNotEmpty).toList();

  static bool _actionableClause(String clause) {
    if (RegExp(r'\b(?:was|were|yesterday|already completed|all assigned work completed)\b|昨天|已经完成|已完成|考完了|考过了',
      caseSensitive: false).hasMatch(clause) && !_mistakeIntent.hasMatch(clause)) {
      return false;
    }
    if (!_actionIntent.hasMatch(clause)) {
      return !RegExp(r"\b(?:not|no|never|don't|do not|cancel|skip)\b|不要|不用|无需|取消", caseSensitive: false).hasMatch(clause);
    }
    return hasPositiveIntent(clause, _actionIntent);
  }

  static final _actionIntent = RegExp(
    r'\b(?:review|revise|reviewing|revising|homework|worksheet|due|read|finish|move|reschedule|study|wrong|mistakes?)\b|复习|作业|截止|阅读|改到|移到|错|'
    '${examIntent.pattern}|${spokenStudy.pattern}',
    caseSensitive: false,
  );

  static String _question(String source, String zh, String en) =>
    RegExp(r'[\u3400-\u9fff]').hasMatch(source) ? zh : en;

  static bool _otherSubject(String clause, String subject) {
    const subjects = ['Math', 'English', 'Physics', 'Chemistry', 'Biology', 'History', 'Chinese', 'Other'];
    return subjects.any((other) => normalizeSubject(other).toLowerCase() != normalizeSubject(subject).toLowerCase() &&
      _mentionsSubject(clause, other));
  }

  static final _workIntent = RegExp(
    r'\b(?:do|work|study|complete|finish|start|read|write|homework|worksheet|assignment|review|revise|revising|reviewing|revisit|prepare|preparing|preparation|preview)\b|做|写|完成|开始|作业|阅读|复习|複習|预习|預習|备考|准备|準備|' + spokenStudy.pattern,
    caseSensitive: false);

  static List<String> _studyWorkClauses(String source, String quote, String subject) {
    return _clauses(source).where((part) => !_deadlineIntent.hasMatch(part) &&
      !hasPositiveIntent(part, examIntent) && hasPositiveIntent(part, _workIntent) &&
      !_otherSubject(part, subject) && (_mentionsSubject(part, subject) || quote.contains(part))).toList();
  }

  // Only explicit links can bring timing from outside the task's clause.
  // Keep the original quote intact and never inherit the other task's duration.
  static ({String anchor, String? correction})? _relatedTiming(
      String source, String work, String subject) {
    final index = source.indexOf(work);
    if (index < 0 || index != source.lastIndexOf(work)) return null;
    String? anchor;
    if (RegExp(r'^(?:同一时间|同一时段|at the same time\b)', caseSensitive: false).hasMatch(work)) {
      final previous = _clauses(source.substring(0, index)).lastOrNull;
      if (previous != null && _actionableClause(previous) &&
          hasPositiveIntent(previous, _workIntent) && !examIntent.hasMatch(previous) &&
          !_deadlineIntent.hasMatch(previous)) {
        anchor = previous;
      }
    }
    final rest = source.substring(index + work.length);
    final rephrase = RegExp(
      r'^[,，]\s*(?:(?:啊|哦)?(?:不对|说错了)[,，\s]*(?:改成|改为)?|改成|改为|(?:sorry|I mean)[,\s]+)(.+)$',
      caseSensitive: false,
    ).firstMatch(rest);
    final answer = RegExp(r'\nClarification:\s*([^,，\n]+)[,，]\s*(.+)$').firstMatch(rest);
    // A conflict answer replaces an existing window on the named task.
    // It cannot supply a missing date to one of several unscheduled requests.
    final replacesWindow = answer != null && _mentionsSubject(work, subject) &&
      normalizeSubject(answer[1]!.trim()).toLowerCase() == normalizeSubject(subject).toLowerCase() &&
      naturalStudyWindow(anchor ?? work) != null;
    final timing = replacesWindow ? answer[2]! : rephrase?[1];
    if (timing != null && isStudyTiming(timing)) {
      return (anchor: anchor ?? work, correction: timing);
    }
    return anchor == null ? null : (anchor: anchor, correction: null);
  }

  static void _checkSharedWindows(List<StudyTask> tasks, String source) {
    if (tasks.length < 2) return;
    final totals = <(DateTime, int, int), int>{};
    for (final task in tasks) {
      final day = task.scheduledFor;
      final start = task.windowStartMinute, end = task.windowEndMinute;
      if (day == null || start == null || end == null || task.suggested) continue;
      final slot = (day, start, end);
      final minutes = task.remaining;
      final total = totals[slot] = (totals[slot] ?? 0) + minutes;
      if (total > minutes && total > end - start) {
        throw ClarificationRequired([_question(source,
          '这段时间只有 ${end - start} 分钟，几项任务共需 $total 分钟。哪一科换个时间？请填“科目，日期和时间段”。',
          'These tasks need $total minutes in a ${end - start}-minute window. Which should move? Enter the subject, then a comma and a new day and time range.')]);
      }
    }
  }

  static String _taskClause(String quote, String subject, TaskKind kind) {
    final clauses = _clauses(quote).where(_actionableClause).toList();
    if (kind == TaskKind.homework) {
      final deadlines = clauses.where((part) => _deadlineIntent.hasMatch(part) && !_otherSubject(part, subject)).toList();
      if (deadlines.length == 1) return deadlines.single;
    }
    if (clauses.length == 1) return clauses.single;
    final subjectClauses = clauses.where((clause) =>
      _mentionsSubject(clause, subject)).toList();
    final relevant = subjectClauses.isNotEmpty ? subjectClauses : clauses;
    final typed = relevant.where((clause) => kind == TaskKind.exam
      ? examIntent.hasMatch(clause)
      : kind == TaskKind.homework ? _deadlineIntent.hasMatch(clause) : _reviewIntent.hasMatch(clause)).toList();
    return typed.length == 1 ? typed.single : relevant.length == 1 ? relevant.single : quote;
  }

  static bool _vagueReview(String text, StudySnapshot context) {
    if (!_reviewIntent.hasMatch(text) || _moveIntent.hasMatch(text)) return false;
    final stripped = text.toLowerCase()
      .replaceAll(RegExp(r'\b(?:review|revise|before|the|next|test|exam|please|i|need|to|want|help|me)\b|下次考试|考试前|下次|复习|帮我|请|一下|我要'), '')
      .replaceAll(RegExp(r'[\s.!?。！？,，]'), '');
    return stripped.isEmpty && context.tasks.where((task) => task.kind == TaskKind.exam && !task.done).length != 1;
  }

  static DateTime? _wireDate(dynamic value) {
    if (value == null) return null;
    final raw = _string(value, 10);
    if (raw.length != 10 || !_validLocalDate(raw)) {
      _fail('response', 'Study and recurrence dates must be valid local calendar days.');
    }
    return DateTime.parse(raw);
  }

  Future<StudyTask> _resolveEdit(StudyTask draft, String source, StudySnapshot context, DateTime now) async {
    if (!_moveIntent.hasMatch(source)) {
      if (draft.editTargetId.isNotEmpty) _fail('response', 'An edit target requires an explicit change request.');
      return draft;
    }
    final lower = source.toLowerCase();
    final destination = naturalDate(source, now, moveDestination: true);
    final mentions = naturalDates(source, now);
    final oldDates = mentions.where((mention) => destination == null || !_sameDay(mention.date, destination)).toList();
    var candidates = context.tasks.where((task) {
      if (task.done || task.kind != draft.kind) return false;
      if (!lower.contains(task.title.toLowerCase()) &&
          !_mentionsSubject(source, task.subject)) {
        return false;
      }
      final oldDay = task.scheduledFor ?? task.due;
      return oldDates.isEmpty || oldDay != null && oldDates.any((mention) => _sameDay(mention.date, oldDay));
    }).toList();
    final named = candidates.where((task) => lower.contains(task.title.toLowerCase())).toList();
    if (named.isNotEmpty) candidates = named;
    if (candidates.length != 1 || destination == null) {
      throw ClarificationRequired([_question(source,
        '要移动哪一个已有任务？请补充任务名称、原日期和新日期。',
        'Which existing task should move? Include its name, original day, and new day.')]);
    }
    final target = candidates.single;
    if (draft.editTargetId.isNotEmpty && draft.editTargetId != target.id) {
      _fail('response', 'The proposed edit target does not match the requested existing task.');
    }
    final duration = naturalDurationMinutes(source);
    final window = naturalStudyWindow(source);
    final moveDeadline = target.kind == TaskKind.exam || _deadlineIntent.hasMatch(source);
    final movedDue = moveDeadline && target.dueTimeKnown && target.due != null
      ? DateTime(destination.year, destination.month, destination.day, target.due!.hour, target.due!.minute)
      : destination;
    final due = moveDeadline ? movedDue
      : target.kind == TaskKind.review || target.kind == TaskKind.preview ? null : target.due;
    return target.copyWith(
      id: _id(), due: due, dueTimeKnown: due != null && target.dueTimeKnown,
      scheduledFor: moveDeadline ? target.scheduledFor : destination,
      windowStartMinute: window?.startMinute ?? target.windowStartMinute,
      windowEndMinute: window?.endMinute ?? target.windowEndMinute,
      minutes: duration ?? target.minutes,
      sourceCaptureId: draft.sourceCaptureId, sourceQuote: draft.sourceQuote,
      editTargetId: target.id, editBaseHash: await taskEditHash(target),
      reason: draft.reason,
    );
  }

  static final _studyIntent = RegExp(
    r'\b(?:review|revise|reviewing|revising|prepare|preparing|preparation|preview|study|studying)\b|复习|複習|预习|預習|备考|準備|准备',
    caseSensitive: false);

  static int? _statedRepeatDays(String clause) {
    if (_weeklyIntent.hasMatch(clause)) return 7;
    final every = RegExp(r'\bevery\s+([\w -]+?)\s+(days?|weeks?)\b|每(?:隔)?([零〇一二两三四五六七八九十百\d]+)(天|周|週)',
      caseSensitive: false).firstMatch(clause);
    if (every == null) return null;
    final number = naturalCardinal(every[1] ?? every[3]!);
    return number == null ? null : number *
      (RegExp(r'week|周|週', caseSensitive: false).hasMatch(every[2] ?? every[4]!) ? 7 : 1);
  }

  static bool _canSuggestExamReview(TaskKind kind, String subject, String source, DateTime now) {
    if (kind != TaskKind.review && kind != TaskKind.preview) return false;
    final goal = _examBoundary(source, now, subject: subject);
    if (goal == null || !goal.isAfter(_dateOnly(now))) return false;
    final clauses = _clauses(source);
    final exams = clauses.where((clause) => hasPositiveIntent(clause, examIntent) &&
      _actionableClause(clause) && naturalDate(clause, now)?.isAfter(_dateOnly(now)) == true).toList();
    if (!exams.any((clause) => normalizeSubject(_examSubject(clause, const [])).toLowerCase() ==
        normalizeSubject(subject).toLowerCase())) {
      return false;
    }
    final inheritsSubject = exams.length == 1 && _mentionsSubject(exams.single, subject);
    for (final clause in clauses) {
      final mistakes = hasPositiveIntent(clause, _mistakeIntent);
      if ((!hasPositiveIntent(clause, _studyIntent) && !mistakes) || !_actionableClause(clause)) continue;
      if (_mentionsSubject(clause, subject)) return true;
      if (!inheritsSubject) continue;
      if (mistakes) {
        const subjects = ['Math', 'English', 'Physics', 'Chemistry', 'Biology', 'History', 'Chinese', 'Other'];
        if (!subjects.any((other) => normalizeSubject(other) != normalizeSubject(subject) &&
            _mentionsSubject(clause, other))) {
          return true;
        }
      } else {
        // A subjectless continuation can inherit one explicit exam, never a
        // different named subject ("review math" leaves "math" here).
        final remainder = clause.toLowerCase().replaceAll(RegExp(
          r'\b(?:i|we|my|please|help|me|need|want|to|start|begin|review|revise|reviewing|revising|prepare|preparing|preparation|preview|study|studying|now|today|tomorrow|tonight|evening|morning|afternoon|for|it|this|that|the|exam|test|before|next|not|just|night)\b|帮我|请|现在|今天|明天|晚上|开始|提前|复习|预习|备考|准备|考试|考前',
          caseSensitive: false), '').replaceAll(RegExp(r'[\s.!?。！？,，]'), '');
        if (remainder.isEmpty) return true;
      }
    }
    return false;
  }

  static StudyTask _proposedStudy(StudyTask task) => task.suggested ? task : task.copyWith(
    suggested: true,
    reason: 'Suggested work · proposed review schedule: ${task.reason.replaceFirst(
      RegExp(r'^(?:Assigned work · source review required: |Suggested work · )'), '')}',
  );

  List<StudyTask> _expand(StudyTask task, Map<String, dynamic> raw, String source, DateTime now) {
    var interval = raw['repeatEveryDays'] == null ? null : _integer(raw['repeatEveryDays'], 1, 365);
    var until = _wireDate(raw['repeatUntil']);
    final clause = _taskClause(task.sourceQuote, task.subject, task.kind);
    final statedInterval = _statedRepeatDays(clause) ?? _statedRepeatDays(task.sourceQuote);
    final inferred = interval != null && statedInterval == null;
    if (interval != null && (statedInterval != null
        ? interval != statedInterval : !_canSuggestExamReview(task.kind, task.subject, source, now))) {
      _fail('response', 'The recurrence interval is not supported by the source.');
    }
    if (task.kind != TaskKind.exam && statedInterval != null) {
      interval ??= statedInterval;
      until ??= _examBoundary(source, now, subject: task.subject) ?? _recurrenceEnd(clause, now);
      if (until == null) {
        throw ClarificationRequired([_question(source, '重复复习到哪一天？', 'Until which day should this review repeat?')]);
      }
    }
    if (interval == null) return [task];
    if (task.kind == TaskKind.exam || task.editTargetId.isNotEmpty) {
      _fail('response', 'Exams and edits cannot expand into recurring study tasks.');
    }
    final boundary = until!;
    final groundedEnd = _examBoundary(source, now, subject: task.subject);
    final statedEnd = _recurrenceEnd(clause, now);
    if (groundedEnd == null ? statedEnd == null || !_sameDay(statedEnd, boundary) : !_sameDay(groundedEnd, boundary)) {
      _fail('response', 'The recurrence end date is not supported by the source.');
    }
    final start = task.scheduledFor ?? _dateOnly(now);
    final days = DateTime.utc(boundary.year, boundary.month, boundary.day)
      .difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    if (start.isBefore(_dateOnly(now)) || boundary.isBefore(start) || days > 365) {
      _fail('response', 'Recurring study must stay within the next 365 days.');
    }
    final examEnd = groundedEnd != null;
    final occurrence = inferred ? _proposedStudy(task) : task;
    final occurrences = <StudyTask>[];
    for (var day = start; examEnd ? day.isBefore(boundary) : !day.isAfter(boundary);
        day = DateTime(day.year, day.month, day.day + interval)) {
      if (occurrences.length == 2000) _fail('response', 'A study request may contain at most 2,000 occurrences.');
      occurrences.add(occurrence.copyWith(id: _id(), scheduledFor: day));
    }
    return occurrences;
  }

  static DateTime? _examBoundary(String source, DateTime now, {String? subject}) {
    DateTime? result;
    for (final clause in _clauses(source)) {
      if (!hasPositiveIntent(clause, examIntent) || !_actionableClause(clause)) continue;
      if (subject != null && !_mentionsSubject(clause, subject)) continue;
      final date = naturalDate(clause, now);
      if (date == null || date.isBefore(_dateOnly(now))) continue;
      if (result != null && !_sameDay(result, date)) return null;
      result = date;
    }
    return result;
  }

  static String _examSubject(String clause, List<StudyTask> tasks) {
    final lower = clause.toLowerCase();
    for (final task in tasks) {
      if (_mentionsSubject(lower, task.subject)) return task.subject;
    }
    final english = RegExp(r"(?:my\s+|a\s+|an\s+|the\s+|there'?s\s+a\s+)?([a-z][a-z -]*?)\s+(?:exam|test|quiz)\b",
      caseSensitive: false).firstMatch(clause);
    if (english != null) return english[1]!.trim();
    final spoken = spokenExam.firstMatch(clause);
    if (spoken != null) return spoken[1]!;
    final chinese = RegExp(r'([\u3400-\u9fff]{1,12})(?:考试|测验)').firstMatch(clause);
    if (chinese != null) {
      return chinese[1]!.replaceFirst(RegExp(r'^.*(?:后|天|周|有|的)'), '').trim();
    }
    return '';
  }

  static void _retainExamFacts(List<StudyTask> tasks, List<String> clauses, DateTime now, String captureId) {
    for (final clause in clauses) {
      if (!hasPositiveIntent(clause, examIntent) || !_actionableClause(clause)) continue;
      final date = naturalDate(clause, now);
      if (date == null || date.isBefore(_dateOnly(now))) continue;
      final subject = _examSubject(clause, tasks);
      if (subject.isEmpty || tasks.any((task) => task.kind == TaskKind.exam &&
          task.subject.toLowerCase() == subject.toLowerCase() && task.due != null && _sameDay(task.due!, date))) {
        continue;
      }
      final undated = tasks.indexWhere((task) => task.kind == TaskKind.exam &&
        task.subject.toLowerCase() == subject.toLowerCase() && task.due == null);
      if (undated >= 0) {
        tasks[undated] = tasks[undated].copyWith(due: date);
        continue;
      }
      tasks.add(StudyTask(id: _id(), title: '$subject ${_question(clause, '考试', 'exam')}',
        subject: subject, kind: TaskKind.exam, due: date, dueTimeKnown: false,
        minutes: 0, remainingSeconds: 0, sourceCaptureId: captureId, sourceQuote: clause,
        reason: _question(clause, '原文明确提到的考试日期；不是复习任务。', 'Exam date stated in the source; not a study block.')));
    }
  }

  static void _retainFocusedReview(List<StudyTask> tasks, List<String> clauses, DateTime now, String captureId) {
    for (final clause in clauses) {
      if (!hasPositiveIntent(clause, _mistakeIntent) || !_actionableClause(clause)) continue;
      if (tasks.any((task) => task.kind == TaskKind.review && task.sourceQuote.contains(clause))) continue;
      final exams = tasks.where((task) => task.kind == TaskKind.exam).toList();
      if (exams.length != 1) continue;
      final subject = exams.single.subject;
      if (_otherSubject(clause, subject)) continue;
      tasks.add(StudyTask(id: _id(), title: _question(clause, '$subject：复习反复出错的题目', '$subject: review repeated mistakes'),
        subject: subject, kind: TaskKind.review, due: null, minutes: 30, remainingSeconds: 1800,
        suggested: true, sourceCaptureId: captureId, sourceQuote: clause,
        reason: _question(clause, '可选复习建议：原文提到反复出错，未推断分数或掌握程度。',
          'Optional focused review based on stated repeated mistakes, without inferring grades or mastery.'),
        steps: [_question(clause, '重做原文提到的错题，记录出错步骤。', 'Rework the stated missed questions and note the error steps.')]));
    }
  }

  static void _scheduleRequestedReview(List<StudyTask> tasks, String source, DateTime now) {
    if (!_spacedIntent.hasMatch(source) && !_weeklyIntent.hasMatch(source)) return;
    final groups = <String, List<int>>{};
    for (var i = 0; i < tasks.length; i++) {
      final task = tasks[i];
      if ((task.kind == TaskKind.review || task.kind == TaskKind.preview) &&
          task.editTargetId.isEmpty) {
        groups.putIfAbsent(task.subject.toLowerCase(), () => []).add(i);
      }
    }
    for (final indices in groups.values) {
      final exam = _examBoundary(source, now, subject: tasks[indices.first].subject);
      if (exam == null) continue;
      final template = tasks[indices.first];
      final inferred = (_statedRepeatDays(_taskClause(source, template.subject, template.kind)) ??
        _statedRepeatDays(template.sourceQuote)) == null;
      if (inferred && !_canSuggestExamReview(template.kind, template.subject, source, now)) continue;
      final days = DateTime.utc(exam.year, exam.month, exam.day)
        .difference(DateTime.utc(now.year, now.month, now.day)).inDays;
      if (days <= 0 || days > 365) {
        _fail('response', 'Distributed study must stay within the next 365 days.');
      }
      if (indices.length == 1) {
        final index = indices.single;
        final task = inferred ? _proposedStudy(tasks[index]) : tasks[index];
        final start = task.scheduledFor ?? _dateOnly(now);
        tasks[index] = task.copyWith(scheduledFor: start);
        for (var day = DateTime(start.year, start.month, start.day + 7); day.isBefore(exam);
            day = DateTime(day.year, day.month, day.day + 7)) {
          tasks.add(task.copyWith(id: _id(), scheduledFor: day));
        }
      } else {
        for (var i = 0; i < indices.length; i++) {
          if (tasks[indices[i]].scheduledFor != null) continue;
          final offset = (i * days / indices.length).floor();
          final task = inferred ? _proposedStudy(tasks[indices[i]]) : tasks[indices[i]];
          tasks[indices[i]] = task.copyWith(scheduledFor: DateTime(now.year, now.month, now.day + offset));
        }
      }
    }
  }


  void close() {
    _closed = true;
    if (_ownsGateway) gateway.close();
  }

  static String _id() =>
      'ai-${DateTime.now().microsecondsSinceEpoch}-${List.generate(12, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  static Never _fail(String code, String message) =>
      throw AiException(code, message);
  static Map<String, dynamic> _object(dynamic value) {
    if (value is! Map<String, dynamic>) {
      _fail('response', 'The provider returned a non-object structured value.');
    }
    return value;
  }

  static List<dynamic> _list(dynamic value, int max) {
    if (value is! List || value.length > max) {
      _fail(
        'response',
        'The provider returned an invalid or oversized collection.',
      );
    }
    return value;
  }

  static String _string(dynamic value, int max, {bool allowEmpty = false}) {
    if (value is! String ||
        value.length > max ||
        (!allowEmpty && value.trim().isEmpty)) {
      _fail('response', 'The provider returned missing or oversized text.');
    }
    return value;
  }

  static int _integer(dynamic value, int min, int max) {
    if (value is! int || value < min || value > max) {
      _fail(
        'response',
        'The provider returned an out-of-bounds task estimate.',
      );
    }
    return value;
  }

  static void _keys(Map<String, dynamic> value, Set<String> allowed) {
    if (value.length != allowed.length || allowed.any((key) => !value.containsKey(key))) {
      _fail('response', 'The provider returned unsupported structured fields.');
    }
  }

  static void _checkDepth(String text) {
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for (final c in text.codeUnits) {
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (c == 92) {
          escaped = true;
        } else if (c == 34) {
          quoted = false;
        }
      } else if (c == 34) {
        quoted = true;
      } else if (c == 123 || c == 91) {
        if (++depth > 32) {
          _fail('response', 'Provider JSON is nested too deeply.');
        }
      } else if (c == 125 || c == 93) {
        depth--;
      }
    }
  }

}
