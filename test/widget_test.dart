import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/app.dart';
import 'package:studyorbit/domain/task.dart';
import 'package:studyorbit/domain/study_state.dart';
import 'package:studyorbit/services/study_controller.dart';

import 'ui_test_support.dart';

void main() {
  void size(WidgetTester tester, [double width = 390]) {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).first);
    await tester.pump();
    await tester.tap(find.text(text).first);
    // Consent/password dialogs intentionally keep an indeterminate progress
    // indicator active. Advance the route transition, not all app animations.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<StudyController> controller({MemoryStudyRepository? repository,
      FakeHostedGateway? gateway}) async {
    final value = StudyController(repository: repository ?? MemoryStudyRepository(),
        gateway: gateway ?? FakeHostedGateway());
    await value.load();
    return value;
  }

  Future<void> openCapture(WidgetTester tester, StudyController store) async {
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Add study tasks');
    await tapText(tester, 'Text');
  }

  testWidgets('Desktop keeps sidebar navigation and the local empty timeline', (tester) async {
    size(tester, 1440);
    final store = await controller();
    await tester.pumpWidget(StudyOrbitApp(store: store));
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Load sample tasks'), findsOneWidget);
    await tapText(tester, 'Tasks');
    expect(find.text('Search tasks or subjects'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Local drafts persist without becoming assignments until reviewed', (tester) async {
    size(tester);
    final repository = MemoryStudyRepository();
    final gateway = FakeHostedGateway();
    final store = await controller(repository: repository, gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'Math exercises, 30 minutes');
    await tapText(tester, 'Create basic drafts locally');
    expect(find.text('Review your task drafts'), findsOneWidget);
    expect(store.tasks, isEmpty);
    expect(store.drafts.single.due, isNull);
    expect(store.drafts.single.sourceQuote, 'Math exercises, 30 minutes');
    expect(gateway.requests, isEmpty);
    final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Confirm and add 1 task'));
    expect(button.onPressed, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final restored = await controller(repository: repository, gateway: gateway);
    await tester.pumpWidget(StudyOrbitApp(key: UniqueKey(), store: restored));
    await tapText(tester, '1 saved draft to review');
    await tapText(tester, 'I checked the source, deadlines and time estimates');
    await tapText(tester, 'Confirm and add 1 task');
    expect(restored.tasks.single.title, 'Math exercises, 30 minutes');
    expect(restored.drafts, isEmpty);
    await tapText(tester, 'Calendar');
    expect(find.byTooltip('Next month'), findsOneWidget);
    await tester.ensureVisible(find.text('No deadline').last);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bare review asks clarification and retries with the original text', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway();
    gateway.respond = (operation, input) => {
      'tasks': [wireTask(title: 'Math review', kind: 'revision',
          sourceQuote: 'Math review for 30 minutes')], 'questions': <String>[],
    };
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    final input = find.widgetWithText(TextField, 'Study tasks / Recognized text');
    await tester.enterText(input, 'review');
    await tapText(tester, 'Extract tasks with AI');
    await tapText(tester, 'Share text once');
    expect(find.text('A little more detail is needed'), findsOneWidget);
    expect(gateway.requests, isEmpty);
    expect(tester.widget<TextField>(input).controller!.text, 'review');
    expect(store.drafts, isEmpty);
    expect(store.tasks, isEmpty);
    await tester.enterText(find.widgetWithText(TextField, 'Your clarification'),
        'Math review for 30 minutes');
    await tapText(tester, 'Extract tasks with AI');
    await tapText(tester, 'Share text once');
    expect(find.text('Review your task drafts'), findsOneWidget);
    expect(gateway.requests.single['input']['sourceText'],
        'review\nClarification: Math review for 30 minutes');
    expect(store.evidence.last.text, 'review\nClarification: Math review for 30 minutes');
    expect(store.drafts.single.kind, TaskKind.review);
    expect(store.tasks, isEmpty);
  });

  testWidgets('A phone can resolve a shared time, review both drafts and see them on the right day', (tester) async {
    size(tester);
    final tomorrow = calendarDayAfter(DateTime.now());
    final date = calendarDateKey(tomorrow);
    const math = '明天晚上7点到7点半复习数学';
    const english = '同一时间还想背半小时英语单词';
    const text = '$math，$english。';
    const answer = '英语，明晚八点到八点半';
    final gateway = FakeHostedGateway();
    gateway.respond = (operation, input) {
      final clarified = input['sourceText'] == '$text\nClarification: $answer';
      return {
        'questions': <String>[],
        'tasks': [
          wireTask(title: 'Math review', kind: 'revision', sourceQuote: math,
            scheduledFor: date, windowStartMinute: 1140, windowEndMinute: 1170),
          wireTask(title: 'Vocabulary', subject: 'English', kind: 'revision', sourceQuote: english,
            scheduledFor: date, windowStartMinute: clarified ? 1200 : 1140,
            windowEndMinute: clarified ? 1230 : 1170),
        ],
      };
    };
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), text);
    await tapText(tester, 'Extract tasks with AI');
    await tapText(tester, 'Share text once');
    expect(find.textContaining('共需 60 分钟'), findsOneWidget);
    expect(store.drafts, isEmpty);
    await tester.enterText(find.widgetWithText(TextField, 'Your clarification'), answer);
    await tapText(tester, 'Extract tasks with AI');
    await tapText(tester, 'Share text once');
    expect(store.drafts.map((t) => t.windowStartMinute), [1140, 1200]);
    expect(store.tasks, isEmpty);
    await tapText(tester, 'I checked the source, deadlines and time estimates');
    await tapText(tester, 'Confirm and add 2 tasks');
    await tester.pumpAndSettle();
    await tapText(tester, 'Calendar');
    expect(find.text('Vocabulary'), findsNothing);
    if (tomorrow.month != DateTime.now().month) {
      await tester.tap(find.byTooltip('Next month'));
      await tester.pump();
    }
    final day = find.byKey(ValueKey('calendar-$date'));
    await tester.ensureVisible(day);
    await tester.tap(day);
    await tester.pump();
    expect(find.text('Math review'), findsOneWidget);
    expect(find.textContaining('19:00–19:30'), findsOneWidget);
    expect(find.text('Vocabulary'), findsOneWidget);
    expect(find.textContaining('20:00–20:30'), findsOneWidget);
  });

  testWidgets('Local bare review keeps input and asks for details without upload', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway();
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'review');
    await tapText(tester, 'Create basic drafts locally');
    expect(find.text('A little more detail is needed'), findsOneWidget);
    expect(tester.widget<TextField>(find.widgetWithText(TextField,
        'Study tasks / Recognized text')).controller!.text, 'review');
    expect(store.drafts, isEmpty);
    expect(gateway.requests, isEmpty);
  });

  testWidgets('Tomorrow evening and future exam appear only on their calendar days', (tester) async {
    size(tester);
    final store = await controller();
    final tomorrow = calendarDayAfter(DateTime.now());
    final examDay = calendarDayAfter(tomorrow);
    await store.add([
      StudyTask(id: 'evening', title: 'Evening math review', subject: 'Math',
        kind: TaskKind.review, due: null, minutes: 30, scheduledFor: tomorrow,
        windowStartMinute: 1080, windowEndMinute: 1260),
      StudyTask(id: 'exam', title: 'Future physics exam', subject: 'Physics',
        kind: TaskKind.exam, due: examDay, minutes: 30),
    ]);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Calendar');
    expect(find.text('Evening math review'), findsNothing);
    expect(find.text('Future physics exam'), findsNothing);
    Future<void> select(DateTime date) async {
      // Cross month boundaries through the same controls a student uses.
      if (date.month != DateTime.now().month || date.year != DateTime.now().year) {
        await tester.tap(find.byTooltip('Next month'));
        await tester.pump();
      }
      final day = find.byKey(ValueKey('calendar-${calendarDateKey(date)}'));
      await tester.ensureVisible(day);
      await tester.tap(day);
      await tester.pump();
    }
    await select(tomorrow);
    expect(find.text('Evening math review'), findsOneWidget);
    expect(find.textContaining('18:00–21:00'), findsOneWidget);
    expect(find.text('Future physics exam'), findsNothing);
    if (examDay.month == tomorrow.month) {
      final day = find.byKey(ValueKey('calendar-${calendarDateKey(examDay)}'));
      await tester.ensureVisible(day); await tester.tap(day); await tester.pump();
    } else {
      await select(examDay);
    }
    expect(find.text('Future physics exam'), findsOneWidget);
    expect(find.textContaining('Exam event · ${calendarDateKey(examDay)}'), findsOneWidget);
    expect(find.text('Focus'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(store.tasks.last.done, isFalse);
    expect(store.tasks.last.spentSeconds, 0);
  });

  testWidgets('Saved move is reviewed then replaces the same task without duplicating it', (tester) async {
    size(tester);
    final now = dayOnly(DateTime.now());
    final tomorrow = calendarDayAfter(now);
    final original = StudyTask(id: 'existing-review', title: 'Math review',
      subject: 'Math', kind: TaskKind.review, due: null, scheduledFor: now,
      minutes: 45, remainingSeconds: 1800, spentSeconds: 900);
    final draft = original.copyWith(id: 'move-draft', scheduledFor: tomorrow,
      windowStartMinute: 1080, windowEndMinute: 1260,
      editTargetId: original.id, editBaseHash: await taskEditHash(original));
    final repository = MemoryStudyRepository(initial: StudySnapshot(
      tasks: [original], drafts: [draft]));
    final store = await controller(repository: repository);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, '1 saved draft to review');
    expect(find.textContaining('Update existing: Math review'), findsOneWidget);
    expect(find.textContaining('Study on ${calendarDateKey(tomorrow)} · 18:00–21:00'), findsOneWidget);
    expect(store.tasks.single.scheduledFor, now);
    final draftTitle = find.descendant(of: find.byType(CapturePage), matching: find.text('Math review'));
    await tester.ensureVisible(draftTitle);
    await tester.pump();
    await tester.tap(draftTitle);
    await tester.pumpAndSettle();
    expect(find.byType(TaskEditor), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Study window end'), '20:00');
    await tester.enterText(find.widgetWithText(TextFormField, 'Source requirement'),
        'Move Math review to tomorrow evening');
    await tapText(tester, 'Save changes');
    expect(store.drafts.single.editTargetId, original.id);
    expect(store.drafts.single.editBaseHash, draft.editBaseHash);
    expect(store.drafts.single.scheduledFor, tomorrow);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final restored = await controller(repository: repository);
    expect(restored.drafts.single.sourceQuote, 'Move Math review to tomorrow evening');
    expect(restored.drafts.single.windowEndMinute, 1200);
    await tester.pumpWidget(StudyOrbitApp(key: UniqueKey(), store: restored));
    await tapText(tester, '1 saved draft to review');
    expect(find.textContaining('18:00–20:00'), findsOneWidget);
    await tapText(tester, 'I checked the source, deadlines and time estimates');
    await tapText(tester, 'Confirm and add 1 task');
    expect(restored.tasks, hasLength(1));
    expect(restored.tasks.single.id, original.id);
    expect(restored.tasks.single.scheduledFor, tomorrow);
    expect(restored.tasks.single.spentSeconds, 900);
    expect(restored.tasks.single.remainingSeconds, 1800);
    expect(restored.tasks.single.minutes, 45);
    expect(restored.tasks.single.editTargetId, isEmpty);
    expect(restored.drafts, isEmpty);
    final reopened = await controller(repository: repository);
    expect(reopened.tasks.single.windowStartMinute, 1080);
    expect(reopened.tasks.single.windowEndMinute, 1200);
  });

  testWidgets('Every expanded occurrence remains reviewable and confirms without truncation', (tester) async {
    size(tester);
    final start = calendarDayAfter(DateTime.now());
    final drafts = List.generate(35, (index) => StudyTask(id: 'weekly-$index',
      title: 'Weekly review ${index + 1}', subject: 'Math', kind: TaskKind.review,
      due: null, minutes: 20, scheduledFor: calendarDayAfter(start, index * 7)));
    final repository = MemoryStudyRepository(initial: StudySnapshot(drafts: drafts));
    final store = await controller(repository: repository);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, '35 saved drafts to review');
    await tapText(tester, 'Next drafts');
    expect(find.text('Weekly review 35'), findsOneWidget);
    await tapText(tester, 'I checked the source, deadlines and time estimates');
    await tapText(tester, 'Confirm and add 35 tasks');
    expect(store.tasks, hasLength(35));
    expect(store.tasks.last.scheduledFor, calendarDayAfter(start, 34 * 7));
    expect(store.drafts, isEmpty);
  });

  testWidgets('Every extraction asks named-provider consent and cancellation sends nothing', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway();
    gateway.respond = (operation, input) => {'tasks': [wireTask()], 'questions': <String>[]};
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'Math exercises');
    await tapText(tester, 'Extract tasks with AI');
    expect(find.textContaining('Provider: Test provider'), findsOneWidget);
    expect(find.textContaining('Model: Test model'), findsOneWidget);
    expect(gateway.requests, isEmpty);
    await tapText(tester, 'Not now');
    expect(store.tasks, isEmpty);
    expect(store.evidence.single.text, 'Math exercises');
    await tapText(tester, 'Extract tasks with AI');
    expect(find.text('Share text for AI task extraction?'), findsOneWidget);
    await tapText(tester, 'Share text once');
    expect(gateway.requests, hasLength(1));
    expect(store.drafts.single.title, 'Math exercises');
    expect(store.tasks, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('AI failure preserves input and local source without silently parsing', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway()..respond = (operation, input) => throw StateError('Provider unavailable');
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'Physics corrections');
    await tapText(tester, 'Extract tasks with AI');
    await tapText(tester, 'Share text once');
    expect(find.textContaining('Unable to create drafts.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Physics corrections');
    expect(store.evidence.single.text, 'Physics corrections');
    expect(store.tasks, isEmpty);
    expect(store.drafts, isEmpty);
    expect(gateway.requests, hasLength(1));
    await tapText(tester, 'Create basic drafts locally');
    expect(store.drafts, hasLength(1));
    expect(gateway.requests, hasLength(1));
  });

  testWidgets('Marked feedback saves evidence without fabricated assignments or upload', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway();
    final store = await controller(gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'Check signs when rearranging equations.');
    await tapText(tester, 'This is marked work / feedback, not new assignments');
    await tapText(tester, 'Save feedback locally');
    expect(store.evidence.single.feedback, isTrue);
    expect(store.tasks, isEmpty);
    expect(store.drafts, isEmpty);
    expect(gateway.requests, isEmpty);
    expect(gateway.statusCalls, 0);
  });

  testWidgets('Full source library can be freed without losing capture input or other records', (tester) async {
    size(tester, 375);
    final repository = MemoryStudyRepository(initial: StudySnapshot(evidence:
      List.generate(StudySnapshot.maxEvidenceRecords, (i) => TextEvidence(
        id: 'source-$i', text: 'Source $i', createdAt: DateTime(2026, 11, 2)))));
    final gateway = FakeHostedGateway();
    final store = await controller(repository: repository, gateway: gateway);
    await openCapture(tester, store);
    await tester.enterText(find.byType(TextField), 'Math review, 20 minutes');
    await tapText(tester, 'Create basic drafts locally');
    expect(find.textContaining('Saved sources are full.'), findsOneWidget);
    expect(store.evidence.length, StudySnapshot.maxEvidenceRecords);
    await tapText(tester, 'Manage saved sources');
    await tapText(tester, 'Source 499');
    await tapText(tester, 'Delete saved source');
    await tapText(tester, 'Cancel');
    expect(store.evidence.length, StudySnapshot.maxEvidenceRecords);
    repository.failWrites = true;
    await tapText(tester, 'Delete saved source');
    await tapText(tester, 'Delete source');
    expect(store.evidence.length, StudySnapshot.maxEvidenceRecords);
    expect(find.textContaining('Unable to delete source.'), findsOneWidget);
    repository.failWrites = false;
    await tapText(tester, 'Delete saved source');
    await tapText(tester, 'Delete source');
    expect(store.evidence.length, StudySnapshot.maxEvidenceRecords - 1);
    expect(store.evidence.any((source) => source.id == 'source-499'), isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Math review, 20 minutes');
    await tapText(tester, 'Create basic drafts locally');
    expect(store.drafts.single.title, 'Math review, 20 minutes');
    expect(store.evidence.length, StudySnapshot.maxEvidenceRecords);
    expect(store.evidence.last.text, 'Math review, 20 minutes');
    expect(gateway.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI planning rejects a real task edit while its response is pending', (tester) async {
    size(tester);
    final response = Completer<Map<String, dynamic>>();
    final gateway = FakeHostedGateway()..respond = (operation, input) => response.future;
    final store = await controller(gateway: gateway);
    await store.add([StudyTask(id: 'a', title: 'Practice equations', subject: 'Math',
      due: null, minutes: 30)]);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Tomorrow');
    await tapText(tester, 'AI plan');
    await tapText(tester, 'Share text once');
    expect(gateway.requests, hasLength(1));
    await store.saveTask(store.tasks.single.copyWith(remainingSeconds: 1200));
    response.complete({'order': ['a'], 'dependencies': <String, dynamic>{},
      'reasons': {'a': 'Outdated plan'}, 'suggestions': <dynamic>[]});
    await tester.pumpAndSettle();
    expect(find.textContaining('AI planning failed.'), findsOneWidget);
    expect(store.snapshot.adviceByDate, isEmpty);
    expect(store.tasks.single.remainingSeconds, 1200);
    expect(store.drafts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Task editor returns an immutable copy with independent remaining estimate', (tester) async {
    size(tester, 320);
    final original = StudyTask(id: 'edit', title: 'Read chapter', subject: 'English',
        due: DateTime(2026, 11, 20), minutes: 60, remainingSeconds: 1800, spentSeconds: 600);
    StudyTask? result;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) => Scaffold(
      body: TextButton(onPressed: () async {
        result = await showModalBottomSheet<StudyTask>(context: ctx, isScrollControlled: true,
            useSafeArea: true, builder: (_) => TaskEditor(task: original));
      }, child: const Text('Edit')),
    ))));
    await tapText(tester, 'Edit');
    await tapText(tester, 'Clear deadline');
    await tester.enterText(find.widgetWithText(TextFormField, 'Remaining-work minutes'), '20');
    await tapText(tester, 'Save changes');
    expect(original.due, DateTime(2026, 11, 20));
    expect(original.remainingSeconds, 1800);
    expect(result!.due, isNull);
    expect(result!.remainingSeconds, 1200);
    expect(result!.spentSeconds, 600);
    expect(result!.minutes, 60);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Narrow navigation exposes hosted status, encrypted backups and dated courses', (tester) async {
    size(tester, 320);
    final store = await controller();
    await store.add([StudyTask(id: 'unknown', title: 'Review notes', subject: 'Math', due: null, minutes: 20)]);
    await store.updateCourses({'Math'}, DateTime(2020));
    await tester.pumpWidget(StudyOrbitApp(store: store));
    expect(tester.takeException(), isNull);
    await tapText(tester, 'Tasks');
    expect(find.text('Review notes'), findsOneWidget);
    await tapText(tester, 'Calendar');
    expect(find.byTooltip('Next month'), findsOneWidget);
    await tapText(tester, 'My space');
    expect(find.text('Your study space'), findsOneWidget);
    expect(find.textContaining('Test provider'), findsOneWidget);
    await tester.ensureVisible(find.text('Export backup'));
    expect(find.text('Import backup'), findsOneWidget);
    await tester.ensureVisible(find.text('Set or reconfirm courses'));
    expect(find.textContaining('not for tomorrow'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Future planning day survives local and approved AI actions and schedules deferred work', (tester) async {
    size(tester);
    final gateway = FakeHostedGateway();
    final store = await controller(gateway: gateway);
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final key = '${tomorrow.year.toString().padLeft(4, '0')}-'
        '${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}';
    await store.add([StudyTask(id: 'plan', title: 'Future-only review', subject: 'English',
        due: null, deferredUntil: tomorrow, minutes: 20)]);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Tomorrow');
    await tapText(tester, 'Use local plan');
    expect(gateway.requests, isEmpty);
    expect(find.text('Using local plan'), findsOneWidget);
    expect(find.text('Future-only review'), findsNWidgets(2)); // Spotlight and schedule.
    expect(find.text('16:00'), findsOneWidget);
    expect(find.text(MaterialLocalizations.of(tester.element(find.byType(Home))).formatFullDate(tomorrow)), findsOneWidget);
    await tapText(tester, 'AI plan');
    expect(find.text('Share text for AI planning?'), findsOneWidget);
    expect(find.text('Planning date: ${tomorrow.year}/${tomorrow.month}/${tomorrow.day}'), findsOneWidget);
    await tapText(tester, 'Not now');
    expect(gateway.requests, isEmpty);
    await tapText(tester, 'AI plan');
    await tapText(tester, 'Share text once');
    expect(gateway.requests.single['operation'], 'plan');
    expect((gateway.requests.single['input'] as Map<String, dynamic>)['day'], key);
    expect(store.snapshot.adviceByDate.keys, contains(key));
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Tomorrow')).selected, isTrue);
    expect(find.text('Future-only review'), findsNWidgets(2)); // Spotlight and schedule.
    expect(find.text('16:00'), findsOneWidget);
    await tapText(tester, 'Use local plan');
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Tomorrow')).selected, isTrue);
    expect(find.text('Future-only review'), findsNWidgets(2)); // Spotlight and schedule.
    expect(tester.takeException(), isNull);
  });

  testWidgets('Task search combines with filters and can reset an empty result', (tester) async {
    size(tester, 375);
    final store = await controller();
    await store.add([
      StudyTask(id: 'reading', title: 'Read chapter', subject: 'English', due: null, minutes: 20),
      StudyTask(id: 'algebra', title: 'Polynomials', subject: 'Math', due: null, minutes: 25),
    ]);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Tasks');
    await tester.enterText(find.byType(TextField), 'MATH');
    await tester.pump();
    expect(find.text('Read chapter'), findsNothing);
    expect(find.text('Polynomials'), findsOneWidget);
    await tapText(tester, 'Completed');
    expect(find.text('No matching tasks'), findsOneWidget);
    await tapText(tester, 'Clear filters');
    expect(find.text('Read chapter'), findsOneWidget);
    expect(find.text('Polynomials'), findsOneWidget);
  });

  testWidgets('Calendar opens the chosen evening at large text sizes', (tester) async {
    size(tester, 375);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final store = await controller();
    final date = calendarDayAfter(DateTime.now(), 3);
    await store.add([StudyTask(id: 'one', title: 'Review fractions', subject: 'Math',
      scheduledFor: date, due: date, minutes: 20)]);
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tapText(tester, 'Calendar');
    if (date.month != DateTime.now().month) {
      await tester.tap(find.byTooltip('Next month'));
      await tester.pump();
    }
    final cell = find.byKey(ValueKey('calendar-${calendarDateKey(date)}'));
    await tester.ensureVisible(cell);
    await tester.tap(cell);
    await tester.pump();
    expect(find.text('Review fractions'), findsOneWidget);
    await tapText(tester, 'Plan this day');
    expect(find.text('Start focus'), findsOneWidget);
    tester.view.physicalSize = const Size(844, 375);
    await tester.pump();
    await tapText(tester, 'Start focus');
    expect(find.text('Focus mode'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Backup import is nonmutating until decrypted preview is explicitly confirmed', (tester) async {
    size(tester);
    final repository = MemoryStudyRepository();
    repository.imported = StudySnapshot(tasks: [
      StudyTask(id: 'restored', title: 'Restored task', subject: 'Math', due: null, minutes: 20),
    ]);
    final store = await controller(repository: repository);
    await store.add([StudyTask(id: 'existing', title: 'Existing task', subject: 'English', due: null, minutes: 30)]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: BackupControls(store: store,
        selectBackup: () async => XFile.fromData(Uint8List.fromList([1]), name: 'test.studyorbit')))));
    await tapText(tester, 'Import backup');
    await tester.enterText(find.byType(TextFormField), 'wrong password');
    await tapText(tester, 'Decrypt and preview');
    expect(find.textContaining('Backup failed.'), findsOneWidget);
    expect(store.tasks.single.id, 'existing');
    await tapText(tester, 'Import backup');
    await tester.enterText(find.byType(TextFormField), 'correct password');
    await tapText(tester, 'Decrypt and preview');
    expect(find.text('Replace local library?'), findsOneWidget);
    expect(find.textContaining('Backup preview: 1 tasks, 0 drafts'), findsOneWidget);
    expect(store.tasks.single.id, 'existing');
    await tapText(tester, 'Cancel');
    expect(store.tasks.single.id, 'existing');
    await tapText(tester, 'Import backup');
    await tester.enterText(find.byType(TextFormField), 'correct password');
    await tapText(tester, 'Decrypt and preview');
    await tapText(tester, 'Replace library');
    expect(store.tasks.single.id, 'restored');
    expect(find.text('Backup restored.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Failed focus save blocks leaving and retry uses the same segment ID', (tester) async {
    size(tester);
    final repository = MemoryStudyRepository();
    final store = RecordingStudyController(repository: repository, gateway: FakeHostedGateway());
    await store.load();
    final task = StudyTask(id: 'focus', title: 'Practice equations', subject: 'Math', due: null, minutes: 30);
    await store.add([task]);
    var now = DateTime(2026, 11, 15, 16);
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) => Scaffold(
      body: TextButton(onPressed: () => Navigator.of(ctx).push<void>(MaterialPageRoute(
          builder: (_) => FocusPage(task: task, store: store, now: () => now))),
          child: const Text('Open focus')),
    ))));
    await tapText(tester, 'Open focus');
    await tapText(tester, 'Start');
    now = now.add(const Duration(seconds: 47));
    repository.failWrites = true;
    await tester.tap(find.byTooltip('Save and go back'));
    await tester.pumpAndSettle();
    expect(find.text('Focus mode'), findsOneWidget);
    expect(store.tasks.single.spentSeconds, 0);
    expect(store.attempts, hasLength(1));
    repository.failWrites = false;
    await tester.tap(find.byTooltip('Save and go back'));
    await tester.pumpAndSettle();
    expect(find.text('Open focus'), findsOneWidget);
    expect(store.attempts, hasLength(2));
    expect(store.attempts.first, store.attempts.last);
    expect(store.tasks.single.spentSeconds, 47);
    expect(store.tasks.single.remainingSeconds, 1800 - 47);
    expect(store.tasks.single.done, isFalse);
    expect(store.focusRecords.single.focusedSeconds, 47);
    expect(tester.takeException(), isNull);
  });
}
