import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'domain/task.dart';
import 'domain/planner.dart';
import 'domain/parser.dart';
import 'domain/study_state.dart';
import 'services/study_controller.dart';
import 'services/media_cleanup.dart';
import 'services/hosted_ai.dart';
import 'services/study_ai.dart';
import 'services/voice_recorder.dart';
import 'data/backup_codec.dart';

import 'package:file_selector/file_selector.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

part 'ui/capture_page.dart';
part 'ui/model_voice.dart';
part 'ui/task_editor.dart';
part 'ui/focus_page.dart';
part 'ui/hosted_controls.dart';
part 'ui/backup_controls.dart';
part 'ui/evidence_controls.dart';
part 'ui/design.dart';
part 'ui/evening.dart';
part 'ui/library.dart';
part 'ui/observatory.dart';

String _minuteLabel(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

String _studyScheduleLabel(StudyTask task) {
  if (task.kind == TaskKind.exam) {
    return task.due == null
        ? 'Exam event · date not set'
        : 'Exam event · ${calendarDateKey(task.due!)}${task.dueTimeKnown ? ' ${clockTime(task.due!)}' : ''}';
  }
  final day = task.scheduledFor;
  final window = task.windowStartMinute == null
      ? ''
      : ' · ${_minuteLabel(task.windowStartMinute!)}–${_minuteLabel(task.windowEndMinute!)}';
  return '${day == null ? 'Study date not set' : 'Study on ${calendarDateKey(day)}'}$window';
}

const subjects = [
  'Math',
  'English',
  'Physics',
  'Chemistry',
  'Biology',
  'History',
  'Chinese',
  'Other',
];

const appDisplayName = 'Study Executive Assistant';

class StudyOrbitApp extends StatelessWidget {
  const StudyOrbitApp({super.key, required this.store});
  final StudyController store;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: appDisplayName,
    locale: const Locale('en', 'US'),
    debugShowCheckedModeBanner: false,
    theme: _studyTheme(),
    home: Home(store: store),
  );
}

class Home extends StatefulWidget {
  const Home({super.key, required this.store});
  final StudyController store;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  DateTime selectedDay = dayOnly(DateTime.now());
  final library = _LibraryFilters();
  DateTime? selectedPlanDay;
  DateTime get planDay {
    final now = DateTime.now();
    final selected = selectedPlanDay;
    if (selected != null && !selected.isBefore(dayOnly(now))) return selected;
    return now.hour >= 21
        ? DateTime(now.year, now.month, now.day + 1)
        : dayOnly(now);
  }

  bool planning = false;
  bool localPlan = false;
  StudyController get store => widget.store;
  void _select(int index) => setState(() => tab = index);
  @override
  void initState() {
    super.initState();
    store.addListener(_refresh);
  }

  @override
  void dispose() {
    store.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> action(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (_) {
      toast(
        'Unable to save. Please try again. ${store.error ?? 'Check your device storage.'}',
      );
    }
  }

  Future<void> capture([int mode = 2]) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CapturePage(
          mode: mode,
          deletePhotos: store.deletePhotos,
          store: store,
        ),
      ),
    );
  }

  Future<void> edit(StudyTask task) async {
    final edited = await showModalBottomSheet<StudyTask>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TaskEditor(task: task),
    );
    if (edited != null) {
      await action(() => store.saveTask(edited));
    }
  }

  Future<void> focus(StudyTask task, [int? minutes]) async {
    if (task.kind == TaskKind.exam) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FocusPage(task: task, store: store, minutes: minutes),
      ),
    );
    _refresh();
  }

  Future<void> _planWithAi({bool replan = false}) async {
    if (planning) return;
    setState(() => planning = true);
    final client = StudyAiClient(gateway: store.gateway);
    final day = planDay;
    try {
      final snapshot = store.snapshot;
      if (!await approveAiRequest(
        context,
        store.gateway,
        snapshot,
        operation: replan ? 'replanning' : 'planning',
        day: day,
      )) {
        return;
      }
      final now = DateTime.now();
      final advice = await client.advisePlan(
        context: snapshot,
        day: day,
        now: now,
        consent: true,
      );
      await store.applyAdvice(day, advice, basedOn: snapshot);
      if (mounted) {
        setState(() {
          localPlan = false;
        });
      }
    } catch (e) {
      toast('AI planning failed. Your existing plan is unchanged. $e');
    } finally {
      client.close();
      if (mounted) setState(() => planning = false);
    }
  }

  Future<void> _choosePlanDay() async {
    if (planning) return;
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: planDay,
      firstDate: dayOnly(now),
      lastDate: DateTime(now.year, now.month, now.day + 30),
    );
    if (date != null && mounted) setState(() => selectedPlanDay = date);
  }

  Widget _draftInbox() => Card(
    color: lavender,
    child: ListTile(
      leading: const Icon(Icons.drafts_outlined, color: violet),
      title: Text(
        '${store.drafts.length} saved ${store.drafts.length == 1 ? 'draft' : 'drafts'} to review',
      ),
      subtitle: const Text('Not scheduled until you confirm.'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CapturePage(
            mode: 0,
            deletePhotos: store.deletePhotos,
            store: store,
            reviewDrafts: true,
          ),
        ),
      ),
    ),
  );

  Widget _coursesSettings() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final date = store.coursesDate;
    final stale =
        store.tomorrowSubjects.isNotEmpty &&
        (date == null || dayOnly(date) != tomorrow);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Dated courses',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              date == null
                  ? 'No course date confirmed'
                  : 'Course date: ${date.year}/${date.month}/${date.day}',
            ),
            if (stale)
              const Text(
                'These courses are undated or not for tomorrow. They are not used to prioritize tomorrow’s plan.',
                style: TextStyle(color: Color(0xFF936128)),
              ),
            Text(
              store.tomorrowSubjects.isEmpty
                  ? 'No courses selected'
                  : store.tomorrowSubjects.join(', '),
            ),
            TextButton.icon(
              onPressed: store.busy ? null : _editCourses,
              icon: const Icon(Icons.calendar_today_outlined),
              label: const Text('Set or reconfirm courses'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editCourses() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate:
          store.coursesDate ?? DateTime(now.year, now.month, now.day + 1),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100, 12, 31),
    );
    if (date == null || !mounted) return;
    final selected = {...store.tomorrowSubjects};
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text('Courses for ${date.year}/${date.month}/${date.day}'),
          content: SingleChildScrollView(
            child: Wrap(
              spacing: 8,
              children: [
                for (final subject in subjects.where((s) => s != 'Other'))
                  FilterChip(
                    label: Text(subject),
                    selected: selected.contains(subject),
                    onSelected: (value) => update(() {
                      value ? selected.add(subject) : selected.remove(subject);
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected),
              child: const Text('Confirm dated courses'),
            ),
          ],
        ),
      ),
    );
    if (result != null) await action(() => store.updateCourses(result, date));
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 960;
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (wide) _Sidebar(selected: tab, onSelect: _select),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1192),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final gutter = constraints.maxWidth >= 680 ? 32.0 : 16.0;
                      final roomy = constraints.maxWidth >= 680;
                      final day = planDay;
                      final showAdd =
                          tab != 3 && (tab != 0 || store.tasks.isNotEmpty);
                      final header = _PageHeading(
                        title: [
                          'Evening plan',
                          'Tasks',
                          'Calendar',
                          'Your study space',
                        ][tab],
                        subtitle: switch (tab) {
                          0 => MaterialLocalizations.of(
                            context,
                          ).formatFullDate(day),
                          1 => _librarySummary(store.tasks),
                          2 => 'Study sessions, deadlines and exams',
                          _ => 'Study Executive Assistant',
                        },
                        onAdd: showAdd ? capture : null,
                        roomy: roomy,
                      );
                      return Padding(
                        padding: EdgeInsets.symmetric(horizontal: gutter),
                        child: Column(
                          children: [
                            if (store.error != null)
                              _StorageWarning(message: store.error!),
                            Expanded(
                              child: KeyedSubtree(
                                key: ValueKey(tab),
                                child: switch (tab) {
                                  1 => _TaskLibrary(
                                    header: header,
                                    filters: library,
                                    tasks: store.tasks,
                                    drafts: store.drafts.isEmpty
                                        ? null
                                        : _draftInbox(),
                                    tile: _taskCard,
                                    onAdd: capture,
                                  ),
                                  _ => SingleChildScrollView(
                                    padding: const EdgeInsets.only(bottom: 36),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        header,
                                        if (tab == 0)
                                          _today(day, wide: wide)
                                        else if (tab == 2)
                                          _Calendar(
                                            selected: selectedDay,
                                            tasks: store.tasks,
                                            tile: _taskCard,
                                            onSelect: (date) => setState(
                                              () => selectedDay = date,
                                            ),
                                            onPlan: (date) => setState(() {
                                              selectedPlanDay = date;
                                              tab = 0;
                                            }),
                                          )
                                        else
                                          _settings(),
                                      ],
                                    ),
                                  ),
                                },
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : _MobileNav(
              selected: tab,
              onSelect: _select,
              onVoice: () => capture(2),
            ),
    );
  }

  Widget _today(DateTime day, {required bool wide}) {
    final now = DateTime.now();
    final from = sameCalendarDay(day, now) ? now : null;
    final plan = localPlan
        ? Planner().generate(
            store.tasks,
            day,
            from: from,
            tomorrowSubjects: store.effectiveTomorrowSubjects(day),
          )
        : store.planFor(day, from: from);
    final advised =
        !localPlan &&
        store.snapshot.adviceByDate.containsKey(calendarDateKey(day));
    return _Evening(
      wide: wide,
      day: day,
      plan: plan,
      tasks: store.tasks,
      planning: planning,
      advised: advised,
      localPlan: localPlan,
      selectedCourses: store.effectiveTomorrowSubjects(day),
      onCourses: (courses) =>
          action(() => store.updateCourses(courses, calendarDayAfter(day))),
      onDay: (value) => setState(() => selectedPlanDay = value),
      onPick: _choosePlanDay,
      onLocal: () => setState(() => localPlan = true),
      onAi: () => _planWithAi(replan: advised),
      onCapture: capture,
      onSample: store.busy ? null : () => action(store.sample),
      onFocus: focus,
      onEdit: edit,
      onCalendar: (date) => setState(() {
        selectedDay = dayOnly(date);
        tab = 2;
      }),
      onTasks: () => _select(1),
      drafts: store.drafts.isEmpty ? null : _draftInbox(),
    );
  }

  Widget _taskCard(StudyTask task) => _TaskRow(
    key: ValueKey(task.id),
    task: task,
    edit: () => edit(task),
    focus: () => focus(task),
    toggle: () => action(() => store.toggle(task)),
    defer: () => action(() => store.defer(task)),
    delete: () => _deleteTask(task),
  );

  Future<void> _deleteTask(StudyTask t) async {
    final yes = await confirm(
      context,
      'Delete this task?',
      'This will delete ${t.title}. This cannot be undone.',
    );
    if (yes) {
      await action(() => store.deleteTask(t));
    }
  }

  Widget _settings() => _Columns(
    equal: true,
    primary: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ProgressSummary(tasks: store.tasks),
        const SizedBox(height: 16),
        _coursesSettings(),
        const SizedBox(height: 16),
        HostedServiceCard(gateway: store.gateway),
        const SizedBox(height: 16),
        BackupControls(store: store),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.source_outlined, color: violet),
            title: const Text('Saved sources and marked feedback'),
            subtitle: Text(
              '${store.evidence.length}/${StudySnapshot.maxEvidenceRecords} saved sources',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => manageSavedSources(context, store),
          ),
        ),
      ],
    ),
    secondary: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Column(
            children: [
              const ListTile(
                leading: Icon(Icons.shield_outlined, color: violet),
                title: Text('Privacy on this device', style: _sectionStyle),
                subtitle: Text(
                  'Encrypted local library. Only approved AI context is sent to the named hosted provider.',
                ),
              ),
              SwitchListTile(
                title: const Text('Delete temporary photos after scanning'),
                subtitle: const Text(
                  'Only app copies are deleted. Your original photos stay safe.',
                ),
                value: store.deletePhotos,
                onChanged: (v) => action(() => store.setDeletePhotos(v)),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Delete retained photo copies'),
                subtitle: const Text(
                  'Remove app photo copies without deleting originals from your library.',
                ),
                onTap: () async {
                  if (await confirm(
                    context,
                    'Delete temporary photos?',
                    'Photo copies retained by the app will be permanently deleted.',
                  )) {
                    await action(() async {
                      await clearRetainedPhotos();
                      toast('Temporary photos deleted');
                    });
                  }
                },
              ),
              const ListTile(
                leading: Icon(Icons.mic_none_rounded),
                title: Text('Voice input'),
                subtitle: Text(
                  'Model transcription sends only the clip you approve. In the mobile app, choose On device for offline English recognition.',
                ),
              ),
              const ListTile(
                leading: Icon(Icons.notifications_none_rounded),
                title: Text('Focus and break reminders'),
                subtitle: Text(
                  'Reminders appear while the focus screen is open. Background notifications are not available.',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.delete_sweep_outlined, color: muted),
                title: const Text('Clear study history'),
                subtitle: const Text(
                  'Remove activity history; keep actual focus totals on tasks',
                ),
                onTap: () async {
                  if (await confirm(
                    context,
                    'Clear study history?',
                    'Activity history will be permanently deleted. Actual task focus totals are preserved.',
                  )) {
                    await action(() => store.clearHistory());
                  }
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline,
                  color: Colors.redAccent,
                ),
                title: const Text('Delete all local data'),
                onTap: () async {
                  if (await confirm(
                    context,
                    'Delete all data?',
                    'All tasks, study records, and settings will be permanently deleted. This cannot be undone.',
                  )) {
                    await action(() => store.clear());
                  }
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const Text('Study history', style: _sectionStyle),
        const SizedBox(height: 12),
        if (store.history.isEmpty)
          const _Empty(
            icon: Icons.history_rounded,
            title: 'No activity yet',
            detail: 'Add a task or start a focus session to see it here.',
          )
        else
          Card(
            child: Column(
              children: [
                for (final h in store.history.take(100))
                  ListTile(
                    leading: const Icon(
                      Icons.history_rounded,
                      color: muted,
                      size: 20,
                    ),
                    title: Text(
                      h.message,
                      style: const TextStyle(fontSize: 14),
                    ),
                    subtitle: Text(
                      '${_dateLabel(context, h.time)} at ${clockTime(h.time)}',
                    ),
                  ),
              ],
            ),
          ),
      ],
    ),
  );
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String message, {
  String confirmLabel = 'Delete',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    ) ??
    false;
