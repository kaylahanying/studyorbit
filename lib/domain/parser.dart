import 'natural_time.dart';
import 'task.dart';

/// The explicit, offline basic parser is not an AI fallback. Questions leave
/// ambiguous input editable instead of inventing an assignment or a deadline.
class BasicParseResult {
  const BasicParseResult(this.drafts, this.questions);
  final List<StudyTask> drafts;
  final List<String> questions;
}

List<StudyTask> parseDrafts(String input, DateTime now) =>
    parseBasicInput(input, now).drafts;

BasicParseResult parseBasicInput(String input, DateTime now) {
  final drafts = <StudyTask>[];
  final questions = <String>[];
  final exam = RegExp(r'考试|考試|\b(?:exam|test|quiz)\b', caseSensitive: false);
  final review = RegExp(r'复习|複習|订正|訂正|\b(?:review|revise|revision|correct|corrections)\b', caseSensitive: false);
  final preview = RegExp(r'预习|預習|\b(?:preview|prepare|preparation|read ahead)\b', caseSensitive: false);
  final homework = RegExp(r'作业|作業|练习|練習|阅读|閱讀|\b(?:homework|assignment|essay|questions?|study|read|worksheet|practice|complete|finish)\b', caseSensitive: false);
  final linkedQuote = clarifiedStudyQuote(input);
  final sources = linkedQuote == null
      ? input.split(RegExp(r'[\n；;]+')) : [linkedQuote];
  for (final source in sources) {
    final line = source.trim();
    if (line.isEmpty) continue;
    if (RegExp(r'^Clarification:', caseSensitive: false).hasMatch(line)) {
      questions.add('Please give one review subject and its study time, or enter a separate complete task.');
      continue;
    }
    final lower = line.toLowerCase();
    final positiveExam = hasPositiveIntent(line, exam);
    final positiveReview = hasPositiveIntent(line, review);
    final positivePreview = hasPositiveIntent(line, preview);
    final positiveHomework = hasPositiveIntent(line, homework);
    final hasActionWord = [exam, review, preview, homework].any((p) => p.hasMatch(line));
    if (hasActionWord && !positiveExam && !positiveReview && !positivePreview && !positiveHomework) continue;
    // Completed/historical observations are evidence, not new assignments.
    if (RegExp(r'\b(?:already|finished|completed|last exam|had an? exam)\b|\b(?:exam|test|quiz)\s+(?:was|is over|has finished)\b|已经|已經|考完|做完|完成了|考试结束|考試結束', caseSensitive: false).hasMatch(line) &&
        !RegExp(r'\b(?:need|will|please|tomorrow|next|due)\b|需要|明天|后天|下周|下週', caseSensitive: false).hasMatch(line)) {
      continue;
    }
    if (RegExp(r'\b(?:move|reschedule|postpone|every|weekly|daily)\b|改到|改为|改為|移到|挪到|每周|每週|每天|每隔', caseSensitive: false).hasMatch(line)) {
      questions.add('The basic parser cannot safely edit or repeat an existing task. Use AI extraction or edit the task manually: $line');
      continue;
    }
    if (positiveExam && (positiveReview || positivePreview)) {
      questions.add('Please enter the exam and its preparation as separate lines, or use AI extraction: $line');
      continue;
    }
    var subject = 'Other';
    for (final entry in naturalSubjectAliases.entries) {
      if (entry.value.any((s) => RegExp(r'^[a-z ]+$').hasMatch(s)
          ? RegExp('\\b${RegExp.escape(s)}\\b').hasMatch(lower)
          : lower.contains(s))) {
        subject = entry.key;
        break;
      }
    }
    if (!hasActionWord && subject == 'Other') {
      questions.add('What assignment or study task would you like to add? $line');
      continue;
    }
    if (subject == 'Other' && RegExp(r'^(?:please\s+)?(?:review|revise|revision|复习|複習)[.!。！]?\s*$', caseSensitive: false).hasMatch(line)) {
      questions.add('What subject or material would you like to review?');
      continue;
    }
    final kind = positiveExam ? TaskKind.exam
        : positivePreview ? TaskKind.preview
        : positiveReview ? TaskKind.review : TaskKind.homework;
    final dates = naturalDates(line, now).where((m) => !isNegatedMention(line, m.start)).toList();
    if (positiveExam && dates.isNotEmpty &&
        dates.every((m) => m.date.isBefore(dayOnly(now)))) {
      continue;
    }
    final window = kind == TaskKind.exam ? null : naturalStudyWindow(line);
    final deadlines = dates.where((m) => RegExp(r'(?:\bdue(?:\s+on|\s+by)?|\bdeadline(?:\s+is)?|\bsubmit(?:\s+by)?|\bhand in(?:\s+by)?|截止(?:到)?|交(?:于|於)?|最晚)\s*$', caseSensitive: false)
        .hasMatch(line.substring(0, m.start))).toList();
    final studyDates = dates.where((m) => RegExp(r'(?:\b(?:study|work|review|revise|practice|read)(?:\s+on)?|安排(?:在)?|复习|複習|学习|學習|做作业|做作業)\s*$', caseSensitive: false)
        .hasMatch(line.substring(0, m.start))).toList();
    DateTime? due;
    DateTime? scheduled;
    if (deadlines.length > 1 || studyDates.length > 1 ||
        (dates.map((m) => m.date).toSet().length > 1 && deadlines.isEmpty && studyDates.isEmpty)) {
      questions.add('Which date is the deadline, and which is the day to study? $line');
      continue;
    }
    if (deadlines.isNotEmpty) due = deadlines.single.date;
    if (studyDates.isNotEmpty && kind != TaskKind.exam) scheduled = studyDates.single.date;
    final date = naturalDate(line, now);
    if (kind == TaskKind.exam) {
      due ??= date;
    } else if (kind == TaskKind.review || kind == TaskKind.preview || window != null) {
      scheduled ??= dates.where((m) => !deadlines.contains(m)).map((m) => m.date).toSet().length == 1
          ? dates.firstWhere((m) => !deadlines.contains(m)).date : null;
    } else if (scheduled == null) {
      due ??= date;
    }
    var dueTimeKnown = false;
    if (due != null) {
      final clock = RegExp(r'\b(\d{1,2}):(\d{2})\s*(am|pm)?\b', caseSensitive: false).firstMatch(line);
      // A study window's clock must never become the deadline's clock.
      if (clock != null && window == null && scheduled == null) {
        var hour = int.parse(clock[1]!);
        final minute = int.parse(clock[2]!);
        final period = clock[3]?.toLowerCase();
        if (minute <= 59 && (period == null ? hour <= 23 : hour >= 1 && hour <= 12)) {
          if (period != null) hour = hour % 12 + (period == 'pm' ? 12 : 0);
          due = DateTime(due.year, due.month, due.day, hour, minute);
          dueTimeKnown = true;
        }
      }
    }
    final minutes = (naturalDurationMinutes(line) ?? 30).clamp(5, 600);
    drafts.add(StudyTask(
      id: '${now.microsecondsSinceEpoch}-${drafts.length}',
      title: line,
      subject: subject,
      due: due,
      dueTimeKnown: dueTimeKnown,
      scheduledFor: scheduled,
      windowStartMinute: window?.startMinute,
      windowEndMinute: window?.endMinute,
      sourceQuote: line,
      minutes: minutes,
      kind: kind,
      steps: minutes >= 60 ? [
        'Gather instructions and materials',
        'Complete the first part',
        'Finish the remaining work',
        'Check and submit',
      ] : [],
    ));
  }
  return BasicParseResult(drafts, questions);
}
