part of '../app.dart';

class TaskEditor extends StatefulWidget {
  const TaskEditor({super.key, required this.task});
  final StudyTask task;
  @override
  State<TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<TaskEditor> {
  final form = GlobalKey<FormState>();
  late final title = TextEditingController(text: widget.task.title);
  late final minutes = TextEditingController(text: '${widget.task.minutes}');
  late final remaining = TextEditingController(text: '${widget.task.remaining}');
  late final steps = TextEditingController(text: widget.task.steps.join('\n'));
  late final sourceQuote = TextEditingController(text: widget.task.sourceQuote);
  late final windowStart = TextEditingController(text: widget.task.windowStartMinute == null
      ? '' : _minuteLabel(widget.task.windowStartMinute!));
  late final windowEnd = TextEditingController(text: widget.task.windowEndMinute == null
      ? '' : _minuteLabel(widget.task.windowEndMinute!));
  late StudyTask task = widget.task;
  @override
  void dispose() {
    title.dispose(); minutes.dispose(); remaining.dispose(); steps.dispose();
    sourceQuote.dispose(); windowStart.dispose(); windowEnd.dispose();
    super.dispose();
  }

  int? parseMinute(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    final hour = int.parse(match[1]!), minute = int.parse(match[2]!);
    return hour <= 24 && minute < 60 && (hour < 24 || minute == 0)
        ? hour * 60 + minute : null;
  }

  String? validateWindow(String? _) {
    if (windowStart.text.trim().isEmpty && windowEnd.text.trim().isEmpty) return null;
    final start = parseMinute(windowStart.text), end = parseMinute(windowEnd.text);
    if (task.scheduledFor == null) return 'Choose a study date first';
    return start == null || end == null || start >= end
        ? 'Use HH:mm; end must be after start' : null;
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(24, 20, 24, MediaQuery.viewInsetsOf(context).bottom + 24),
    child: SingleChildScrollView(child: Form(key: form, child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Edit study task', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
        const SizedBox(height: 20),
        TextFormField(controller: title, decoration: const InputDecoration(labelText: 'Task name'),
            maxLength: 200, validator: (s) => s == null || s.trim().isEmpty ? 'Enter a task name' : null),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DropdownButtonFormField<String>(isExpanded: true, initialValue: task.subject,
              decoration: const InputDecoration(labelText: 'Subject'),
              items: [for (final s in {...subjects, task.subject}) DropdownMenuItem(value: s, child: Text(s))],
              onChanged: (v) { if (v != null) setState(() => task = task.copyWith(subject: v)); })),
          const SizedBox(width: 12),
          Expanded(child: DropdownButtonFormField<TaskKind>(isExpanded: true, initialValue: task.kind,
              decoration: const InputDecoration(labelText: 'Task type'),
              items: [for (final k in TaskKind.values) DropdownMenuItem(value: k, child: Text(kindName(k)))],
              onChanged: (v) { if (v != null) setState(() => task = task.copyWith(kind: v)); })),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: () async {
            final date = await showDatePicker(context: context, initialDate: task.due ?? DateTime.now(),
                firstDate: DateTime(2000), lastDate: DateTime(2100, 12, 31));
            if (date != null && mounted) setState(() => task = task.copyWith(due: date, dueTimeKnown: false));
          }, icon: const Icon(Icons.calendar_today, size: 15),
              label: Text(task.kind == TaskKind.exam ? _studyScheduleLabel(task) : deadlineLabel(task))),
          if (task.due != null) TextButton(onPressed: () => setState(() => task = task.copyWith(due: null, dueTimeKnown: false)),
              child: const Text('Clear deadline')),
          if (task.due != null) TextButton(onPressed: () async {
            final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(task.due!));
            if (time != null && mounted) {
              final date = task.due!;
              setState(() => task = task.copyWith(due: DateTime(date.year, date.month, date.day, time.hour, time.minute), dueTimeKnown: true));
            }
          }, child: const Text('Set deadline time')),
          if (task.dueTimeKnown) TextButton(onPressed: () => setState(() => task = task.copyWith(due: dayOnly(task.due!), dueTimeKnown: false)),
              child: const Text('Date only')),
        ]),
        if (task.kind != TaskKind.exam) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: () async {
              final date = await showDatePicker(context: context,
                initialDate: task.scheduledFor ?? DateTime.now(),
                firstDate: DateTime(2000), lastDate: DateTime(2100, 12, 31));
              if (date != null && mounted) setState(() => task = task.copyWith(scheduledFor: date));
            }, icon: const Icon(Icons.event_available_outlined),
              label: Text(task.scheduledFor == null ? 'Choose study date'
                  : 'Study date: ${calendarDateKey(task.scheduledFor!)}')),
            if (task.scheduledFor != null) TextButton(onPressed: () => setState(() {
              task = task.copyWith(scheduledFor: null, windowStartMinute: null, windowEndMinute: null);
              windowStart.clear(); windowEnd.clear();
            }), child: const Text('Clear study date')),
          ]),
          const SizedBox(height: 12),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: TextFormField(controller: windowStart,
              decoration: const InputDecoration(labelText: 'Study window start', hintText: '18:00'),
              validator: validateWindow)),
            const SizedBox(width: 12),
            Expanded(child: TextFormField(controller: windowEnd,
              decoration: const InputDecoration(labelText: 'Study window end', hintText: '21:00'),
              validator: validateWindow)),
          ]),
          TextButton(onPressed: () { windowStart.clear(); windowEnd.clear(); },
            child: const Text('Clear time window')),
        ] else const Text('Exam events appear on the calendar, not in Focus or study blocks.'),
        const SizedBox(height: 12),
        TextFormField(controller: minutes, keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Original estimated minutes'), validator: (s) {
              final n = int.tryParse(s ?? '');
              return n == null || n < 5 || n > 600 ? 'Enter 5–600 minutes' : null;
            }),
        const SizedBox(height: 12),
        TextFormField(controller: remaining, keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Remaining-work minutes',
                helperText: 'Independent of actual focus time. Zero does not mark a task complete.'), validator: (s) {
              final n = int.tryParse(s ?? '');
              return n == null || n < 0 || n > 600 ? 'Enter 0–600 minutes' : null;
            }),
        const SizedBox(height: 16),
        Text('Difficulty: ${['Easy', 'Moderate', 'Challenging'][task.difficulty - 1]}'),
        Slider(value: task.difficulty.toDouble(), min: 1, max: 3, divisions: 2,
            onChanged: (v) => setState(() => task = task.copyWith(difficulty: v.round()))),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('I need extra practice in this subject'),
            value: task.weak, onChanged: (v) => setState(() => task = task.copyWith(weak: v))),
        TextFormField(controller: steps, minLines: 2, maxLines: 5,
            decoration: const InputDecoration(labelText: 'Steps (one per line, optional)',
                hintText: 'Gather materials\nComplete exercises\nCheck and correct')),
        const SizedBox(height: 12),
        TextFormField(controller: sourceQuote, minLines: 2, maxLines: 6,
          decoration: const InputDecoration(labelText: 'Source requirement',
            helperText: 'Edit the quoted requirement. The saved original source is kept locally.')),
        const SizedBox(height: 22),
        SizedBox(width: double.infinity, child: FilledButton(onPressed: () {
          if (!form.currentState!.validate()) return;
          final remainingSeconds = remaining.text == '${widget.task.remaining}'
              ? widget.task.remainingSeconds : int.parse(remaining.text) * 60;
          Navigator.pop(context, task.copyWith(title: title.text.trim(), minutes: int.parse(minutes.text),
              remainingSeconds: remainingSeconds, sourceQuote: sourceQuote.text.trim(),
              scheduledFor: task.kind == TaskKind.exam ? null : task.scheduledFor,
              windowStartMinute: task.kind == TaskKind.exam ? null : parseMinute(windowStart.text),
              windowEndMinute: task.kind == TaskKind.exam ? null : parseMinute(windowEnd.text),
              steps: steps.text.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList()));
        }, child: const Text('Save changes'))),
      ],
    ))),
  );
}
