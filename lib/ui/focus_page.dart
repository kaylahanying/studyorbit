part of '../app.dart';

class FocusPage extends StatefulWidget {
  const FocusPage({
    super.key,
    required this.task,
    required this.store,
    this.minutes,
    this.now,
  });
  final StudyTask task;
  final StudyController store;
  final int? minutes;
  final DateTime Function()? now;
  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> with WidgetsBindingObserver {
  Timer? timer;
  DateTime? started, segmentStarted;
  int accumulated = 0, recorded = 0;
  bool running = false, breakMode = false, leaving = false;
  Future<bool>? saveInFlight;
  String? saveError;
  StudyFocusRecord? pending;
  final checked = <int>{};
  late final int targetSeconds =
      math.min(widget.minutes ?? 25, math.max(1, widget.task.remaining)) * 60;
  DateTime clock() => widget.now?.call() ?? DateTime.now();
  bool get saving => saveInFlight != null || leaving;
  int get elapsed =>
      accumulated +
      (running && started != null
          ? math.max(0, clock().difference(started!).inSeconds)
          : 0);
  int get target => breakMode ? 5 * 60 : targetSeconds;
  int get left => (target - elapsed).clamp(0, target);
  // Only the dial needs a new frame each second. The clock remains authoritative.
  late final countdown = ValueNotifier<int>(target);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.task.kind == TaskKind.exam) return;
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !running) return;
      countdown.value = left;
      if (countdown.value > 0) return;
      pause();
      unawaited(persist());
      unawaited(SystemSound.play(SystemSoundType.alert));
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          icon: Icon(
            breakMode ? Icons.menu_book_rounded : Icons.local_cafe_outlined,
            color: breakMode ? violet : teal,
          ),
          title: Text(breakMode ? 'Break finished' : 'Focus session finished'),
          content: Text(
            breakMode ? 'Return to your study plan when you are ready.' : 'Look away, drink some water, and take a five-minute break. Your task is not automatically marked complete.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Got it'),
            ),
          ],
        ),
      );
    });
  }

  void pause() {
    if (!running) return;
    accumulated = elapsed;
    running = false;
    started = null;
    countdown.value = left;
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      pause();
      unawaited(persist());
    }
  }

  Future<bool> persist() {
    final active = saveInFlight;
    if (active != null) return active;
    if (breakMode || elapsed <= recorded) return Future.value(true);
    final end = clock();
    pending ??= StudyFocusRecord(
      id: const Uuid().v4(),
      taskId: widget.task.id,
      taskTitle: widget.task.title,
      subject: widget.task.subject,
      startedAt:
          segmentStarted ?? end.subtract(Duration(seconds: elapsed - recorded)),
      endedAt: end,
      focusedSeconds: elapsed - recorded,
    );
    final operation = Future<bool>.microtask(savePending);
    saveInFlight = operation;
    if (mounted) setState(() {});
    return operation;
  }

  Future<bool> savePending() async {
    final record = pending!;
    try {
      await widget.store.recordFocus(
        recordId: record.id,
        taskId: record.taskId,
        seconds: record.focusedSeconds,
        startedAt: record.startedAt,
        endedAt: record.endedAt,
      );
      recorded += record.focusedSeconds;
      pending = null;
      segmentStarted = null;
      saveError = null;
      return true;
    } catch (e) {
      saveError = 'Unable to save your study record. Retry before leaving. $e';
      return false;
    } finally {
      saveInFlight = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> leave({bool complete = false}) async {
    if (leaving) return;
    setState(() => leaving = true);
    pause();
    try {
      if (!await persist()) return;
      if (complete) {
        final latest = widget.store.tasks
            .where((t) => t.id == widget.task.id)
            .firstOrNull;
        if (latest != null && !latest.done) await widget.store.toggle(latest);
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => saveError = 'Unable to save. Please retry. $e');
      }
    } finally {
      if (mounted) setState(() => leaving = false);
    }
  }

  Future<void> switchMode() async {
    if (saving) return;
    pause();
    if (!await persist() || !mounted) return;
    setState(() {
      breakMode = !breakMode;
      accumulated = 0;
      recorded = 0;
      segmentStarted = null;
      countdown.value = target;
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    countdown.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void toggleTimer() {
    if (running) {
      pause();
      unawaited(persist());
    } else {
      setState(() {
        running = true;
        started = clock();
        segmentStarted ??= started;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    if (task.kind == TaskKind.exam) {
      return Scaffold(
        appBar: AppBar(title: const Text('Exam event')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  const Icon(Icons.event_outlined, size: 40, color: violet),
                  const SizedBox(height: 16),
                  taskHeading(),
                  const SizedBox(height: 16),
                  Text(_studyScheduleLabel(task), textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  const Text(
                    'Exam events do not record study time.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !leaving) unawaited(leave());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Save and go back',
            onPressed: leaving ? null : leave,
            icon: const Icon(Icons.arrow_back),
          ),
          title: const Text('Focus mode'),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 880),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide =
                        constraints.maxWidth >= 720 &&
                        MediaQuery.textScalerOf(context).scale(16) <= 24;
                    if (wide) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: timerPanel()),
                          const SizedBox(width: 40),
                          Expanded(child: sessionNotes(showTitle: true)),
                        ],
                      );
                    }
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          children: [
                            taskHeading(),
                            const SizedBox(height: 20),
                            timerPanel(),
                            const SizedBox(height: 24),
                            sessionNotes(showTitle: false),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget taskHeading({bool centered = true}) {
    final task = widget.task;
    final align = centered ? TextAlign.center : TextAlign.start;
    return Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Text(
          task.title,
          textAlign: align,
          style: const TextStyle(
            color: ink,
            fontSize: 26,
            height: 1.2,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '${task.subject} · ${kindName(task.kind)}',
          textAlign: align,
          style: const TextStyle(color: muted, fontSize: 15),
        ),
      ],
    );
  }

  Widget timerPanel() {
    final color = breakMode ? teal : violet;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 336),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 304),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<int>(
                      valueListenable: countdown,
                      builder: (context, seconds, _) {
                        final mins = seconds ~/ 60, secs = seconds % 60;
                        final status = seconds == 0
                            ? 'Finished'
                            : !running && seconds < target
                            ? 'Paused'
                            : breakMode
                            ? 'Break time'
                            : running
                            ? 'Focusing'
                            : 'Ready';
                        return CustomPaint(
                          painter: _FocusTrack(seconds / target, breakMode),
                          child: Center(
                            child: FractionallySizedBox(
                              widthFactor: .7,
                              heightFactor: .65,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      breakMode
                                          ? Icons.local_cafe_outlined
                                          : Icons.timer_outlined,
                                      size: 28,
                                      color: color,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}',
                                      semanticsLabel:
                                          '$mins minutes, $secs seconds remaining',
                                      style: const TextStyle(
                                        fontSize: 68,
                                        height: 1.08,
                                        fontWeight: FontWeight.w700,
                                        color: ink,
                                        letterSpacing: -2,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      status,
                                      style: TextStyle(
                                        color: color,
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: color,
                minimumSize: const Size(0, 54),
              ),
              onPressed: saving || left == 0 || saveError != null
                  ? null
                  : toggleTimer,
              icon: Icon(
                running ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 24,
              ),
              label: Text(running ? 'Pause' : 'Start'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: breakMode ? violet : teal,
                backgroundColor: breakMode ? lavender : mint,
                side: BorderSide.none,
                minimumSize: const Size(0, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: saving ? null : switchMode,
              icon: Icon(
                breakMode ? Icons.menu_book_rounded : Icons.local_cafe_outlined,
                size: 20,
              ),
              label: Text(
                breakMode ? 'Back to studying' : 'Take a 5-minute break',
                textAlign: TextAlign.center,
              ),
            ),
            if (saveInFlight != null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (saveError != null) ...[
              const SizedBox(height: 16),
              Semantics(
                liveRegion: true,
                child: Text(
                  saveError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
              TextButton(
                onPressed: saving ? null : persist,
                child: const Text('Retry saving focus'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget sessionNotes({required bool showTitle}) {
    final steps = widget.task.steps;
    final complete = TextButton.icon(
      onPressed: saving || widget.task.done
          ? null
          : () => leave(complete: true),
      icon: const Icon(Icons.check_circle_outline),
      label: const Text('Mark task complete', textAlign: TextAlign.center),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!showTitle && steps.isEmpty)
          complete
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showTitle) ...[
                    taskHeading(centered: false),
                    const SizedBox(height: 16),
                    const Divider(height: 1, color: rule),
                    const SizedBox(height: 16),
                  ],
                  if (steps.isNotEmpty) ...[
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Session checklist',
                            style: TextStyle(
                              color: ink,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${checked.length}/${steps.length}',
                          semanticsLabel:
                              '${checked.length} of ${steps.length} steps checked',
                          style: const TextStyle(
                            color: violet,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < steps.length; i++)
                      CheckboxListTile(
                        value: checked.contains(i),
                        onChanged: (v) => setState(() {
                          v == true ? checked.add(i) : checked.remove(i);
                        }),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(
                          steps[i],
                          style: TextStyle(
                            fontSize: 16,
                            color: checked.contains(i) ? muted : ink,
                            decoration: checked.contains(i)
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                    const Divider(height: 16, color: rule),
                  ],
                  complete,
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        const Text(
          'Sessions pause when you leave the app. Only actual unpaused time is recorded. Reminders work while this screen is open.',
          style: TextStyle(fontSize: 13, height: 1.5, color: muted),
        ),
      ],
    );
  }
}

class _FocusTrack extends CustomPainter {
  const _FocusTrack(this.remaining, this.breakMode);
  final double remaining;
  final bool breakMode;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * .455;
    final accent = breakMode ? teal : violet;
    final track = breakMode ? mint : lavender;
    final brush = Paint()..color = Colors.white;
    canvas.drawCircle(center, radius, brush);
    brush
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * .072
      ..color = track;
    canvas.drawCircle(center, radius, brush);

    const top = -math.pi / 2;
    final sweep = 2 * math.pi * remaining;
    brush
      ..color = accent
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      top,
      sweep,
      false,
      brush,
    );

    canvas.save();
    canvas.translate(center.dx, center.dy);
    final outer = Offset(0, -radius * .89);
    final hour = Offset(0, -radius * .83);
    final minute = Offset(0, -radius * .86);
    for (var i = 0; i < 60; i++) {
      final major = i % 5 == 0;
      brush
        ..color = major ? accent : rule
        ..strokeWidth = major ? 2.5 : 1.5;
      canvas.drawLine(outer, major ? hour : minute, brush);
      canvas.rotate(math.pi / 30);
    }
    canvas.restore();

    final marker = center + Offset.fromDirection(top + sweep, radius);
    brush
      ..style = PaintingStyle.fill
      ..color = accent;
    canvas.drawCircle(marker, radius * .09, brush);
    canvas.drawCircle(marker, radius * .047, brush..color = Colors.white);
  }

  @override
  bool shouldRepaint(_FocusTrack oldDelegate) =>
      remaining != oldDelegate.remaining || breakMode != oldDelegate.breakMode;
}
