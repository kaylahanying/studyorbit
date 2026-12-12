part of '../app.dart';

class _Evening extends StatelessWidget {
  const _Evening({
    required this.wide,
    required this.day,
    required this.plan,
    required this.tasks,
    required this.planning,
    required this.advised,
    required this.localPlan,
    required this.selectedCourses,
    required this.onCourses,
    required this.onDay,
    required this.onPick,
    required this.onLocal,
    required this.onAi,
    required this.onCapture,
    required this.onSample,
    required this.onFocus,
    required this.onEdit,
    required this.onCalendar,
    required this.onTasks,
    required this.drafts,
  });
  final DateTime day;
  final EveningPlan plan;
  final List<StudyTask> tasks;
  final bool wide, planning, advised, localPlan;
  final Set<String> selectedCourses;
  final ValueChanged<Set<String>> onCourses;
  final ValueChanged<DateTime> onDay, onCalendar;
  final VoidCallback onPick, onLocal, onAi, onTasks;
  final void Function([int mode]) onCapture;
  final VoidCallback? onSample;
  final void Function(StudyTask, int) onFocus;
  final ValueChanged<StudyTask> onEdit;
  final Widget? drafts;

  @override
  Widget build(BuildContext context) {
    final today = dayOnly(DateTime.now());
    final tomorrow = calendarDayAfter(today);
    final work = plan.blocks.where((b) => b.taskId != null);
    final next = work.firstOrNull;
    final byId = {for (final t in tasks) t.id: t};
    final minutes = work.fold<int>(0, (sum, b) => sum + b.minutes);
    final overflow = plan.unscheduledMinutes.values.fold<int>(
      0,
      (sum, n) => sum + n,
    );
    final dates =
        tasks
            .where(
              (t) => !t.done && t.due != null && !dayOnly(t.due!).isBefore(day),
            )
            .toList()
          ..sort(_byDeadline);
    final after = calendarDayAfter(day);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide) ...[
          _CaptureBar(onCapture: onCapture),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final date in [today, tomorrow])
              ChoiceChip(
                label: Text(date == today ? 'Today' : 'Tomorrow'),
                selected: day == date,
                onSelected: planning ? null : (_) => onDay(date),
              ),
            TextButton.icon(
              onPressed: planning ? null : onPick,
              icon: const Icon(Icons.calendar_today_outlined, size: 17),
              label: Text(
                day == today || day == tomorrow
                    ? 'Pick date'
                    : _dateLabel(context, day),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _Spotlight(
          next: next,
          empty: tasks.isEmpty,
          ended: plan.blocks.isEmpty,
          onAction: next != null
              ? () => onFocus(byId[next.taskId]!, next.minutes)
              : tasks.isEmpty
              ? onCapture
              : plan.blocks.isEmpty
              ? onPick
              : onTasks,
        ),
        if (drafts != null) ...[const SizedBox(height: 12), drafts!],
        const SizedBox(height: 24),
        _Columns(
          primary: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: Text('Schedule', style: _sectionStyle)),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: planning ? null : onAi,
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(
                        planning
                            ? 'Planning…'
                            : advised
                            ? 'AI replan'
                            : 'AI plan',
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (tasks.isEmpty)
                    TextButton.icon(
                      onPressed: planning ? null : onSample,
                      icon: const Icon(Icons.playlist_add_rounded),
                      label: const Text('Load sample tasks'),
                    )
                  else
                    Text('$minutes min of study planned', style: _detail),
                  if (advised)
                    const Text('AI priorities applied', style: _detail),
                  if (localPlan)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('Using local plan', style: _detail),
                    )
                  else if (tasks.isNotEmpty || advised)
                    TextButton.icon(
                      onPressed: planning ? null : onLocal,
                      icon: const Icon(Icons.offline_bolt_outlined, size: 18),
                      label: const Text('Use local plan'),
                    ),
                ],
              ),
              if (planning) const LinearProgressIndicator(),
              for (final id in plan.needsEstimates)
                ListTile(
                  title: Text(byId[id]!.title),
                  subtitle: const Text(
                    'Update remaining time to schedule this task.',
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => onEdit(byId[id]!),
                ),
              if (overflow > 0) ...[
                Card(
                  color: _peach,
                  child: ListTile(
                    title: Text('$overflow min won’t fit this evening'),
                    subtitle: const Text(
                      'Adjust your estimates or move work to another day.',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: onTasks,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (plan.blocks.isNotEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      children: [
                        for (final (i, block) in plan.blocks.indexed)
                          _TimeRow(
                            block: block,
                            first: i == 0,
                            last: i == plan.blocks.length - 1,
                            onStart: block.taskId == null
                                ? null
                                : () => onFocus(
                                    byId[block.taskId]!,
                                    block.minutes,
                                  ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          secondary: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (dates.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Coming up', style: _sectionStyle),
                ),
                Card(
                  child: Column(
                    children: [
                      for (final t in dates.take(3))
                        ListTile(
                          onTap: () => onCalendar(t.due!),
                          title: Text(
                            t.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${t.kind == TaskKind.exam ? 'Exam' : 'Due'} ${_dateLabel(context, t.due!)}${t.dueTimeKnown ? ' at ${clockTime(t.due!)}' : ''}',
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            size: 20,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  day == today
                      ? 'Tomorrow’s classes'
                      : 'Classes on ${_dateLabel(context, after)}',
                  style: _sectionStyle,
                ),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Select subjects to move related work up the schedule.',
                        style: _detail,
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        children: [
                          for (final s in subjects.where((s) => s != 'Other'))
                            FilterChip(
                              label: Text(s),
                              showCheckmark: true,
                              selected: selectedCourses.contains(s),
                              onSelected: (enable) {
                                final updated = {...selectedCourses};
                                enable ? updated.add(s) : updated.remove(s);
                                onCourses(updated);
                              },
                            ),
                        ],
                      ),
                      if (selectedCourses.isNotEmpty) ...[
                        const Divider(height: 28),
                        const Text('Class checklist', style: _strong),
                        const SizedBox(height: 6),
                        for (final s in selectedCourses)
                          Text(
                            '$s: Review notes and pack materials.',
                            style: _detail,
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              if (tasks.any(_isPrep)) ...[
                const SizedBox(height: 16),
                Card(
                  child: ExpansionTile(
                    title: const Text('Review and preview'),
                    children: [
                      for (final t in tasks.where(_isPrep))
                        ListTile(
                          title: Text(t.title),
                          subtitle: Text(t.subject),
                          trailing: const Icon(Icons.edit_outlined, size: 18),
                          onTap: () => onEdit(t),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  static bool _isPrep(StudyTask t) =>
      !t.done && (t.kind == TaskKind.preview || t.kind == TaskKind.review);
}

class _Spotlight extends StatelessWidget {
  const _Spotlight({
    required this.next,
    required this.empty,
    required this.ended,
    required this.onAction,
  });
  final PlanBlock? next;
  final bool empty, ended;
  final VoidCallback onAction;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth > 580;
      final pad = wide ? 32.0 : 20.0;
      final block = next;
      final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
      return ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: ColoredBox(
          color: const Color(0xFF302F79),
          child: Stack(
            children: [
              const Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(painter: _Observatory()),
                ),
              ),
              if (largeType)
                const Positioned.fill(
                  child: ColoredBox(color: Color(0x99302F79)),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  pad,
                  pad,
                  largeType ? pad : constraints.maxWidth * (wide ? .42 : .30),
                  pad,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      block != null
                          ? 'Next session   ${clockTime(block.start)} – ${clockTime(block.end)}'
                          : ended
                          ? 'Study window closed'
                          : '16:00 – 21:00',
                      style: const TextStyle(
                        color: Color(0xFFE4E2FF),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      block?.title ??
                          (empty
                              ? 'Plan your first session'
                              : ended
                              ? 'Choose another evening'
                              : 'No study sessions planned'),
                      maxLines: block == null ? null : 3,
                      overflow: block == null ? null : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: wide ? 30 : 23,
                        height: 1.22,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: -.65,
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: onAction,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF302F79),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                      icon: Icon(
                        block != null
                            ? Icons.play_arrow_rounded
                            : empty
                            ? Icons.add_rounded
                            : ended
                            ? Icons.event_outlined
                            : Icons.checklist_rounded,
                        size: 20,
                      ),
                      label: Text(
                        block != null
                            ? 'Start focus'
                            : empty
                            ? 'Add study tasks'
                            : ended
                            ? 'Pick a date'
                            : 'View tasks',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _CaptureBar extends StatelessWidget {
  const _CaptureBar({required this.onCapture});
  final ValueChanged<int> onCapture;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final stacked = box.maxWidth < 350 * scale;
      final voice = FilledButton.icon(
        onPressed: () => onCapture(2),
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 62),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        icon: const Icon(Icons.mic_rounded, size: 26),
        label: const Text('Voice input', textAlign: TextAlign.center),
      );
      final alternatives = [
        for (final (name, icon, mode) in const [
          ('Text', Icons.edit_note_rounded, 0),
          ('Photo', Icons.camera_alt_outlined, 1),
        ])
          Expanded(
            child: TextButton(
              onPressed: () => onCapture(mode),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 2,
                children: [
                  Icon(icon, color: muted, size: 22),
                  Text(
                    name,
                    textAlign: TextAlign.center,
                    style: _detail.copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
      ];
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    voice,
                    Row(children: alternatives),
                  ],
                )
              : Row(
                  children: [
                    Expanded(flex: 3, child: voice),
                    ...alternatives,
                  ],
                ),
        ),
      );
    },
  );
}

class _TimeRow extends StatelessWidget {
  const _TimeRow({
    required this.block,
    required this.first,
    required this.last,
    required this.onStart,
  });
  final PlanBlock block;
  final bool first, last;
  final VoidCallback? onStart;
  @override
  Widget build(BuildContext context) {
    final study = onStart != null;
    final dinner = !study && block.title == 'Dinner';
    final color = study
        ? violet
        : dinner
        ? _rust
        : teal;
    final big = MediaQuery.textScalerOf(context).scale(14) > 19;
    final time = Text(
      clockTime(block.start),
      style: const TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 13,
        color: muted,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!big)
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: SizedBox(width: 46, child: time),
            ),
          Expanded(
            child: Stack(
              children: [
                Positioned(
                  left: 10,
                  top: first ? 27 : 0,
                  bottom: last ? null : 0,
                  height: last ? (first ? 0 : 27) : null,
                  child: Container(width: 2, color: rule),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 21, left: 5),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                    child: const SizedBox.square(dimension: 12),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(34, 15, 0, 15),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (big) time,
                            Text(
                              block.title,
                              style: _strong.copyWith(
                                color: study ? ink : color,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              study
                                  ? '${block.minutes} min · ${block.subtitle}'
                                  : '${block.minutes} min · Until ${clockTime(block.end)}',
                              style: _detail,
                            ),
                          ],
                        ),
                      ),
                      if (study)
                        IconButton.filledTonal(
                          tooltip: 'Focus',
                          onPressed: onStart,
                          icon: const Icon(
                            Icons.play_arrow_rounded,
                            color: violet,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
