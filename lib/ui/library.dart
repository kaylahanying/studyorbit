part of '../app.dart';

int _byDeadline(StudyTask a, StudyTask b) {
  if (a.due == null) return b.due == null ? 0 : 1;
  return b.due == null ? -1 : a.due!.compareTo(b.due!);
}

String _librarySummary(List<StudyTask> tasks) {
  final done = tasks.where((t) => t.done).length;
  final exams = tasks.where((t) => t.kind == TaskKind.exam && !t.done).length;
  return '${tasks.length - done - exams} to do · $done completed · $exams ${exams == 1 ? 'exam' : 'exams'}';
}

class _LibraryFilters {
  String filter = 'All';
  String query = '';

  bool matches(StudyTask t) {
    final term = query.trim().toLowerCase();
    if (term.isNotEmpty &&
        !t.title.toLowerCase().contains(term) &&
        !t.subject.toLowerCase().contains(term)) {
      return false;
    }
    return switch (filter) {
      'To do' => !t.done && t.kind != TaskKind.exam,
      'Exams' => t.kind == TaskKind.exam,
      'Needs practice' => t.weak,
      'Completed' => t.done,
      _ => true,
    };
  }
}

class _TaskLibrary extends StatefulWidget {
  const _TaskLibrary({
    required this.header,
    required this.filters,
    required this.tasks,
    required this.tile,
    required this.drafts,
    required this.onAdd,
  });
  final Widget header;
  final _LibraryFilters filters;
  final List<StudyTask> tasks;
  final Widget Function(StudyTask) tile;
  final Widget? drafts;
  final VoidCallback onAdd;
  @override
  State<_TaskLibrary> createState() => _TaskLibraryState();
}

class _TaskLibraryState extends State<_TaskLibrary> {
  late final _search = TextEditingController(text: widget.filters.query);
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filters = widget.filters;
    final items = widget.tasks.where(filters.matches).toList()
      ..sort((a, b) {
        if (a.done != b.done) return a.done ? 1 : -1;
        return _byDeadline(a, b);
      });
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.header,
              if (widget.drafts != null) ...[
                widget.drafts!,
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _search,
                onChanged: (text) => setState(() => filters.query = text),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  labelText: 'Search tasks or subjects',
                  suffixIcon: filters.query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () => setState(() {
                            _search.clear();
                            filters.query = '';
                          }),
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final f in [
                    'All',
                    'To do',
                    'Exams',
                    'Needs practice',
                    'Completed',
                  ])
                    ChoiceChip(
                      label: Text(f),
                      selected: filters.filter == f,
                      onSelected: (_) => setState(() => filters.filter = f),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (widget.tasks.isEmpty)
                _Empty(
                  icon: Icons.checklist_rounded,
                  title: 'No tasks yet',
                  detail: 'Add an assignment, a review session or an exam.',
                  action: FilledButton(
                    onPressed: widget.onAdd,
                    child: const Text('Add a task'),
                  ),
                )
              else if (items.isEmpty)
                _Empty(
                  icon: Icons.search_off_rounded,
                  title: 'No matching tasks',
                  detail: 'Try another subject or filter.',
                  action: TextButton(
                    onPressed: () => setState(() {
                      filters.filter = 'All';
                      filters.query = '';
                      _search.clear();
                    }),
                    child: const Text('Clear filters'),
                  ),
                ),
            ],
          ),
        ),
        SliverList.builder(
          itemCount: items.length,
          itemBuilder: (_, i) => widget.tile(items[i]),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    required this.edit,
    required this.focus,
    required this.toggle,
    required this.defer,
    required this.delete,
  });
  final StudyTask task;
  final VoidCallback edit, focus, toggle, defer, delete;
  @override
  Widget build(BuildContext context) {
    final exam = task.kind == TaskKind.exam;
    final due = task.due;
    final overdue =
        !task.done &&
        due != null &&
        (task.dueTimeKnown
            ? due.isBefore(DateTime.now())
            : dayOnly(due).isBefore(dayOnly(DateTime.now())));
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (exam)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Icon(Icons.event_outlined, color: _rust),
                    )
                  else
                    Checkbox(
                      value: task.done,
                      onChanged: (_) => toggle(),
                      semanticLabel: task.title,
                    ),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: edit,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              task.title,
                              style: _strong.copyWith(
                                fontSize: 16,
                                decoration: task.done
                                    ? TextDecoration.lineThrough
                                    : null,
                                color: task.done ? muted : ink,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '${task.subject} · ${kindName(task.kind)}${exam || task.done ? '' : ' · ${task.remaining} min left'}',
                              style: _detail,
                            ),
                            if (exam || task.scheduledFor != null)
                              Text(
                                _studyScheduleLabel(task),
                                style: _detail.copyWith(
                                  color: exam ? _rust : teal,
                                ),
                              ),
                            if (!exam)
                              Text(
                                due == null
                                    ? 'No deadline'
                                    : '${overdue ? 'Overdue' : 'Due'} ${_dateLabel(context, due)}${task.dueTimeKnown ? ' at ${clockTime(due)}' : ''}',
                                style: _detail.copyWith(
                                  color: overdue ? _rust : muted,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Task options',
                    icon: const Icon(Icons.more_horiz_rounded),
                    onSelected: (value) => switch (value) {
                      'edit' => edit(),
                      'defer' => defer(),
                      _ => delete(),
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Edit task'),
                      ),
                      if (!exam && !task.done)
                        const PopupMenuItem(
                          value: 'defer',
                          child: Text('Defer until tomorrow'),
                        ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete task'),
                      ),
                    ],
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 48, right: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (task.weak)
                      const _Tag(
                        label: 'Needs practice',
                        background: _peach,
                        foreground: _rust,
                      ),
                    if (task.deferredUntil != null)
                      _Tag(
                        label:
                            'Deferred until ${_dateLabel(context, task.deferredUntil!)}',
                        background: mint,
                        foreground: teal,
                      ),
                    if (!exam && !task.done)
                      TextButton.icon(
                        onPressed: task.remainingSeconds == 0 ? edit : focus,
                        icon: Icon(
                          task.remainingSeconds == 0
                              ? Icons.edit_outlined
                              : Icons.play_arrow_rounded,
                          size: 19,
                        ),
                        label: Text(
                          task.remainingSeconds == 0
                              ? 'Update estimate'
                              : 'Focus',
                        ),
                      ),
                  ],
                ),
              ),
              if (task.steps.isNotEmpty)
                ExpansionTile(
                  tilePadding: const EdgeInsets.only(left: 48, right: 16),
                  title: Text(
                    '${task.steps.length} ${task.steps.length == 1 ? 'step' : 'steps'}',
                    style: _detail,
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(48, 0, 16, 8),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, step) in task.steps.indexed)
                      Text('${i + 1}. $step', style: _detail),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.background,
    required this.foreground,
  });
  final String label;
  final Color background, foreground;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 12,
        color: foreground,
      ),
    ),
  );
}

enum _Entry {
  study('Study', teal),
  due('Due', violet),
  exam('Exam', _rust);

  const _Entry(this.label, this.color);
  final String label;
  final Color color;
  Widget dot() => DecoratedBox(
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    child: const SizedBox.square(dimension: 6),
  );
}

class _Calendar extends StatelessWidget {
  const _Calendar({
    required this.tasks,
    required this.selected,
    required this.onSelect,
    required this.onPlan,
    required this.tile,
  });
  final List<StudyTask> tasks;
  final DateTime selected;
  final ValueChanged<DateTime> onSelect, onPlan;
  final Widget Function(StudyTask) tile;
  @override
  Widget build(BuildContext context) {
    final today = dayOnly(DateTime.now());
    final first = DateTime(selected.year, selected.month);
    final days = DateTime(first.year, first.month + 1, 0).day;
    final offset = first.weekday - 1;
    final marks = <int, Set<_Entry>>{};
    final daily = <StudyTask>[], undated = <StudyTask>[];
    void mark(DateTime? date, _Entry kind) {
      if (date != null &&
          date.month == first.month &&
          date.year == first.year) {
        (marks[date.day] ??= {}).add(kind);
      }
    }

    for (final t in tasks) {
      final study = t.kind == TaskKind.exam ? null : t.scheduledFor;
      mark(study, _Entry.study);
      mark(t.due, t.kind == TaskKind.exam ? _Entry.exam : _Entry.due);
      if (study == null && t.due == null) undated.add(t);
      if ((study != null && sameCalendarDay(study, selected)) ||
          (t.due != null && sameCalendarDay(t.due!, selected))) {
        daily.add(t);
      }
    }
    daily.sort(_byDeadline);
    final local = MaterialLocalizations.of(context);
    return _Columns(
      equal: true,
      primary: Card(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Previous month',
                    onPressed: () =>
                        onSelect(DateTime(first.year, first.month - 1)),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Expanded(
                    child: Text(
                      local.formatMonthYear(first),
                      textAlign: TextAlign.center,
                      style: _sectionStyle,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next month',
                    onPressed: () =>
                        onSelect(DateTime(first.year, first.month + 1)),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  for (final d in ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                    Expanded(
                      child: Text(
                        d,
                        textAlign: TextAlign.center,
                        style: _detail,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              for (var start = 1 - offset; start <= days; start += 7)
                Row(
                  children: [
                    for (var n = start; n < start + 7; n++)
                      Expanded(
                        child: n < 1 || n > days
                            ? const SizedBox()
                            : _day(
                                context,
                                DateTime(first.year, first.month, n),
                                marks[n] ?? const {},
                                today,
                              ),
                      ),
                  ],
                ),
              const Divider(height: 20),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 14,
                runSpacing: 6,
                children: [
                  for (final kind in _Entry.values)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        kind.dot(),
                        const SizedBox(width: 6),
                        Text(kind.label, style: _detail),
                      ],
                    ),
                  TextButton(
                    onPressed: () => onSelect(today),
                    child: const Text('Today'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      secondary: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(_dateLabel(context, selected), style: _sectionStyle),
              if (!selected.isBefore(today) &&
                  !selected.isAfter(calendarDayAfter(today, 30)))
                TextButton.icon(
                  onPressed: () => onPlan(selected),
                  label: const Text('Plan this day'),
                  icon: const Icon(Icons.view_day_outlined, size: 18),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (daily.isEmpty)
            const _Empty(
              icon: Icons.event_available_outlined,
              title: 'Nothing scheduled',
              detail: 'No study sessions, deadlines or exams on this date.',
            )
          else
            _Agenda(key: ValueKey(selected), tasks: daily, tile: tile),
          if (undated.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('No deadline', style: _sectionStyle),
            const SizedBox(height: 12),
            _Agenda(key: const ValueKey('undated'), tasks: undated, tile: tile),
          ],
        ],
      ),
    );
  }

  Widget _day(
    BuildContext context,
    DateTime date,
    Set<_Entry> marks,
    DateTime today,
  ) {
    final active = date == selected;
    return Semantics(
      selected: active,
      button: true,
      label: [
        MaterialLocalizations.of(context).formatFullDate(date),
        if (date == today) 'Today',
        for (final item in marks) item.label,
      ].join(', '),
      child: InkWell(
        key: ValueKey('calendar-${calendarDateKey(date)}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => onSelect(date),
        child: ExcludeSemantics(
          child: Container(
            constraints: const BoxConstraints(minHeight: 50),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  alignment: Alignment.center,
                  constraints: const BoxConstraints(minHeight: 30),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active ? violet : null,
                    border: date == today && !active
                        ? Border.all(color: violet, width: 1.5)
                        : null,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${date.day}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: active ? Colors.white : ink,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                SizedBox(
                  height: 6,
                  child: Wrap(
                    spacing: 3,
                    children: [for (final m in marks) m.dot()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Agenda extends StatefulWidget {
  const _Agenda({super.key, required this.tasks, required this.tile});
  final List<StudyTask> tasks;
  final Widget Function(StudyTask) tile;
  @override
  State<_Agenda> createState() => _AgendaState();
}

class _AgendaState extends State<_Agenda> {
  int shown = 20;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final task in widget.tasks.take(shown)) widget.tile(task),
      if (shown < widget.tasks.length)
        OutlinedButton(
          onPressed: () => setState(() => shown += 20),
          child: Text('Show more (${widget.tasks.length - shown} left)'),
        ),
    ],
  );
}
