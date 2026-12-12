part of '../app.dart';

class _RecordCircle extends StatelessWidget {
  const _RecordCircle({
    required this.recording,
    required this.label,
    required this.onTap,
    this.progress,
  });
  final bool recording;
  final String label;
  final VoidCallback? onTap;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final color = recording ? Theme.of(context).colorScheme.error : violet;
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 216,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color.withValues(alpha: .055),
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 190,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color.withValues(alpha: .10),
                      ),
                    ),
                  ),
                  if (progress != null)
                    SizedBox.square(
                      dimension: 188,
                      child: CircularProgressIndicator(
                        strokeWidth: 4,
                        value: progress,
                        color: color,
                        strokeCap: StrokeCap.round,
                      ),
                    ),
                  SizedBox.square(
                    dimension: 164,
                    child: IconButton.filled(
                      key: const ValueKey('voice-circle'),
                      onPressed: onTap,
                      tooltip: label,
                      style: IconButton.styleFrom(
                        shape: const CircleBorder(),
                        backgroundColor: color,
                        foregroundColor: Colors.white,
                      ),
                      icon: Icon(
                        recording ? Icons.stop_rounded : Icons.mic_rounded,
                        size: 78,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ExcludeSemantics(
              child: TextButton(
                onPressed: onTap,
                child: Text(
                  label,
                  style: _sectionStyle.copyWith(color: color),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _ClipPhase { idle, preparing, recording, stopping, review, uploading }

class _ModelVoice extends StatefulWidget {
  const _ModelVoice({
    required this.gateway,
    required this.onActive,
    required this.onTranscript,
    this.createRecorder,
  });
  final HostedAiGateway gateway;
  final ValueChanged<bool> onActive;
  final ValueChanged<String> onTranscript;
  final VoiceRecorder Function()? createRecorder;
  @override
  State<_ModelVoice> createState() => _ModelVoiceState();
}

class _ModelVoiceState extends State<_ModelVoice> with WidgetsBindingObserver {
  VoiceRecorder? _recorder;
  _ClipPhase _phase = _ClipPhase.idle;
  Uint8List? _clip;
  Timer? _timer;
  final _elapsed = Stopwatch();
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _clip = null;
    final recorder = _recorder;
    if (recorder != null) unawaited(_disposeRecorder(recorder));
    super.dispose();
  }

  Future<void> _disposeRecorder(VoiceRecorder recorder) async {
    try {
      await recorder.dispose();
    } on VoiceRecorderException catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_interrupt());
    }
  }

  void _reset([String? error]) {
    if (!mounted) return;
    _timer?.cancel();
    _elapsed.stop();
    setState(() {
      _clip = null;
      _phase = _ClipPhase.idle;
      _error = error;
    });
    widget.onActive(false);
  }

  Future<void> _interrupt() async {
    if (!mounted ||
        (_phase != _ClipPhase.preparing && _phase != _ClipPhase.recording)) {
      return;
    }
    _timer?.cancel();
    setState(() => _phase = _ClipPhase.stopping);
    try {
      await _recorder!.cancel();
      _reset('Recording interrupted. Tap the microphone to try again.');
    } on VoiceRecorderException catch (e) {
      _reset(e.message);
    }
  }

  Future<void> _start() async {
    if (_phase != _ClipPhase.idle) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _phase = _ClipPhase.preparing;
      _error = null;
    });
    widget.onActive(true);
    try {
      final recorder = _recorder ??=
          widget.createRecorder?.call() ?? VoiceRecorder();
      await recorder.start(onLimit: _stop, onError: _interrupt);
      if (!mounted || _phase != _ClipPhase.preparing) return;
      _elapsed
        ..reset()
        ..start();
      setState(() => _phase = _ClipPhase.recording);
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } on VoiceRecorderException catch (e) {
      if (_phase == _ClipPhase.preparing) _reset(e.toString());
    }
  }

  Future<void> _stop() async {
    if (!mounted || _phase != _ClipPhase.recording) return;
    _timer?.cancel();
    _elapsed.stop();
    setState(() => _phase = _ClipPhase.stopping);
    try {
      final clip = await _recorder!.stop();
      if (!mounted) return;
      setState(() {
        _clip = clip;
        _phase = _ClipPhase.review;
      });
    } on VoiceRecorderException catch (e) {
      _reset(e.toString());
    }
  }

  Future<void> _send() async {
    if (_phase != _ClipPhase.review) return;
    setState(() {
      _phase = _ClipPhase.uploading;
      _error = null;
    });
    try {
      final text = await widget.gateway.transcribe(_clip!, consent: true);
      if (!mounted) return;
      _reset();
      widget.onTranscript(text);
    } on HostedAiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _phase = _ClipPhase.review;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final recording = _phase == _ClipPhase.recording;
    final sending = _phase == _ClipPhase.uploading;
    final clip = _clip;
    final seconds = _elapsed.elapsed.inSeconds.clamp(0, 30);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (clip == null) ...[
          const SizedBox(height: 12),
          Text(
            recording ? 'Listening…' : 'What do you need to study?',
            textAlign: TextAlign.center,
            style: _sectionStyle,
          ),
          _RecordCircle(
            recording: recording,
            progress: recording ? seconds / 30 : null,
            label: switch (_phase) {
              _ClipPhase.preparing => 'Preparing microphone…',
              _ClipPhase.stopping => 'Finishing…',
              _ClipPhase.recording => 'Stop recording',
              _ => 'Tap to record',
            },
            onTap: recording
                ? _stop
                : _phase == _ClipPhase.idle
                ? _start
                : null,
          ),
          if (recording)
            Text(
              '0:${seconds.toString().padLeft(2, '0')} / 0:30',
              textAlign: TextAlign.center,
              style: _strong.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          else
            const Text(
              '“I have a biology exam in 30 days.\nHelp me plan my review.”',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, color: ink, height: 1.5),
            ),
          const SizedBox(height: 16),
          const Text(
            'Up to 30 seconds. Nothing is sent until you approve.',
            textAlign: TextAlign.center,
            style: _detail,
          ),
        ] else ...[
          const SizedBox(height: 28),
          const Icon(Icons.graphic_eq_rounded, color: violet, size: 52),
          const SizedBox(height: 12),
          Text(
            '${((clip.length - 44) / 32000).toStringAsFixed(1)} seconds recorded',
            style: _sectionStyle,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          const Text(
            'Send only this clip to Alibaba Cloud in Singapore for transcription?\\n'
            '${HostedAiGateway.speechModel} · ${HostedAiGateway.speechProvider}',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          const Text(
            'The study server doesn’t save the audio. You’ll review the text before sharing it with the planning model.',
            style: _detail,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          if (sending) const LinearProgressIndicator(),
          FilledButton.icon(
            onPressed: sending ? null : _send,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(sending ? 'Transcribing…' : 'Send this recording once'),
          ),
          TextButton(
            onPressed: sending ? null : () => _reset(),
            child: const Text('Discard recording'),
          ),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        const SizedBox(height: 20),
      ],
    );
  }
}
