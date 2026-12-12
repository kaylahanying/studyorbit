part of '../app.dart';

enum _VoicePhase { preparing, recording, finishing, cancelling }

bool get _nativeCapture =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

class CapturePage extends StatefulWidget {
  const CapturePage({
    super.key,
    required this.mode,
    required this.deletePhotos,
    required this.store,
    this.reviewDrafts = false,
    this.createRecorder,
  });
  final VoiceRecorder Function()? createRecorder;
  final int mode;
  final bool deletePhotos;
  final StudyController store;
  final bool reviewDrafts;
  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  late int mode = widget.mode;
  final input = TextEditingController();
  bool offline = false;
  bool clipActive = false;
  final transcript = TextEditingController();
  final clarificationAnswer = TextEditingController();
  List<String> questions = [];
  int draftPage = 0;
  static const draftsPerPage = 30;
  final captureScroll = ScrollController();
  final errorAnchor = GlobalKey();
  final questionsAnchor = GlobalKey();
  late final client = StudyAiClient(gateway: widget.store.gateway);
  final speech = const MethodChannel('si.studyorbit/offline_speech');
  bool busy = false;
  _VoicePhase? voicePhase;
  bool feedback = false, reviewed = false;
  String speechStatus = '', speechPreview = '';
  String? speechReview;
  String? speechErrorCode, error;
  Uint8List? photo;
  List<StudyTask>? drafts;
  String? capturedText, captureId;
  bool? capturedFeedback;

  @override
  void initState() {
    super.initState();
    if (widget.reviewDrafts) drafts = widget.store.drafts.toList();
    speech.setMethodCallHandler((call) async {
      if (!mounted ||
          voicePhase == null ||
          voicePhase == _VoicePhase.cancelling) {
        return;
      }
      if (call.method == 'listening' && voicePhase == _VoicePhase.preparing) {
        setState(() {
          voicePhase = _VoicePhase.recording;
          speechStatus = 'Listening. Speak now, then tap Stop recording.';
          if (call.arguments case int limit) {
            speechStatus += ' Recording stops after $limit seconds.';
          }
        });
      } else if (call.method == 'processing') {
        setState(() {
          voicePhase = _VoicePhase.finishing;
          speechStatus = 'Transcribing on this device…';
        });
      } else if (call.method == 'partialResult' && call.arguments is String) {
        setState(() => speechPreview = call.arguments as String);
      }
    });
  }

  void _showNotice(GlobalKey anchor) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final notice = anchor.currentContext;
      if (notice != null) Scrollable.ensureVisible(notice, alignment: 0.3);
    });
  }

  void fail(String message) {
    if (!mounted) return;
    setState(() => error = message);
    _showNotice(errorAnchor);
  }

  void _askForDetails(String text, List<String> prompts) {
    if (!mounted) return;
    setState(() {
      input.text = text;
      clarificationAnswer.clear();
      questions = prompts;
    });
    _showNotice(questionsAnchor);
  }

  Future<void> _cancelSpeech() async {
    try {
      await speech.invokeMethod<void>('cancel');
    } catch (_) {
      // Native capture may already have released its resources.
    }
  }

  @override
  void dispose() {
    captureScroll.dispose();
    speech.setMethodCallHandler(null);
    if (voicePhase != null) unawaited(_cancelSpeech());
    client.close();
    input.dispose();
    clarificationAnswer.dispose();
    transcript.dispose();
    super.dispose();
  }

  Future<void> scan(ImageSource source) async {
    if (busy) return;
    if (!_nativeCapture) {
      fail(
        'Photo scanning requires an Android or iOS phone. Use text input on this platform.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    TextRecognizer? recognizer;
    String? path;
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        maxWidth: 2400,
        imageQuality: 90,
        requestFullMetadata: false,
      );
      if (picked == null) return;
      path = picked.path;
      await retainLocalPhoto(path);
      final bytes = await picked.readAsBytes();
      recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final result = await recognizer.processImage(
        InputImage.fromFilePath(path),
      );
      if (!mounted) return;
      setState(() {
        photo = bytes;
        input.text = result.text;
      });
      if (result.text.trim().isEmpty) {
        fail('No text found. Try another photo or type your tasks.');
      }
    } catch (_) {
      fail(
        'Unable to scan this photo. Check camera permissions and on-device models, or use text input.',
      );
    } finally {
      await recognizer?.close();
      if (widget.deletePhotos && path != null) {
        try {
          await deleteLocalPhoto(path);
        } catch (_) {
          fail(
            'Unable to delete the temporary photo. Use Delete retained photo copies in My space.',
          );
        }
      }
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> dictate() async {
    if (voicePhase == _VoicePhase.preparing) {
      setState(() {
        voicePhase = _VoicePhase.cancelling;
        speechStatus = 'Cancelling voice setup…';
      });
      await _cancelSpeech();
      return;
    }
    if (voicePhase != null) {
      if (voicePhase != _VoicePhase.recording) return;
      setState(() {
        voicePhase = _VoicePhase.finishing;
        speechStatus = 'Finishing transcription…';
      });
      try {
        await speech.invokeMethod<void>('stop');
      } on PlatformException catch (e) {
        fail(e.message ?? 'Unable to stop recording. Please try again.');
        await _cancelSpeech();
      } catch (_) {
        fail('Unable to stop recording. Please try again.');
        await _cancelSpeech();
      }
      return;
    }
    if (busy || speechReview != null) return;
    setState(() {
      busy = true;
      voicePhase = _VoicePhase.preparing;
      speechPreview = '';
      speechStatus =
          'Preparing voice input. Allow microphone and speech access if asked.';
      speechErrorCode = null;
      error = null;
    });
    try {
      final result = await speech
          .invokeMethod<Object?>('recognize', {'locale': 'en-US'})
          .timeout(const Duration(seconds: 75));
      if (mounted && voicePhase != _VoicePhase.cancelling) {
        _reviewSpeechResult(result);
      }
    } on PlatformException catch (e) {
      if (mounted && voicePhase != _VoicePhase.cancelling) {
        setState(() => speechErrorCode = e.code);
        fail(
          e.message ?? 'On-device speech recognition is unavailable. Use text input instead.',
        );
        _reviewSpeechPreview();
      }
    } on MissingPluginException {
      if (voicePhase != _VoicePhase.cancelling) {
        fail(
          'Voice input is not connected in this app version. Install the latest app build.',
        );
      }
    } on TimeoutException {
      unawaited(_cancelSpeech());
      if (mounted && voicePhase != _VoicePhase.cancelling) {
        fail(
          'Voice input timed out. Check microphone permissions and try again.',
        );
        _reviewSpeechPreview();
      }
    } catch (_) {
      if (mounted && voicePhase != _VoicePhase.cancelling) {
        fail(
          'On-device speech recognition is unavailable. Use text input instead.',
        );
        _reviewSpeechPreview();
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          voicePhase = null;
          speechStatus = '';
          speechPreview = '';
        });
      }
    }
  }

  void _reviewSpeechResult(Object? result) {
    if (result
        case final Map<Object?, Object?> packet &&
            {
              'text': String text,
              'quality': String quality,
              'end': String end,
            }) {
      final reason = switch (end) {
        'limit' => 'Recording reached the time limit.',
        'interrupted' => 'Recording was interrupted.',
        'engine' => 'The recognizer ended the recording.',
        _ => '',
      };
      final review = quality == 'final'
          ? 'The recognizer finalized this transcript. Check and edit it before adding it to your study text.'
          : 'This is an incomplete transcript and may be missing words. Check and edit it before adding it.';
      if (text.trim().isNotEmpty) {
        _showSpeechReview(
          text,
          [reason, review].where((line) => line.isNotEmpty).join(' '),
        );
      } else {
        final message = packet['message'];
        fail(
          [
            reason,
            if (message is String) message else 'No speech was recognized.',
          ].where((line) => line.isNotEmpty).join(' '),
        );
      }
    } else if (result is String && result.trim().isNotEmpty) {
      // Android's string result can come from either a final result or an error fallback.
      _showSpeechReview(
        result,
        'The recognizer did not report whether the transcript is complete. Check and edit it before adding it.',
      );
    } else if (!_reviewSpeechPreview() && error == null) {
      fail(
        'No speech was recognized. Tap Start voice input and speak clearly.',
      );
    }
  }

  bool _reviewSpeechPreview() {
    if (speechPreview.trim().isEmpty) return false;
    _showSpeechReview(
      speechPreview,
      'Recognition did not finalize. This is an incomplete transcript. Check and edit it before adding it.',
    );
    return true;
  }

  void _showSpeechReview(String text, String message) {
    setState(() {
      transcript.text = text.trim();
      speechReview = message;
    });
  }

  void _resolveSpeechReview({required bool add}) {
    final text = transcript.text.trim();
    if (add && text.isEmpty) return;
    setState(() {
      if (add) {
        final existing = input.text;
        input.text = existing.isEmpty || existing.endsWith('\n')
            ? '$existing$text'
            : '$existing\n$text';
      }
      transcript.clear();
      speechReview = null;
      if (add && !offline) mode = 0;
      error = null;
    });
  }

  Future<String> saveSource(String text) async {
    if (capturedText != text || capturedFeedback != feedback) {
      captureId = const Uuid().v4();
      capturedText = text;
      capturedFeedback = feedback;
    }
    if (widget.store.evidence.any((source) => source.id == captureId)) {
      return captureId!;
    }
    await widget.store.saveEvidence(
      TextEvidence(
        id: captureId!,
        text: text,
        createdAt: DateTime.now(),
        feedback: feedback,
      ),
    );
    return captureId!;
  }

  Future<void> createDrafts({bool basic = false}) async {
    if (busy || speechReview != null) return;
    final answer = clarificationAnswer.text.trim();
    final text = [
      input.text.trim(),
      if (answer.isNotEmpty) 'Clarification: $answer',
    ].join('\n');
    if (text.isEmpty) {
      fail('Enter your study tasks first.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
      speechErrorCode = null;
    });
    try {
      final id = await saveSource(text);
      if (feedback) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Feedback saved locally. It can inform a future approved AI plan; no assignments were created.',
              ),
            ),
          );
        }
        return;
      }
      final snapshot = widget.store.snapshot;
      List<StudyTask> result;
      if (basic) {
        final parsed = parseBasicInput(text, DateTime.now());
        if (parsed.questions.isNotEmpty) {
          _askForDetails(text, parsed.questions);
          return;
        }
        result = parsed.drafts
            .map((task) => task.copyWith(sourceCaptureId: id))
            .toList();
      } else {
        if (!mounted ||
            !await approveAiRequest(
              context,
              widget.store.gateway,
              snapshot,
              operation: 'task extraction',
              text: text,
            )) {
          return;
        }
        result = await client.extractTasks(
          text: text,
          captureId: id,
          now: DateTime.now(),
          context: snapshot,
          consent: true,
        );
      }
      await widget.store.saveDrafts(result);
      if (!mounted) return;
      setState(() {
        drafts = result;
        reviewed = false;
        draftPage = 0;
        input.text = text;
        clarificationAnswer.clear();
        questions = [];
      });
      if (captureScroll.hasClients) captureScroll.jumpTo(0);
    } on ClarificationRequired catch (e) {
      _askForDetails(text, e.questions);
    } catch (e) {
      fail(
        'Unable to create drafts. Your input is still here; saved source text stays local. $e',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> editDraft(int index) async {
    if (busy) return;
    final edited = await showModalBottomSheet<StudyTask>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TaskEditor(task: drafts![index]),
    );
    if (edited == null || !mounted) return;
    setState(() => busy = true);
    try {
      await widget.store.saveDrafts([edited]);
      if (mounted) {
        setState(() {
          drafts = [...drafts!]..[index] = edited;
          reviewed = false;
        });
      }
    } catch (e) {
      fail('Unable to save draft. $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> discard(StudyTask task) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.store.discardDraft(task.id);
      if (mounted) {
        setState(() {
          drafts = drafts!.where((t) => t.id != task.id).toList();
          reviewed = false;
          draftPage = math.min(
            draftPage,
            math.max(0, (drafts!.length - 1) ~/ draftsPerPage),
          );
        });
      }
    } catch (e) {
      fail('Unable to remove draft. $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> confirmDrafts() async {
    if (busy || !reviewed || drafts == null || drafts!.isEmpty) return;
    setState(() => busy = true);
    try {
      await widget.store.add(drafts!);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      fail('Unable to confirm tasks. Drafts remain saved for retry. $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void editOriginalText() {
    if (input.text.isEmpty) {
      final sourceIds = drafts!.map((task) => task.sourceCaptureId).toSet();
      input.text = widget.store.evidence
          .where((source) => sourceIds.contains(source.id))
          .map((source) => source.text)
          .join('\n\n');
    }
    setState(() {
      drafts = null;
      reviewed = false;
    });
    captureScroll.jumpTo(0);
  }

  static const _noteStyle = TextStyle(fontSize: 14, height: 1.4, color: muted);

  Widget _note(IconData icon, String text, {Color color = muted}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 19, color: color),
      const SizedBox(width: 8),
      Expanded(
        child: Text(text, style: _noteStyle.copyWith(color: color)),
      ),
    ],
  );

  Widget _errorNotice() {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      key: errorAnchor,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: _note(
          Icons.error_outline_rounded,
          error!,
          color: colors.onErrorContainer,
        ),
      ),
    );
  }

  Widget _modeSelector() => LayoutBuilder(
    builder: (context, constraints) {
      final showIcons =
          constraints.maxWidth >=
          MediaQuery.textScalerOf(context).scale(14) * 23;
      return SegmentedButton<int>(
        expandedInsets: EdgeInsets.zero,
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          foregroundColor: muted,
          selectedForegroundColor: violet,
          selectedBackgroundColor: lavender,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          side: const BorderSide(color: rule),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        segments: [
          ButtonSegment(
            value: 2,
            icon: showIcons ? const Icon(Icons.mic_rounded) : null,
            label: const Text('Voice'),
          ),
          ButtonSegment(
            value: 0,
            icon: showIcons ? const Icon(Icons.edit_note_rounded) : null,
            label: const Text('Text'),
          ),
          ButtonSegment(
            value: 1,
            icon: showIcons ? const Icon(Icons.camera_alt_outlined) : null,
            label: const Text('Photo'),
          ),
        ],
        selected: {mode},
        onSelectionChanged: busy || clipActive
            ? null
            : (selection) => setState(() => mode = selection.first),
      );
    },
  );

  Widget _photoInput() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonalIcon(
            onPressed: busy ? null : () => scan(ImageSource.camera),
            icon: const Icon(Icons.camera_alt_outlined),
            label: const Text('Take a photo'),
          ),
          OutlinedButton.icon(
            onPressed: busy ? null : () => scan(ImageSource.gallery),
            icon: const Icon(Icons.photo_outlined),
            label: const Text('Choose from library'),
          ),
        ],
      ),
      const SizedBox(height: 8),
      const Text(
        'Photos are scanned on this device and never uploaded. Scanning replaces the text below. Check it before creating drafts.',
        style: _noteStyle,
      ),
    ],
  );

  Widget _voiceInput() {
    final idle = !busy && !clipActive && speechReview == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (speechReview == null) ...[
          if (_nativeCapture)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                for (final local in [false, true])
                  ChoiceChip(
                    label: Text(local ? 'On device' : 'AI transcription'),
                    selected: offline == local,
                    onSelected: !idle
                        ? null
                        : (_) => setState(() {
                            offline = local;
                            error = null;
                            speechErrorCode = null;
                          }),
                  ),
              ],
            ),
          if (!offline)
            _ModelVoice(
              gateway: widget.store.gateway,
              createRecorder: widget.createRecorder,
              onActive: (value) => setState(() {
                clipActive = value;
                if (value) error = null;
              }),
              onTranscript: (text) => _showSpeechReview(
                text,
                'Check names, dates and times before adding this transcript.',
              ),
            )
          else
            _RecordCircle(
              recording: voicePhase == _VoicePhase.recording,
              label: switch (voicePhase) {
                _VoicePhase.preparing => 'Cancel voice setup',
                _VoicePhase.recording => 'Stop recording',
                _VoicePhase.finishing => 'Finishing…',
                _VoicePhase.cancelling => 'Cancelling…',
                null => 'Start voice input',
              },
              onTap: switch (voicePhase) {
                _VoicePhase.finishing || _VoicePhase.cancelling => null,
                null when busy => null,
                _ => dictate,
              },
            ),
        ],
        if (voicePhase != null) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: _note(Icons.graphic_eq_rounded, speechStatus, color: ink),
          ),
          if (speechPreview.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              speechPreview,
              style: const TextStyle(fontSize: 17, height: 1.45, color: ink),
            ),
          ],
        ],
        if (error != null) _errorNotice(),
        if (speechErrorCode == 'permission_denied')
          TextButton(
            onPressed: () async {
              try {
                await speech.invokeMethod<void>('openSettings');
              } catch (_) {
                fail(
                  'Open your device Settings and allow Microphone and Speech Recognition for this app.',
                );
              }
            },
            child: const Text('Open Settings'),
          ),
        if (offline && speechReview == null)
          const Text(
            'English only. Audio stays on this device.',
            textAlign: TextAlign.center,
            style: _noteStyle,
          ),
      ],
    );
  }

  Widget _transcriptReview(String message) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        liveRegion: true,
        child: _note(Icons.fact_check_outlined, message, color: ink),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: transcript,
        minLines: 2,
        maxLines: 6,
        decoration: const InputDecoration(
          labelText: 'Review voice transcript',
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 12),
      ValueListenableBuilder(
        valueListenable: transcript,
        builder: (context, value, _) => FilledButton(
          onPressed: value.text.trim().isEmpty
              ? null
              : () => _resolveSpeechReview(add: true),
          child: const Text(
            'Add reviewed transcript',
            textAlign: TextAlign.center,
          ),
        ),
      ),
      TextButton(
        onPressed: () => _resolveSpeechReview(add: false),
        child: const Text('Discard transcript'),
      ),
    ],
  );

  Widget _clarification() => Column(
    key: questionsAnchor,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'A little more detail is needed',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: ink,
              ),
            ),
            for (final question in questions)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _note(
                  Icons.help_outline_rounded,
                  question,
                  color: violet,
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: clarificationAnswer,
        enabled: !busy,
        minLines: 2,
        maxLines: 6,
        decoration: const InputDecoration(
          labelText: 'Your clarification',
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 8),
      const Text(
        'Your answer is added to the original text when you retry.',
        style: _noteStyle,
      ),
    ],
  );

  Widget _composer() {
    final canSubmit = !busy && speechReview == null && !clipActive;
    final voiceOnly = mode == 2 && !offline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _modeSelector(),
                if (mode == 1) ...[const SizedBox(height: 16), _photoInput()],
                if (mode == 2) ...[const SizedBox(height: 16), _voiceInput()],
                if (speechReview case final message?) ...[
                  const Divider(height: 32, color: rule),
                  _transcriptReview(message),
                ],
                if (!voiceOnly) ...[
                  if (photo != null) ...[
                    const SizedBox(height: 16),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.memory(
                        photo!,
                        height: 160,
                        fit: BoxFit.contain,
                        semanticLabel: 'Scanned photo',
                      ),
                    ),
                    TextButton.icon(
                      onPressed: busy
                          ? null
                          : () => setState(() => photo = null),
                      icon: const Icon(Icons.close_rounded),
                      label: const Text('Remove photo preview'),
                    ),
                  ],
                  const SizedBox(height: 20),
                  TextField(
                    key: const ValueKey('study-text'),
                    controller: input,
                    enabled: !busy,
                    minLines:
                        mode == 0 && questions.isEmpty && speechReview == null
                        ? 5
                        : 3,
                    maxLines: 14,
                    style: const TextStyle(
                      color: ink,
                      fontSize: 16,
                      height: 1.5,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Study tasks / Recognized text',
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      alignLabelWithHint: true,
                      hintText: 'Math exercises due tomorrow, 30 minutes\nPhysics review, 45 minutes',
                      hintMaxLines: 5,
                    ),
                  ),
                  if (questions.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _clarification(),
                  ],
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: feedback,
                    title: const Text(
                      'This is marked work / feedback, not new assignments',
                      style: TextStyle(fontSize: 15, color: ink),
                    ),
                    subtitle: feedback
                        ? const Text(
                            'Save as learning evidence without creating tasks.',
                            style: _noteStyle,
                          )
                        : null,
                    onChanged: busy
                        ? null
                        : (value) => setState(() => feedback = value),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (voiceOnly && !clipActive && speechReview == null)
          TextButton.icon(
            onPressed: () => setState(() => mode = 0),
            icon: const Icon(Icons.keyboard_outlined),
            label: Text(
              input.text.isEmpty ? 'Type instead' : 'Return to my text',
            ),
          ),
        if (!voiceOnly) ...[
          if (error != null && mode != 2) _errorNotice(),
          const SizedBox(height: 16),
          if (!feedback) ...[
            _note(
              Icons.lock_outline_rounded,
              'Source text is saved on this device. AI extraction asks permission each time.',
            ),
            const SizedBox(height: 12),
          ],
          FilledButton.icon(
            onPressed: canSubmit ? () => createDrafts() : null,
            icon: Icon(
              feedback ? Icons.save_outlined : Icons.auto_awesome_outlined,
            ),
            label: Text(
              feedback ? 'Save feedback locally' : 'Extract tasks with AI',
              textAlign: TextAlign.center,
            ),
          ),
          if (!feedback) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: canSubmit ? () => createDrafts(basic: true) : null,
              child: const Text(
                'Create basic drafts locally',
                textAlign: TextAlign.center,
              ),
            ),
            const Text(
              'For basic drafts, enter one task per line. Check default time estimates. Unknown deadlines stay unset.',
              style: _noteStyle,
              textAlign: TextAlign.center,
            ),
          ],
          const Divider(height: 32, color: rule),
          TextButton.icon(
            onPressed: busy
                ? null
                : () async {
                    await manageSavedSources(context, widget.store);
                    if (mounted) setState(() {});
                  },
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('Manage saved sources'),
          ),
        ],
      ],
    );
  }

  Widget draftCard(int index) {
    final task = drafts![index];
    final target = task.editTargetId.isEmpty
        ? null
        : widget.store.tasks
              .where((t) => t.id == task.editTargetId)
              .firstOrNull;
    final source = widget.store.evidence
        .where((e) => e.id == task.sourceCaptureId)
        .firstOrNull;
    return Card(
      key: ValueKey(task.id),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: busy ? null : () => editDraft(index),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${index + 1}. ${task.subject} · ${kindName(task.kind)}',
                          style: const TextStyle(
                            color: violet,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Edit draft',
                        color: violet,
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        onPressed: busy ? null : () => editDraft(index),
                      ),
                      IconButton(
                        tooltip: 'Remove draft',
                        color: muted,
                        icon: const Icon(Icons.close_rounded, size: 21),
                        onPressed: busy ? null : () => discard(task),
                      ),
                    ],
                  ),
                  Text(
                    task.title,
                    style: const TextStyle(
                      color: ink,
                      fontSize: 19,
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (task.suggested) ...[
                    const SizedBox(height: 8),
                    _note(
                      Icons.auto_awesome_outlined,
                      'AI suggestion · not an assignment',
                      color: violet,
                    ),
                  ],
                  const SizedBox(height: 12),
                  _note(
                    Icons.calendar_today_outlined,
                    _studyScheduleLabel(task),
                    color: ink,
                  ),
                  if (task.kind != TaskKind.exam) ...[
                    const SizedBox(height: 6),
                    _note(Icons.flag_outlined, deadlineLabel(task)),
                    const SizedBox(height: 6),
                    _note(
                      Icons.schedule_rounded,
                      '${task.minutes} min estimate · ${task.remaining} min remaining',
                    ),
                  ],
                  if (task.editTargetId.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _note(
                      Icons.edit_calendar_outlined,
                      'Update existing: ${target?.title ?? task.editTargetId}\nPreviously: ${target == null ? 'Target unavailable' : _studyScheduleLabel(target)}',
                      color: violet,
                    ),
                  ],
                  if (task.reason.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(task.reason, style: _noteStyle),
                  ],
                  if (task.steps.isNotEmpty) ...[
                    const Divider(height: 24, color: rule),
                    Text(
                      task.steps.join('\n'),
                      style: const TextStyle(
                        color: ink,
                        fontSize: 15,
                        height: 1.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (task.sourceQuote.isNotEmpty || source != null) ...[
            const Divider(height: 1, color: rule),
            ExpansionTile(
              shape: const Border(),
              collapsedShape: const Border(),
              title: const Text(
                'Review source text',
                style: TextStyle(
                  color: violet,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(
                  'Quoted requirement:\n${task.sourceQuote}\n\nSaved source:\n${source?.text ?? 'No source record available'}',
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  void _goToDraftPage(int page) {
    setState(() => draftPage = page);
    captureScroll.jumpTo(0);
  }

  Widget _review(List<StudyTask> items) {
    final start = draftPage * draftsPerPage;
    final end = math.min(items.length, start + draftsPerPage);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No tasks to confirm. Saved evidence remains available to future approved plans.',
              style: _noteStyle,
            ),
          )
        else ...[
          _note(
            Icons.save_outlined,
            'Saved locally, not scheduled. Tap a draft to edit its subject, dates, time or steps.',
          ),
          const SizedBox(height: 16),
          for (var i = start; i < end; i++) ...[
            draftCard(i),
            const SizedBox(height: 12),
          ],
          if (items.length > draftsPerPage) ...[
            Text(
              '${start + 1}–$end of ${items.length} drafts',
              textAlign: TextAlign.center,
              style: _noteStyle,
            ),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              children: [
                TextButton(
                  onPressed: busy || start == 0
                      ? null
                      : () => _goToDraftPage(draftPage - 1),
                  child: const Text('Previous drafts'),
                ),
                TextButton(
                  onPressed: busy || end == items.length
                      ? null
                      : () => _goToDraftPage(draftPage + 1),
                  child: const Text('Next drafts'),
                ),
              ],
            ),
          ],
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: reviewed,
            title: const Text(
              'I checked the source, deadlines and time estimates',
              style: TextStyle(
                color: ink,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: const Text(
              'Including study dates, time windows, exam events and any changes to existing tasks. Confirm applies every draft.',
              style: _noteStyle,
            ),
            onChanged: busy
                ? null
                : (value) => setState(() => reviewed = value ?? false),
          ),
          const SizedBox(height: 12),
        ],
        if (error != null) _errorNotice(),
        if (items.isNotEmpty)
          FilledButton.icon(
            onPressed: busy || !reviewed ? null : confirmDrafts,
            icon: const Icon(Icons.check_rounded),
            label: Text(
              'Confirm and add ${items.length} ${items.length == 1 ? 'task' : 'tasks'}',
              textAlign: TextAlign.center,
            ),
          ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: busy ? null : editOriginalText,
          icon: const Icon(Icons.edit_note_rounded),
          label: const Text('Edit original text'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        drafts != null
            ? 'Review your task drafts'
            : mode == 2
            ? 'Voice input'
            : 'Add your study tasks',
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(3),
        child: busy
            ? const LinearProgressIndicator(minHeight: 3)
            : const SizedBox(height: 3),
      ),
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        controller: captureScroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: drafts == null ? _composer() : _review(drafts!),
          ),
        ),
      ),
    ),
  );
}
