import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:studyorbit/domain/task.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/services/hosted_ai.dart';
import 'package:studyorbit/services/study_ai.dart';

final now = DateTime(2026, 11, 15, 17);
const source = 'Math worksheet due tomorrow at 17:00.';
Map<String, dynamic> generatedTask() => {
  'title': 'Math worksheet', 'subject': 'Math', 'kind': 'homework',
  'origin': 'assigned', 'minutes': 30, 'difficulty': 2,
  'dueAt': '2026-11-16T17:00:00', 'dueTimeKnown': true,
  'scheduledFor': null, 'windowStartMinute': null, 'windowEndMinute': null,
  'editTargetId': '', 'repeatEveryDays': null, 'repeatUntil': null,
  'sourceQuote': source, 'reason': 'The source assigns a worksheet.',
  'steps': ['Read the worksheet'], 'evidenceCaptureId': '', 'basis': '', 'basisValue': '',
};
Map<String, dynamic> emptyAdvice() => {
  'order': <String>[], 'dependencies': <String, dynamic>{},
  'reasons': <String, dynamic>{}, 'suggestions': <dynamic>[],
};
http.Response jsonResponse(Object value, {int status = 200, Map<String, String>? headers}) =>
  http.Response(jsonEncode(value), status, headers: {'content-type': 'application/json', ...?headers});

StudyAiClient clientFor(Map<String, dynamic> Function(Map<String, dynamic>) respond, {
  void Function(http.Request)? inspect,
  String finish = 'stop',
}) {
  final csrf = List.filled(64, 'c').join();
  final cookie = 'studyorbit_session=${List.filled(43, 's').join()}';
  final gateway = HostedAiGateway(origin: Uri.parse('http://127.0.0.1:8787'),
    client: MockClient((request) async {
      inspect?.call(request);
      if (request.url.path == '/api/session') {
        return jsonResponse({
          'authenticated': true, 'configured': true, 'requiresInvite': false,
          'provider': 'test.invalid', 'model': 'test-model', 'remaining': 20,
          'dailyLimit': 20, 'csrfToken': csrf,
        }, headers: {'set-cookie': '$cookie; HttpOnly; SameSite=Strict; Path=/'});
      }
      expect(request.headers['X-CSRF-Token'], csrf);
      expect(request.headers['Cookie'], cookie);
      expect(request.headers['Origin'], 'http://127.0.0.1:8787');
      expect(request.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body.keys.toSet(), {'operation', 'input', 'consent'});
      expect(body['consent'], isTrue);
      return jsonResponse({'choices': [{
        'finish_reason': finish,
        'message': {'content': jsonEncode(respond(body))},
      }]});
    }));
  addTearDown(gateway.close);
  final client = StudyAiClient(gateway: gateway);
  addTearDown(client.close);
  return client;
}
Future<List<StudyTask>> extract(StudyAiClient client, {
  String text = source, bool consent = true, StudySnapshot? context, DateTime? at,
}) => client.extractTasks(text: text, captureId: 'capture', now: at ?? now,
  context: context ?? StudySnapshot(), consent: consent);
Future<PlanAdvice> plan(StudyAiClient client, StudySnapshot context, {DateTime? day}) =>
  client.advisePlan(context: context, day: day ?? now, now: now, consent: true);
Matcher get responseError => throwsA(isA<AiException>().having((error) => error.code, 'code', 'response'));
StudyTask localTask(String id, {int remainingSeconds = 900, bool done = false, DateTime? deferred}) =>
  StudyTask(id: id, title: 'Work $id', subject: 'Math', due: null,
    minutes: 60, remainingSeconds: remainingSeconds, spentSeconds: 2700,
    done: done, deferredUntil: deferred, steps: ['Read source']);

void main() {
  test('consent prevents even session traffic and closed client cannot send', () async {
    var calls = 0;
    final client = clientFor((_) => {'tasks': [], 'questions': []}, inspect: (_) => calls++);
    await expectLater(extract(client, consent: false),
      throwsA(isA<AiException>().having((e) => e.code, 'code', 'consent')));
    await expectLater(extract(client, text: 'Review before the next test.', consent: false),
      throwsA(isA<AiException>().having((e) => e.code, 'code', 'consent')));
    expect(calls, 0);
    client.close();
    await expectLater(extract(client), throwsA(isA<AiException>().having((e) => e.code, 'code', 'closed')));
    await expectLater(extract(client, text: '复习'),
      throwsA(isA<AiException>().having((e) => e.code, 'code', 'closed')));
    expect(calls, 0);
  });

  test('grounded extraction returns reviewable immutable task with precise deadline', () async {
    final client = clientFor((_) => {'tasks': [generatedTask()], 'questions': []});
    final tasks = await extract(client);
    expect(tasks.single.done, isFalse);
    expect(tasks.single.suggested, isFalse);
    expect(tasks.single.remainingSeconds, 1800);
    expect(tasks.single.due, DateTime(2026, 11, 16, 17));
    expect(tasks.single.dueTimeKnown, isTrue);
    expect(tasks.single.sourceCaptureId, 'capture');
    expect(tasks.single.sourceQuote, source);
  });

  test('current extraction source is not duplicated as historical plan evidence', () async {
    final client = clientFor((body) {
      final input = body['input'];
      expect(input['sourceText'], source);
      expect((input['context']['recentTextEvidence'] as List).map((item) => item['id']), ['earlier-feedback']);
      return {'tasks': [generatedTask()], 'questions': []};
    });
    final result = await extract(client, context: StudySnapshot(evidence: [
      TextEvidence(id: 'capture', text: source, createdAt: now),
      TextEvidence(id: 'earlier-identical-retry', text: source, createdAt: DateTime(2026, 11, 14)),
      TextEvidence(id: 'earlier-feedback', text: 'Revisit fractions.', createdAt: DateTime(2026, 11, 14), feedback: true),
    ]));
    expect(result.single.sourceCaptureId, 'capture');
    expect(result.single.due, DateTime(2026, 11, 16, 17));
  });

  test('unknown exam duration stays zero while study durations remain required', () async {
    const text = 'Math exam tomorrow.';
    final value = generatedTask()..addAll({
      'kind': 'exam', 'sourceQuote': text, 'dueAt': '2026-11-16',
      'dueTimeKnown': false, 'minutes': null,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final event = (await extract(client, text: text)).single;
    expect(event.minutes, 0);
    expect(event.remainingSeconds, 0);
    expect(StudyTask.fromJson(event.toJson()).minutes, 0);
    for (final minutes in [null, 0]) {
      final invalid = generatedTask()..['minutes'] = minutes;
      await expectLater(extract(clientFor((_) => {'tasks': [invalid], 'questions': []})), responseError);
    }
  });

  test('explicit clarification binds one vague review to its answered subject and study time', () async {
    const text = '复习\nClarification: 数学，明天晚上半小时';
    final value = generatedTask()..addAll({
      'title': '复习数学', 'subject': 'Math', 'kind': 'revision',
      'sourceQuote': '复习', 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-16', 'windowStartMinute': 1080, 'windowEndMinute': 1320,
      'minutes': 45,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final task = (await extract(client, text: text)).single;
    expect(task.kind, TaskKind.review);
    expect(task.subject, 'Math');
    expect(task.scheduledFor, DateTime(2026, 11, 16));
    expect(task.windowStartMinute, 1080);
    expect(task.windowEndMinute, 1320);
    expect(task.minutes, 30);
    expect(task.due, isNull);
    expect(task.sourceQuote, text);
  });

  for (final fixture in [
    ('复习\nClarification: 数学，明天晚上半小时', 'Physics'),
    ('复习数学，复习物理\nClarification: 数学，明天晚上半小时', 'Math'),
    ('复习\nClarification: 数学，历史考试明天', 'Math'),
  ]) {
    test('clarification cannot lend another task or subject a date: ${fixture.$1}', () async {
      final value = generatedTask()..addAll({
        'kind': 'revision', 'subject': fixture.$2, 'sourceQuote': '复习',
        'dueAt': null, 'dueTimeKnown': false, 'scheduledFor': '2026-11-16',
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      await expectLater(extract(client, text: fixture.$1), responseError);
    });
  }

  test('completed feedback may correctly produce no new assigned work', () async {
    final client = clientFor((_) => {'tasks': [], 'questions': []});
    expect(await extract(client, text: 'Graded worksheet returned. All assigned work completed.'), isEmpty);
  });

  for (final invalid in ['quote', 'deadline', 'clock', 'assignedSuggestion', 'unknownField', 'missingField', 'timezone', 'nonzeroSeconds']) {
    test('rejects ungrounded or malformed $invalid as a whole', () async {
      final task = generatedTask();
      switch (invalid) {
        case 'quote': task['sourceQuote'] = 'Invented quote';
        case 'deadline': task['dueAt'] = '2026-11-18T17:00:00';
        case 'clock': task['dueAt'] = '2026-11-16T18:00:00';
        case 'assignedSuggestion': task['origin'] = 'suggested';
        case 'unknownField': task['apiKey'] = 'not-allowed';
        case 'missingField': task.remove('dueAt');
        case 'timezone': task['dueAt'] = '2026-11-16T17:00:00Z';
        case 'nonzeroSeconds': task['dueAt'] = '2026-11-16T17:00:23';
      }
      final client = clientFor((_) => {'tasks': [generatedTask(), task], 'questions': []});
      await expectLater(extract(client), responseError);
    });
  }

  test('partial provider completion is never accepted', () async {
    final client = clientFor((_) => {'tasks': [generatedTask()], 'questions': []}, finish: 'length');
    await expectLater(extract(client), responseError);
  });

  for (final fixture in [
    ('Worksheet due tomorrow.', '2026-11-16', false),
    ('Worksheet due 11/16.', '2026-11-16', false),
    ('Worksheet due November 16.', '2026-11-16', false),
    ('Worksheet due 16 November 2026.', '2026-11-16', false),
    ('Worksheet due Nov 16, 2027.', '2027-11-16', false),
    ('Worksheet due next Sunday.', '2026-11-22', false),
    ('Worksheet due 2026-11-16 at 5 pm.', '2026-11-16T17:00:00', true),
  ]) {
    test('grounds supported date ${fixture.$1}', () async {
      final task = generatedTask()..addAll({
        'sourceQuote': fixture.$1, 'dueAt': fixture.$2, 'dueTimeKnown': fixture.$3,
      });
      final client = clientFor((_) => {'tasks': [task], 'questions': []});
      final result = (await extract(client, text: fixture.$1)).single;
      expect(result.due, DateTime.parse(fixture.$2));
      expect(result.dueTimeKnown, fixture.$3);
    });
  }
  for (final text in ['Worksheet questions 11/16.',
    'Worksheet due tomorrow at 17:00 or 18:00.']) {
    test('ambiguous dates and question fractions cannot ground a chosen deadline: $text', () async {
      final task = generatedTask()..['sourceQuote'] = text;
      final client = clientFor((_) => {'tasks': [task], 'questions': []});
      await expectLater(extract(client, text: text), responseError);
    });
  }

  test('explicit years outside the model range cannot turn into this year', () async {
    for (final quote in [
      'Worksheet due 16 November 1999.',
      'Worksheet due November 16, 2101.',
    ]) {
      final task = generatedTask()..addAll({
        'sourceQuote': quote,
        'dueAt': '2026-11-16',
        'dueTimeKnown': false,
      });
      final client = clientFor((_) => {'tasks': [task], 'questions': []});
      await expectLater(extract(client, text: quote), responseError);
    }
  });

  test('unknown dates remain null, date-only does not invent a clock', () async {
    final task = generatedTask()..addAll({'sourceQuote': 'Read chapter 4.', 'dueAt': null, 'dueTimeKnown': false});
    final client = clientFor((_) => {'tasks': [task], 'questions': []});
    final result = (await extract(client, text: 'Read chapter 4.')).single;
    expect(result.due, isNull);
    expect(result.dueTimeKnown, isFalse);
  });

  test('context sends confirmed remaining work and actual evidence/focus, never drafts or invented task dates', () async {
    final state = StudySnapshot(
      tasks: [localTask('ready'), localTask('exhausted', remainingSeconds: 0),
        localTask('done', done: true), localTask('later', deferred: DateTime(2026, 11, 18))],
      drafts: [localTask('secret-draft')],
      tomorrowSubjects: {'Math'}, coursesDate: DateTime(2026, 11, 16),
      history: [HistoryEntry('Focus saved', DateTime(2026, 11, 15, 16, 30))],
      evidence: [TextEvidence(id: 'graded', text: 'Feedback: review fractions.', createdAt: DateTime(2026, 11, 15, 15), feedback: true)],
      focusRecords: [StudyFocusRecord(id: 'focus', taskId: 'ready', taskTitle: 'Work ready',
        subject: 'Math', startedAt: DateTime(2026, 11, 15, 16),
        endedAt: DateTime(2026, 11, 15, 16, 20), focusedSeconds: 900)],
    );
    final client = clientFor((body) {
      final input = body['input'] as Map<String, dynamic>;
      expect(input['eligibleTaskIds'], ['ready']);
      final context = input['context'] as Map<String, dynamic>;
      final tasks = context['confirmedTasks'] as List;
      expect(tasks.length, 4);
      expect(tasks.first['minutes'], 15);
      expect(tasks.first['remainingSeconds'], 900);
      expect(tasks.first['spentSeconds'], 2700);
      expect(tasks.first.containsKey('createdAt'), isFalse);
      expect(tasks.first.containsKey('updatedAt'), isFalse);
      expect(tasks.first['steps'][0]['id'], 'ready-step-0');
      expect(tasks[1]['stage'], 'ready');
      expect(context['recentFocusRecords'][0]['focusedSeconds'], 900);
      expect(context['recentTextEvidence'][0]['feedback'], isTrue);
      expect(context['preferences']['coursesDate'], '2026-11-16');
      expect(context['preferences']['tomorrowCourses'], ['Math']);
      expect(jsonEncode(context), isNot(contains('secret-draft')));
      return emptyAdvice();
    });
    await plan(client, state);
  });

  for (final date in [null, DateTime(2026, 11, 14), DateTime(2026, 11, 19)]) {
    test('undated/stale/unrelated course context is excluded: $date', () async {
      final client = clientFor((body) {
        final prefs = body['input']['context']['preferences'];
        expect(prefs['tomorrowCourses'], isEmpty);
        expect(prefs['coursesDate'], isNull);
        return emptyAdvice();
      });
      await plan(client, StudySnapshot(tomorrowSubjects: {'Math'}, coursesDate: date));
    });
  }

  for (final invalid in ['unknownOrder', 'duplicateOrder', 'unknownDependency', 'cycle', 'unknownReason', 'doneOrder', 'exhaustedOrder']) {
    test('rejects invalid advisory graph $invalid', () async {
      final advice = emptyAdvice();
      switch (invalid) {
        case 'unknownOrder': advice['order'] = ['other'];
        case 'duplicateOrder': advice['order'] = ['a', 'a'];
        case 'unknownDependency': advice['dependencies'] = {'a': ['other']};
        case 'cycle': advice['dependencies'] = {'a': ['b'], 'b': ['a']};
        case 'unknownReason': advice['reasons'] = {'other': 'invented'};
        case 'doneOrder': advice['order'] = ['done'];
        case 'exhaustedOrder': advice['order'] = ['exhausted'];
      }
      final client = clientFor((_) => advice);
      await expectLater(plan(client, StudySnapshot(tasks: [localTask('a'), localTask('b'),
        localTask('done', done: true), localTask('exhausted', remainingSeconds: 0)])), responseError);
    });
  }

  test('feedback-grounded review is an optional undated suggestion, not assigned work', () async {
    const feedback = 'Teacher feedback: revisit fraction division.';
    final suggestion = generatedTask()..addAll({
      'kind': 'revision', 'origin': 'suggested', 'dueAt': null, 'dueTimeKnown': false,
      'sourceQuote': feedback, 'evidenceCaptureId': 'feedback',
    });
    final client = clientFor((_) => emptyAdvice()..['suggestions'] = [suggestion]);
    final result = await plan(client, StudySnapshot(evidence: [TextEvidence(
      id: 'feedback', text: feedback, createdAt: DateTime(2026, 11, 14), feedback: true)]));
    expect(result.suggestions.single.kind, TaskKind.review);
    expect(result.suggestions.single.suggested, isTrue);
    expect(result.suggestions.single.done, isFalse);
    expect(result.suggestions.single.due, isNull);
  });

  for (final invalid in ['unknownEvidence', 'unsentEvidence', 'unsentQuoteTail', 'staleCourse', 'deadline', 'assigned']) {
    test('rejects suggestion with $invalid', () async {
      final suggestion = generatedTask()..addAll({'kind': 'revision', 'origin': 'suggested',
        'dueAt': null, 'dueTimeKnown': false, 'evidenceCaptureId': 'unknown'});
      var state = StudySnapshot();
      switch (invalid) {
        case 'unknownEvidence': break;
        case 'unsentEvidence':
          state = StudySnapshot(evidence: List.generate(21, (i) => TextEvidence(
            id: '$i', text: source, createdAt: DateTime(2026, 11, 15, 10, i))));
          suggestion['evidenceCaptureId'] = '0';
        case 'unsentQuoteTail':
          state = StudySnapshot(evidence: [TextEvidence(id: 'tail',
            text: '${List.filled(12000, 'x').join()}$source', createdAt: DateTime(2026, 11, 15))]);
          suggestion['evidenceCaptureId'] = 'tail';
        case 'staleCourse': suggestion.addAll({'evidenceCaptureId': '', 'sourceQuote': '',
          'basis': 'tomorrowCourse', 'basisValue': 'Math'});
          state = StudySnapshot(tomorrowSubjects: {'Math'}, coursesDate: DateTime(2026, 11, 14));
        case 'deadline': suggestion.addAll({'evidenceCaptureId': '', 'sourceQuote': '',
          'basis': 'weakSubject', 'basisValue': 'Math', 'dueAt': '2026-11-16'});
          state = StudySnapshot(tasks: [localTask('weak').copyWith(weak: true)]);
        case 'assigned': suggestion['origin'] = 'assigned';
      }
      final client = clientFor((_) => emptyAdvice()..['suggestions'] = [suggestion]);
      await expectLater(plan(client, state), responseError);
    });
  }

  test('partial completion never creates drafts', () async {
    final client = clientFor((_) => {'tasks': [generatedTask()], 'questions': []}, finish: 'length');
    await expectLater(extract(client), responseError);
  });

  for (final entry in <String, String>{
    'Finish worksheet due 11/16.': '2026-11-16',
    'Finish worksheet due Nov 16, 2026.': '2026-11-16',
    'Finish worksheet due 2026-11-16.': '2026-11-16',
    'Finish worksheet due Monday.': '2026-11-16',
    'Finish worksheet due next Sunday.': '2026-11-22',
    'Finish worksheet due in 2 days.': '2026-11-17',
    'Finish worksheet due the day after tomorrow.': '2026-11-17',
  }.entries) {
    test('date-only grounding: ${entry.key}', () async {
      final value = generatedTask()..addAll({
        'sourceQuote': entry.key, 'dueAt': entry.value, 'dueTimeKnown': false,
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      final result = (await extract(client, text: entry.key)).single;
      expect(result.due, DateTime.parse(entry.value));
      expect(result.dueTimeKnown, isFalse);
    });
  }

  for (final entry in <String, String>{
    'Questions 11/16 and 12/16.': '2026-11-16',
    'Due tomorrow at 17:00 or 18:00.': '2026-11-16T17:00:00',
  }.entries) {
    test('ambiguous or invalid date evidence rejected: ${entry.key}', () async {
      final value = generatedTask()..addAll({
        'sourceQuote': entry.key, 'dueAt': entry.value,
        'dueTimeKnown': entry.value.contains('T'),
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      await expectLater(extract(client, text: entry.key), responseError);
    });
  }

  test('grounds the deadline clause without conflating its assignment day', () async {
    const text = 'Assigned today, worksheet due tomorrow at 17:00.';
    final value = generatedTask()..['sourceQuote'] = text;
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    expect((await extract(client, text: text)).single.due, DateTime(2026, 11, 16, 17));
  });

  for (final fixture in [
    ('30天后数学考试', '数学', '2027-01-05'),
    ('三十天后数学考试', '数学', '2027-01-05'),
    ('Math exam in thirty days.', 'Math', '2027-01-05'),
    ('Math exam in three weeks.', 'Math', '2026-12-27'),
    ('三周后数学考试', '数学', '2026-12-27'),
  ]) {
    test('independent ideal model date guard ${fixture.$1}', () async {
      final value = generatedTask()..addAll({
        'title': '${fixture.$2} exam', 'subject': fixture.$2, 'kind': 'exam',
        'sourceQuote': fixture.$1, 'dueAt': fixture.$3, 'dueTimeKnown': false,
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      final result = await extract(client, text: fixture.$1, at: DateTime(2026, 12, 6, 16));
      expect(result.single.due, DateTime.parse(fixture.$3));
      expect(result.single.kind, TaskKind.exam);
    });
  }

  for (final text in ['复习', 'Review before the next test.']) {
    test('vague review preflight clarifies without provider or session traffic: $text', () async {
      var calls = 0;
      final client = clientFor((_) => throw StateError('Provider access denied'),
        inspect: (_) => calls++);
      await expectLater(extract(client, text: text),
        throwsA(isA<ClarificationRequired>().having((error) => error.questions.single, 'question', isNotEmpty)));
      expect(calls, 0);
    });
  }

  test('vague review still validates input before clarification or traffic', () async {
    var calls = 0;
    final client = clientFor((_) => throw StateError('Provider access denied'),
      inspect: (_) => calls++);
    await expectLater(client.extractTasks(text: '复习', captureId: '', now: now,
      context: StudySnapshot(), consent: true),
      throwsA(isA<AiException>().having((error) => error.code, 'code', 'input')));
    expect(calls, 0);
  });

  test('an identified context exam keeps review extraction on the provider path', () async {
    var providerCalls = 0;
    const text = 'Review before the next test.';
    final value = generatedTask()..addAll({
      'title': 'Math review', 'kind': 'revision', 'origin': 'suggested',
      'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
    });
    final client = clientFor((_) {
      providerCalls++;
      return {'tasks': [value], 'questions': []};
    });
    final exam = StudyTask(id: 'known-exam', title: 'Math exam', subject: 'Math',
      due: DateTime(2026, 11, 20), kind: TaskKind.exam, minutes: 0);
    final tasks = await extract(client, text: text, context: StudySnapshot(tasks: [exam]));
    expect(providerCalls, 1);
    expect(tasks.single.kind, TaskKind.review);
  });

  test('provider questions reach the UI without committing partial drafts', () async {
    final client = clientFor((_) => {'tasks': [generatedTask()], 'questions': ['Which worksheet?']});
    await expectLater(extract(client), throwsA(isA<ClarificationRequired>()
      .having((error) => error.questions, 'questions', ['Which worksheet?'])));
  });

  for (final text in ["I don't need to review math. The exam was yesterday.", '不用复习数学，昨天已经考完了。']) {
    test('negative and past statements cannot assign work or generate questions: $text', () async {
      final client = clientFor((_) => {'tasks': [], 'questions': ['Which subject?']});
      expect(await extract(client, text: text), isEmpty);
    });
  }

  for (final text in ['明天晚上复习数学半小时，不是明天考试。',
    'Review math for half an hour tomorrow evening. This is not an exam.']) {
    test('work day and evening window do not become a deadline: $text', () async {
      final value = generatedTask()..addAll({
        'kind': 'revision', 'sourceQuote': text, 'dueAt': '2026-11-16',
        'dueTimeKnown': false, 'minutes': 45,
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      final task = (await extract(client, text: text)).single;
      expect(task.due, isNull);
      expect(task.minutes, 30);
      expect(task.scheduledFor, DateTime(2026, 11, 16));
      expect(task.windowStartMinute, 1080);
      expect(task.windowEndMinute, 1320);
    });
  }

  for (final day in ['2026-11-15', '2026-11-17']) {
    test('grounded homework deadline bounds a proposed work day: $day', () async {
      const text = 'English homework due in three days.';
      final value = generatedTask()..addAll({
        'subject': 'English', 'sourceQuote': text, 'dueAt': '2026-11-18', 'dueTimeKnown': false,
        'scheduledFor': day,
      });
      final task = (await extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text)).single;
      expect(task.due, DateTime(2026, 11, 18));
      expect(task.scheduledFor, DateTime.parse(day));
      expect(task.suggested, isFalse);
    });
  }

  test('homework proposed work day cannot cross its grounded deadline or today', () async {
    const text = 'English homework due in three days.';
    for (final day in ['2026-11-14', '2026-11-19']) {
      final value = generatedTask()..addAll({
        'subject': 'English', 'sourceQuote': text, 'dueAt': '2026-11-18', 'dueTimeKnown': false,
        'scheduledFor': day,
      });
      await expectLater(extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text), responseError);
    }
  });

  test('explicit homework study day wins over a feasible default day and a later deadline', () async {
    const text = 'Do English homework tomorrow, due Friday.';
    final value = generatedTask()..addAll({
      'subject': 'English', 'sourceQuote': 'due Friday.', 'dueAt': '2026-11-20',
      'dueTimeKnown': false, 'scheduledFor': null,
    });
    final task = (await extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text)).single;
    expect(task.due, DateTime(2026, 11, 20));
    expect(task.scheduledFor, DateTime(2026, 11, 16));
    expect(task.sourceQuote, text);
    final wrong = {...value, 'scheduledFor': '2026-11-15'};
    await expectLater(extract(clientFor((_) => {'tasks': [wrong], 'questions': []}), text: text), responseError);
  });

  test('a grounded review may have an optional proposed clock window today', () async {
    const text = 'Review math.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-15', 'windowStartMinute': 1080, 'windowEndMinute': 1320,
    });
    final task = (await extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text)).single;
    expect(task.scheduledFor, DateTime(2026, 11, 15));
    expect(task.windowStartMinute, 1080);
    expect(task.windowEndMinute, 1320);
    expect(task.suggested, isTrue);
    expect(task.due, isNull);
  });

  test('a deadline clock does not become a study clock or make homework optional', () async {
    const text = 'English homework due tomorrow at 5 pm.';
    final value = generatedTask()..addAll({
      'subject': 'English', 'sourceQuote': text, 'dueAt': '2026-11-16T17:00:00', 'dueTimeKnown': true,
      'scheduledFor': '2026-11-15', 'windowStartMinute': 1080, 'windowEndMinute': 1320,
    });
    final task = (await extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text)).single;
    expect(task.due, DateTime(2026, 11, 16, 17));
    expect(task.dueTimeKnown, isTrue);
    expect(task.windowStartMinute, 1080);
    expect(task.suggested, isFalse);
  });

  for (final fixture in [
    ('Review math tomorrow evening.', 960, 1080),
    ('Review math tomorrow at 5 pm.', 1080, 1320),
  ]) {
    test('an explicit study window or clock cannot be contradicted: ${fixture.$1}', () async {
      final value = generatedTask()..addAll({
        'kind': 'revision', 'sourceQuote': fixture.$1, 'dueAt': null, 'dueTimeKnown': false,
        'scheduledFor': '2026-11-16', 'windowStartMinute': fixture.$2, 'windowEndMinute': fixture.$3,
      });
      await expectLater(extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: fixture.$1), responseError);
    });
  }

  test('an explicit study start permits a proposed closing bound without inventing a deadline', () async {
    const text = 'Review math tomorrow at 5 pm.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-16', 'windowStartMinute': 1020, 'windowEndMinute': 1200,
    });
    final task = (await extract(clientFor((_) => {'tasks': [value], 'questions': []}), text: text)).single;
    expect(task.windowStartMinute, 1020);
    expect(task.windowEndMinute, 1200);
    expect(task.due, isNull);
  });

  test('move resolves the actual source identity and signature without changing duration', () async {
    const text = "Move tomorrow's math review to Friday. Keep the same duration.";
    final original = StudyTask(id: 'existing-review', title: 'Math review', subject: 'Math',
      due: null, scheduledFor: DateTime(2026, 11, 16), kind: TaskKind.review,
      minutes: 60, spentSeconds: 2700, remainingSeconds: 900);
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-20', 'editTargetId': original.id,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final task = (await extract(client, text: text, context: StudySnapshot(tasks: [original]))).single;
    expect(task.editTargetId, original.id);
    expect(task.editBaseHash, await taskEditHash(original));
    expect(task.scheduledFor, DateTime(2026, 11, 20));
    expect(task.minutes, 60);
    expect(task.remainingSeconds, 900);
    expect(task.spentSeconds, 2700);
  });

  test('multiple matching move targets require clarification rather than choosing one', () async {
    const text = "Move tomorrow's math review to Friday.";
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-20',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = ['one', 'two'].map((id) => StudyTask(id: id, title: 'Math review',
      subject: 'Math', due: null, scheduledFor: DateTime(2026, 11, 16),
      kind: TaskKind.review, minutes: 30)).toList();
    await expectLater(extract(client, text: text, context: StudySnapshot(tasks: tasks)),
      throwsA(isA<ClarificationRequired>()));
  });

  test('weekly review expands real unique dated drafts and retains the omitted exam', () async {
    const text = 'History exam in 30 days; review history a little each week.';
    final value = generatedTask()..addAll({
      'title': 'Weekly history review', 'subject': 'History', 'kind': 'revision',
      'origin': 'suggested', 'sourceQuote': 'review history a little each week',
      'dueAt': null, 'dueTimeKnown': false,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = await extract(client, text: text);
    final reviews = tasks.where((task) => task.kind == TaskKind.review).toList();
    expect(reviews.map((task) => task.scheduledFor), [
      DateTime(2026, 11, 15), DateTime(2026, 11, 22), DateTime(2026, 11, 29),
      DateTime(2026, 12, 6), DateTime(2026, 12, 13),
    ]);
    expect(reviews.map((task) => task.id).toSet().length, 5);
    expect(tasks.singleWhere((task) => task.kind == TaskKind.exam).due, DateTime(2026, 12, 15));
  });

  test('spaced review is persisted as dated occurrences, not a title-only promise', () async {
    const text = 'Math exam in 30 days. Help me review before it, not just the night before.';
    final value = generatedTask()..addAll({
      'title': 'Math review', 'kind': 'revision', 'origin': 'suggested',
      'sourceQuote': 'Help me review before it', 'dueAt': null, 'dueTimeKnown': false,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final reviews = (await extract(client, text: text)).where((task) => task.kind == TaskKind.review).toList();
    expect(reviews.map((task) => task.scheduledFor).toSet(), {
      DateTime(2026, 11, 15), DateTime(2026, 11, 22), DateTime(2026, 11, 29),
      DateTime(2026, 12, 6), DateTime(2026, 12, 13),
    });
  });

  test('repeated mistakes infer optional focused review while preserving the exam fact', () async {
    const text = "I got the force and acceleration questions wrong again. There's a physics test in 30 days.";
    final client = clientFor((_) => {'tasks': [], 'questions': []});
    final tasks = await extract(client, text: text);
    final exam = tasks.singleWhere((task) => task.kind == TaskKind.exam);
    final review = tasks.singleWhere((task) => task.kind == TaskKind.review);
    expect(exam.due, DateTime(2026, 12, 15));
    expect(review.suggested, isTrue);
    expect(review.sourceQuote, contains('force and acceleration'));
    expect(review.due, isNull);
  });

  test('recurrence beyond 365 days is rejected without partial expansion', () async {
    const text = 'Math exam in 400 days; review math weekly.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'origin': 'suggested', 'sourceQuote': 'review math weekly',
      'dueAt': null, 'dueTimeKnown': false,
      'repeatEveryDays': 7, 'repeatUntil': '2026-12-20',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    await expectLater(extract(client, text: text, at: DateTime(2025, 11, 15)), responseError);
  });

  test('weekly start and end dates are grounded independently', () async {
    const text = 'Review math weekly from tomorrow until 2026-12-07.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-16', 'repeatEveryDays': 7, 'repeatUntil': '2026-12-07',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = await extract(client, text: text);
    expect(tasks.map((task) => task.scheduledFor), [
      DateTime(2026, 11, 16), DateTime(2026, 11, 23), DateTime(2026, 11, 30), DateTime(2026, 12, 7),
    ]);
  });

  test('a recurrence start is not silently treated as its missing end', () async {
    const text = 'Review math weekly from tomorrow.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-16',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    await expectLater(extract(client, text: text), throwsA(isA<ClarificationRequired>()));
  });

  test('weekly recurrence cannot silently become daily', () async {
    const text = 'Math exam in 30 days; review math weekly.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': 'review math weekly', 'dueAt': null, 'dueTimeKnown': false,
      'repeatEveryDays': 1, 'repeatUntil': '2026-12-15',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    await expectLater(extract(client, text: text), responseError);
  });

  test('aggregate occurrence limit rejects excess rather than truncating', () async {
    const text = 'Review math every one day until 2027-11-15.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-15', 'repeatEveryDays': 1, 'repeatUntil': '2027-11-15',
    });
    final client = clientFor((_) => {'tasks': List.generate(6, (_) => {...value}), 'questions': []});
    await expectLater(extract(client, text: text), responseError);
  });

  test('a negated exam in the same clause cannot create a calendar event', () async {
    const text = 'Review math tomorrow evening not an exam.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final task = (await extract(client, text: text)).single;
    expect(task.kind, TaskKind.review);
    expect(task.scheduledFor, DateTime(2026, 11, 16));
  });

  test('exam evidence does not silently schedule optional review on exam day', () async {
    const text = 'Math exam in 30 days.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'origin': 'suggested', 'sourceQuote': text,
      'dueAt': null, 'dueTimeKnown': false,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = await extract(client, text: text);
    expect(tasks.singleWhere((task) => task.kind == TaskKind.review).scheduledFor, isNull);
    expect(tasks.singleWhere((task) => task.kind == TaskKind.exam).due, DateTime(2026, 12, 15));
  });

  test('fully named edit resolves among reviews in the same subject', () async {
    const text = 'Move Algebra practice review to Friday.';
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-20',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = ['Algebra practice review', 'Geometry practice review'].map((title) =>
      StudyTask(id: title, title: title, subject: 'Math', due: null, kind: TaskKind.review, minutes: 30)).toList();
    final result = (await extract(client, text: text, context: StudySnapshot(tasks: tasks))).single;
    expect(result.editTargetId, 'Algebra practice review');
  });

  test('review now is a grounded study day rather than an unsupported invented date', () async {
    const text = 'Biology exam in three weeks. Start reviewing now.';
    final value = generatedTask()..addAll({
      'title': 'Biology review', 'subject': 'Biology', 'kind': 'revision',
      'sourceQuote': 'Start reviewing now.', 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-15',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final tasks = await extract(client, text: text);
    expect(tasks.singleWhere((task) => task.kind == TaskKind.review).scheduledFor, DateTime(2026, 11, 15));
    expect(tasks.singleWhere((task) => task.kind == TaskKind.exam).due, DateTime(2026, 12, 6));
  });

  for (final fixture in [
    ('Biology exam in three weeks. Start reviewing now.', 'Biology', '2026-12-27'),
    ("I got the force and acceleration questions wrong again. There's a physics test in 30 days.", 'Physics', '2027-01-05'),
  ]) {
    test('grounded exam supports optional inferred review occurrences: ${fixture.$1}', () async {
      final value = generatedTask()..addAll({
        'title': '${fixture.$2} review', 'subject': fixture.$2, 'kind': 'revision',
        'origin': 'assigned', 'sourceQuote': fixture.$1, 'dueAt': null, 'dueTimeKnown': false,
        'scheduledFor': '2026-12-06', 'repeatEveryDays': 7, 'repeatUntil': fixture.$3,
        'reason': 'A proposed weekly spaced review plan ahead of the stated exam.',
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      final tasks = await extract(client, text: fixture.$1, at: DateTime(2026, 12, 6, 16));
      final exam = tasks.singleWhere((task) => task.kind == TaskKind.exam);
      final reviews = tasks.where((task) => task.kind == TaskKind.review).toList();
      expect(exam.due, DateTime.parse(fixture.$3));
      expect(reviews.first.scheduledFor, DateTime(2026, 12, 6));
      expect(reviews.map((task) => task.scheduledFor).toSet().length, fixture.$2 == 'Biology' ? 3 : 5);
      expect(reviews.every((task) => task.suggested && task.due == null &&
        task.scheduledFor!.isBefore(exam.due!)), isTrue);
    });
  }

  for (final text in [
    'Start reviewing biology now.',
    "Biology exam in three weeks. I don't need to review biology.",
    'Biology exam in three weeks. Start reviewing math now.',
    'Biology exam in three weeks. I got math questions wrong again.',
    'Physics exam in three weeks and review Biology now.',
  ]) {
    test('inferred review cannot invent its goal or borrow a foreign/negative need: $text', () async {
      final value = generatedTask()..addAll({
        'subject': 'Biology', 'kind': 'revision', 'sourceQuote': text,
        'dueAt': null, 'dueTimeKnown': false, 'scheduledFor': '2026-12-06',
        'repeatEveryDays': 7, 'repeatUntil': '2026-12-27',
      });
      final client = clientFor((_) => {'tasks': [value], 'questions': []});
      await expectLater(extract(client, text: text, at: DateTime(2026, 12, 6, 16)), responseError);
    });
  }

  test('one scheduled spaced review still expands the requested distributed plan', () async {
    const text = 'Math exam in 30 days. Help me review before it, not just the night before.';
    final value = generatedTask()..addAll({
      'title': 'Math review', 'kind': 'revision', 'origin': 'assigned',
      'sourceQuote': 'Help me review before it', 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-17',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final reviews = (await extract(client, text: text)).where((task) => task.kind == TaskKind.review).toList();
    expect(reviews.map((task) => task.scheduledFor), [
      DateTime(2026, 11, 17), DateTime(2026, 11, 24), DateTime(2026, 12, 1), DateTime(2026, 12, 8),
    ]);
    expect(reviews.every((task) => task.suggested), isTrue);
  });

  test('moving an exam day preserves its stated clock instead of midnight', () async {
    const text = 'Move Math exam to Friday.';
    final original = StudyTask(id: 'exam-event', title: 'Math exam', subject: 'Math',
      due: DateTime(2026, 11, 16, 17), dueTimeKnown: true, kind: TaskKind.exam, minutes: 60);
    final value = generatedTask()..addAll({
      'kind': 'exam', 'sourceQuote': text, 'dueAt': '2026-11-20', 'dueTimeKnown': false,
      'editTargetId': original.id,
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final task = (await extract(client, text: text, context: StudySnapshot(tasks: [original]))).single;
    expect(task.due, DateTime(2026, 11, 20, 17));
    expect(task.dueTimeKnown, isTrue);
    expect(task.scheduledFor, isNull);
  });

  test('Chinese move can reference a normalized English subject without a duplicate', () async {
    const text = '把明天的数学复习移到周五，时长不变。';
    final original = StudyTask(id: 'math-review', title: 'Math review', subject: 'Math',
      due: null, scheduledFor: DateTime(2026, 11, 16), kind: TaskKind.review, minutes: 30);
    final value = generatedTask()..addAll({
      'kind': 'revision', 'sourceQuote': text, 'dueAt': null, 'dueTimeKnown': false,
      'scheduledFor': '2026-11-20',
    });
    final client = clientFor((_) => {'tasks': [value], 'questions': []});
    final task = (await extract(client, text: text, context: StudySnapshot(tasks: [original]))).single;
    expect(task.editTargetId, original.id);
    expect(task.scheduledFor, DateTime(2026, 11, 20));
  });

  group('spoken calendar requests', () {
    final monday = DateTime(2026, 12, 21, 15);
    Map<String, dynamic> review(String subject, String quote,
        {String day = '2026-12-22', int start = 1080, int end = 1320}) =>
      generatedTask()..addAll({
        'title': '$subject review', 'subject': subject, 'kind': 'revision',
        'dueAt': null, 'dueTimeKnown': false, 'scheduledFor': day,
        'windowStartMinute': start, 'windowEndMinute': end, 'sourceQuote': quote,
      });
    Future<List<StudyTask>> fromVoice(String text, List<Map<String, dynamic>> tasks) =>
      extract(clientFor((_) => {'tasks': tasks, 'questions': []}), text: text, at: monday);

    test('colloquial exam and tomorrow evening review survive year rollover', () async {
      const text = '30天后考生物，明晚复习生物半小时。';
      final tasks = await fromVoice(text, [
        generatedTask()..addAll({
          'title': '生物考试', 'subject': '生物', 'kind': 'exam', 'minutes': 0,
          'dueAt': '2027-01-20', 'dueTimeKnown': false, 'sourceQuote': '30天后考生物',
        }),
        review('生物', '明晚复习生物半小时'),
      ]);
      expect(tasks, hasLength(2));
      expect(tasks.first.due, DateTime(2027, 1, 20));
      expect(tasks.last.scheduledFor, DateTime(2026, 12, 22));
      expect(tasks.last.minutes, 30);
      expect(tasks.last.due, isNull);
    });

    test('last timing correction replaces both day and duration, never another subject', () async {
      const text = '明晚复习数学40分钟，啊不对，改成后天晚上20分钟。';
      final moved = review('Math', '明晚复习数学40分钟', day: '2026-12-23');
      final task = (await fromVoice(text, [moved])).single;
      expect(task.sourceQuote, text);
      expect(task.minutes, 20);
      expect(task.scheduledFor, DateTime(2026, 12, 23));
      expect(task.editTargetId, isEmpty);
      await expectLater(fromVoice(text, [review('Math', text)]), responseError);
      await expectLater(fromVoice('明晚复习数学40分钟，改成后天看物理20分钟。', [moved]), responseError);
    });

    test('past and negated history do not erase a positive physics request', () async {
      const text = '昨天历史已经考完了，不用再复习历史了，明晚花半小时看物理。';
      final task = (await fromVoice(text, [review('物理', '明晚花半小时看物理')])).single;
      expect(task.subject, '物理');
      expect(task.scheduledFor, DateTime(2026, 12, 22));
      expect(task.minutes, 30);
    });

    test('once a week ties repeated mistakes to one future exam but never overrides cadence', () async {
      const quote = 'I keep missing stoichiometry problems. Can we work on that once a week until the exam?';
      const text = 'My chemistry exam is in three weeks. $quote';
      final item = review('Chemistry', quote, day: '2026-12-21')..addAll({
        'origin': 'suggested', 'repeatEveryDays': 7, 'repeatUntil': '2027-01-11',
        'windowStartMinute': null, 'windowEndMinute': null,
      });
      final tasks = await fromVoice(text, [item]);
      final sessions = tasks.where((t) => t.kind == TaskKind.review);
      expect(sessions.map((t) => t.scheduledFor), [
        DateTime(2026, 12, 21), DateTime(2026, 12, 28), DateTime(2027, 1, 4),
      ]);
      expect(sessions.every((t) => t.suggested && t.due == null), isTrue);
      expect(tasks.singleWhere((t) => t.kind == TaskKind.exam).due, DateTime(2027, 1, 11));
      await expectLater(fromVoice(text, [{...item, 'repeatEveryDays': 1}]), responseError);
      final foreign = await fromVoice('My chemistry exam is in three weeks. I keep missing math problems.', []);
      expect(foreign.single.kind, TaskKind.exam);
    });

    test('an overfilled explicit window asks first and honors only the named correction', () async {
      const math = '明天晚上7点到7点半复习数学';
      const english = '同一时间还想背半小时英语单词';
      const text = '$math，$english。';
      final a = review('数学', math, start: 1140, end: 1170);
      final b = review('英语', english, start: 1140, end: 1170);
      await expectLater(fromVoice(text, [a, b]), throwsA(isA<ClarificationRequired>()
        .having((e) => e.questions.single, 'conflict', contains('60'))));
      final later = review('英语', english, start: 1200, end: 1230);
      final tasks = await fromVoice('$text\nClarification: 英语，明晚八点到八点半', [a, later]);
      expect(tasks.map((t) => t.windowStartMinute), [1140, 1200]);
      expect(tasks.map((t) => t.windowEndMinute), [1170, 1230]);
      await expectLater(fromVoice('$text\nClarification: 物理，明晚八点到八点半', [a, later]), responseError);
    });
  });

  test('AI order excludes exam events, other study days and expired windows', () async {
    final tasks = [
      localTask('ready'),
      localTask('event').copyWith(kind: TaskKind.exam),
      localTask('later').copyWith(scheduledFor: DateTime(2026, 11, 16)),
      localTask('yesterday').copyWith(scheduledFor: DateTime(2026, 11, 14)),
      localTask('expired').copyWith(windowStartMinute: 960, windowEndMinute: 1000),
    ];
    final client = clientFor((body) {
      expect(body['input']['eligibleTaskIds'], ['ready']);
      expect(body['input']['context']['confirmedTasks'][2]['scheduledFor'], '2026-11-16');
      expect(body['input']['context']['confirmedTasks'][0].containsKey('editBaseHash'), isFalse);
      return emptyAdvice();
    });
    await plan(client, StudySnapshot(tasks: tasks));
  });

  for (final basis in ['weakSubject', 'tomorrowCourse']) {
    test('exact $basis supports optional preparation but never a deadline', () async {
      final suggestion = generatedTask()..addAll({
        'kind': 'preparation', 'origin': 'suggested', 'dueAt': null,
        'dueTimeKnown': false, 'sourceQuote': '', 'basis': basis, 'basisValue': 'Math',
      });
      final client = clientFor((_) => emptyAdvice()..['suggestions'] = [suggestion]);
      final advice = await plan(client, StudySnapshot(
        tasks: [localTask('weak').copyWith(weak: true)],
        tomorrowSubjects: {'Math'}, coursesDate: DateTime(2026, 11, 16),
      ));
      expect(advice.suggestions.single.kind, TaskKind.preview);
      expect(advice.suggestions.single.suggested, isTrue);
      expect(advice.suggestions.single.due, isNull);
    });
  }

  test('injected gateway remains usable after client closes', () async {
    final client = clientFor((_) => {'tasks': [], 'questions': []});
    client.close();
    expect((await client.gateway.status()).authenticated, isTrue);
  });
}
