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
  late final remaining = TextEditingController(
    text: '${widget.task.remaining}',
  );
  late final steps = TextEditingController(text: widget.task.steps.join('\n'));
  late final sourceQuote = TextEditingController(text: widget.task.sourceQuote);
  late final windowStart = TextEditingController(
    text: widget.task.windowStartMinute == null
        ? ''
        : _minuteLabel(widget.task.windowStartMinute!),
  );
  late final windowEnd = TextEditingController(
    text: widget.task.windowEndMinute == null
        ? ''
        : _minuteLabel(widget.task.windowEndMinute!),
  );
  late StudyTask task = widget.task;
  @override
  void dispose() {
    title.dispose();
    minutes.dispose();
    remaining.dispose();
    steps.dispose();
    sourceQuote.dispose();
    windowStart.dispose();
    windowEnd.dispose();
    super.dispose();
  }

  int? parseMinute(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    final hour = int.parse(match[1]!), minute = int.parse(match[2]!);
    return hour <= 24 && minute < 60 && (hour < 24 || minute == 0)
        ? hour * 60 + minute
        : null;
  }

  String? validateWindow(String? _) {
    if (windowStart.text.trim().isEmpty && windowEnd.text.trim().isEmpty) {
      return null;
    }
    final start = parseMinute(windowStart.text),
        end = parseMinute(windowEnd.text);
    if (task.scheduledFor == null) return 'Choose a study date first';
    return start == null || end == null || start >= end
        ? 'Use HH:mm; end must be after start'
        : null;
  }

  bool get isExam => task.kind == TaskKind.exam;

  Future<void> pickDate({required bool study}) async {
    final date = await showDatePicker(
      context: context,
      initialDate: (study ? task.scheduledFor : task.due) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100, 12, 31),
    );
    if (date == null || !mounted) return;
    setState(() {
      task = study
          ? task.copyWith(scheduledFor: date)
          : task.copyWith(due: date, dueTimeKnown: false);
    });
  }

  Future<void> pickDueTime() async {
    final date = task.due!;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(date),
    );
    if (time == null || !mounted) return;
    setState(
      () => task = task.copyWith(
        due: DateTime(date.year, date.month, date.day, time.hour, time.minute),
        dueTimeKnown: true,
      ),
    );
  }

  void clearWindow() {
    windowStart.clear();
    windowEnd.clear();
  }

  void save() {
    final invalid = form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      final field = invalid.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (field.mounted) {
          Scrollable.ensureVisible(field.context, alignment: .25);
        }
      });
      return;
    }
    final remainingSeconds = remaining.text == '${widget.task.remaining}'
        ? widget.task.remainingSeconds
        : int.parse(remaining.text) * 60;
    Navigator.pop(
      context,
      task.copyWith(
        title: title.text.trim(),
        minutes: int.parse(minutes.text),
        remainingSeconds: remainingSeconds,
        sourceQuote: sourceQuote.text.trim(),
        scheduledFor: isExam ? null : task.scheduledFor,
        windowStartMinute: isExam ? null : parseMinute(windowStart.text),
        windowEndMinute: isExam ? null : parseMinute(windowEnd.text),
        steps: steps.text
            .split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final gutter = constraints.maxWidth < 380 ? 16.0 : 24.0;
            final pinSave =
                constraints.maxHeight >=
                240 + MediaQuery.textScalerOf(context).scale(48);
            final action = FilledButton(
              onPressed: save,
              child: const Text('Save changes'),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 24),
                    child: Form(
                      key: form,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Edit study task',
                                  style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                    color: ink,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Close',
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.close_rounded),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: title,
                            maxLength: 200,
                            decoration: const InputDecoration(
                              labelText: 'Task name',
                            ),
                            validator: (s) => s == null || s.trim().isEmpty
                                ? 'Enter a task name'
                                : null,
                          ),
                          const SizedBox(height: 12),
                          _EditorPair(
                            minWidth: 326,
                            first: DropdownButtonFormField<String>(
                              isExpanded: true,
                              initialValue: task.subject,
                              itemHeight: null,
                              decoration: const InputDecoration(
                                labelText: 'Subject',
                              ),
                              items: [
                                for (final s in {...subjects, task.subject})
                                  DropdownMenuItem(value: s, child: Text(s)),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(
                                    () => task = task.copyWith(subject: v),
                                  );
                                }
                              },
                            ),
                            second: DropdownButtonFormField<TaskKind>(
                              isExpanded: true,
                              initialValue: task.kind,
                              itemHeight: null,
                              decoration: const InputDecoration(
                                labelText: 'Task type',
                              ),
                              items: [
                                for (final k in TaskKind.values)
                                  DropdownMenuItem(
                                    value: k,
                                    child: Text(kindName(k)),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() => task = task.copyWith(kind: v));
                                }
                              },
                            ),
                          ),
                          const Divider(height: 40, color: rule),
                          if (isExam)
                            deadlineSection()
                          else
                            _EditorPair(
                              minWidth: 548,
                              spacing: 24,
                              first: deadlineSection(),
                              second: studySection(),
                            ),
                          const Divider(height: 40, color: rule),
                          workSection(),
                          const Divider(height: 40, color: rule),
                          const _EditorHeading(
                            Icons.notes_rounded,
                            'Steps and source',
                          ),
                          TextFormField(
                            controller: steps,
                            minLines: 2,
                            maxLines: 5,
                            decoration: const InputDecoration(
                              labelText: 'Steps (one per line, optional)',
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                              alignLabelWithHint: true,
                              hintText: 'Gather materials\nComplete exercises\nCheck and correct',
                            ),
                          ),
                          const SizedBox(height: 20),
                          TextFormField(
                            controller: sourceQuote,
                            minLines: 2,
                            maxLines: 6,
                            decoration: const InputDecoration(
                              labelText: 'Source requirement',
                              alignLabelWithHint: true,
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                              helperText: 'Edit the quoted requirement. The saved original source is kept locally.',
                              helperMaxLines: 8,
                            ),
                          ),
                          if (!pinSave) ...[const SizedBox(height: 24), action],
                        ],
                      ),
                    ),
                  ),
                ),
                if (pinSave) ...[
                  const Divider(height: 1, color: rule),
                  Padding(
                    padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 16),
                    child: action,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget deadlineSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isExam)
          const _EditorHeading(Icons.event_outlined, 'Exam date and time')
        else
          const _EditorHeading(Icons.flag_outlined, 'Deadline'),
        OutlinedButton.icon(
          onPressed: () => pickDate(study: false),
          icon: const Icon(Icons.calendar_today_outlined, size: 18),
          label: Text(
            isExam ? _studyScheduleLabel(task) : deadlineLabel(task),
            textAlign: TextAlign.center,
          ),
        ),
        if (task.due != null)
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: pickDueTime,
                child: Text(isExam ? 'Set exam time' : 'Set deadline time'),
              ),
              if (task.dueTimeKnown)
                TextButton(
                  onPressed: () => setState(
                    () => task = task.copyWith(
                      due: dayOnly(task.due!),
                      dueTimeKnown: false,
                    ),
                  ),
                  child: const Text('Date only'),
                ),
              TextButton(
                onPressed: () => setState(
                  () => task = task.copyWith(due: null, dueTimeKnown: false),
                ),
                child: Text(isExam ? 'Clear exam date' : 'Clear deadline'),
              ),
            ],
          ),
        if (isExam) ...[
          const SizedBox(height: 8),
          const Text(
            'Exam events appear on the calendar, not in Focus or study blocks.',
            style: TextStyle(color: muted, height: 1.5),
          ),
        ],
      ],
    );
  }

  Widget studySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _EditorHeading(Icons.schedule_rounded, 'Study time'),
        OutlinedButton.icon(
          onPressed: () => pickDate(study: true),
          icon: const Icon(Icons.event_available_outlined, size: 20),
          label: Text(
            task.scheduledFor == null
                ? 'Choose study date'
                : 'Study date: ${calendarDateKey(task.scheduledFor!)}',
            textAlign: TextAlign.center,
          ),
        ),
        if (task.scheduledFor != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() {
                task = task.copyWith(
                  scheduledFor: null,
                  windowStartMinute: null,
                  windowEndMinute: null,
                );
                clearWindow();
              }),
              child: const Text('Clear study date'),
            ),
          ),
        const SizedBox(height: 16),
        _EditorPair(
          minWidth: 328,
          first: TextFormField(
            controller: windowStart,
            decoration: const InputDecoration(
              labelText: 'Study window start',
              hintText: '18:00',
              floatingLabelBehavior: FloatingLabelBehavior.always,
              errorMaxLines: 4,
            ),
            validator: validateWindow,
          ),
          second: TextFormField(
            controller: windowEnd,
            decoration: const InputDecoration(
              labelText: 'Study window end',
              hintText: '21:00',
              floatingLabelBehavior: FloatingLabelBehavior.always,
              errorMaxLines: 4,
            ),
            validator: validateWindow,
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: clearWindow,
            child: const Text('Clear time window'),
          ),
        ),
      ],
    );
  }

  Widget workSection() {
    const levels = ['Easy', 'Moderate', 'Challenging'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _EditorHeading(Icons.timelapse_rounded, 'Work estimate'),
        _EditorPair(
          minWidth: 416,
          first: TextFormField(
            controller: minutes,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Original estimated minutes',
              errorMaxLines: 3,
            ),
            validator: (s) {
              final n = int.tryParse(s ?? '');
              return n == null || n < 5 || n > 600
                  ? 'Enter 5–600 minutes'
                  : null;
            },
          ),
          second: TextFormField(
            controller: remaining,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Remaining-work minutes',
              errorMaxLines: 3,
              helperText: 'Independent of actual focus time. Zero does not mark a task complete.',
              helperMaxLines: 8,
            ),
            validator: (s) {
              final n = int.tryParse(s ?? '');
              return n == null || n < 0 || n > 600
                  ? 'Enter 0–600 minutes'
                  : null;
            },
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'Difficulty: ${levels[task.difficulty - 1]}',
          style: const TextStyle(
            color: ink,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        Slider(
          value: task.difficulty.toDouble(),
          min: 1,
          max: 3,
          divisions: 2,
          semanticFormatterCallback: (value) => levels[value.round() - 1],
          onChanged: (v) =>
              setState(() => task = task.copyWith(difficulty: v.round())),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('I need extra practice in this subject'),
          value: task.weak,
          onChanged: (v) => setState(() => task = task.copyWith(weak: v)),
        ),
      ],
    );
  }
}

class _EditorHeading extends StatelessWidget {
  const _EditorHeading(this.icon, this.label);
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      children: [
        Icon(icon, size: 21, color: violet),
        const SizedBox(width: 10),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 18,
                color: ink,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _EditorPair extends StatelessWidget {
  const _EditorPair({
    required this.first,
    required this.second,
    required this.minWidth,
    this.spacing = 16,
  });
  final Widget first, second;
  final double minWidth, spacing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      if (constraints.maxWidth < minWidth * scale) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            first,
            SizedBox(height: spacing),
            second,
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: first),
          SizedBox(width: spacing),
          Expanded(child: second),
        ],
      );
    },
  );
}
