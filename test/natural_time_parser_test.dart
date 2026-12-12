import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/domain/natural_time.dart';
import 'package:studyorbit/domain/parser.dart';
import 'package:studyorbit/domain/task.dart';

void main() {
  final now = DateTime(2026, 12, 20, 16);

  test('cardinal offsets remain grounded across year boundaries', () {
    for (final source in ['in 30 days', 'in thirty days', '30天后', '三十天后']) {
      expect(naturalDate('Physics exam $source', now), DateTime(2027, 1, 19), reason: source);
    }
    for (final source in ['in 3 weeks', 'in three weeks', '三周后', '三个星期后']) {
      expect(naturalDate('Math exam $source', now), DateTime(2027, 1, 10), reason: source);
    }
    expect(naturalDate('tomorrow', DateTime(2026, 12, 31)), DateTime(2027, 1, 1));
    expect(naturalDate('the day after tomorrow', DateTime(2028, 2, 28)), DateTime(2028, 3, 1));
    expect(naturalDate('three days ago', now), DateTime(2026, 12, 17));
  });

  test('immediate study starts are today without stealing a relative offset', () {
    for (final source in ['Start reviewing now', '现在复习数学', '现在开始复习', '現在開始複習']) {
      expect(naturalDate(source, now), dayOnly(now), reason: source);
    }
    expect(naturalDate('not now', now), isNull);
    final future = naturalDates('Review three days from now', now);
    expect(future.map((mention) => mention.date), [DateTime(2026, 12, 23)]);
  });

  test('absolute dates validate calendar fields without consuming question ranges', () {
    for (final source in [
      '2027-01-09', '2027/1/9', '1/9/2027', '2027年1月9日',
      '二〇二七年一月九日', 'January 9, 2027', '9 Jan 2027',
    ]) {
      expect(naturalDate(source, now), DateTime(2027, 1, 9), reason: source);
    }
    expect(naturalDate('1/9', now), DateTime(2026, 1, 9));
    expect(naturalDate('三月十五日', now), DateTime(2026, 3, 15));
    for (final source in ['questions 1-8', '2026-02-30', '2027/13/9', 'February 29, 2027', 'chapter 4']) {
      expect(naturalDate(source, now), isNull, reason: source);
    }
  });

  test('weekday and move extraction select destination rather than original date', () {
    expect(naturalDate('next Friday', now), DateTime(2026, 12, 25));
    expect(naturalDate('下周五', now), DateTime(2026, 12, 25));
    final friday = DateTime(2026, 12, 25);
    expect(naturalDate('next Friday', friday), DateTime(2027, 1, 1));
    const move = 'Move Math review from tomorrow to Friday';
    expect(naturalDate(move, now), isNull);
    expect(naturalDate(move, now, moveDestination: true), friday);
    expect(naturalDate('把明天的数学复习改到下周五', now, moveDestination: true), friday);
    expect(naturalDate('not tomorrow but Friday', now), friday);
    final mentions = naturalDates(move, now);
    expect(naturalDate('Move tomorrow to Friday or Saturday', now, moveDestination: true), isNull);
    expect(mentions.map((m) => move.substring(m.start, m.end)), ['tomorrow', 'Friday']);
  });

  test('cardinals and duration units support speech output in both languages', () {
    for (final entry in {
      'thirty': 30, 'twenty-one': 21, 'one hundred and five': 105,
      '三十': 30, '两百零五': 205, '十五': 15, '二〇二七': 2027,
    }.entries) {
      expect(naturalCardinal(entry.key), entry.value, reason: entry.key);
    }
    expect(naturalCardinal('one two'), isNull);
    for (final entry in {
      'half an hour': 30, 'a quarter of an hour': 15, 'quarter hour': 15,
      '半小时': 30, '一刻钟': 15, '四十五分钟': 45,
      '三十分钟': 30, 'two hours': 120, '1小时半': 90,
      'one hour and fifteen minutes': 75,
    }.entries) {
      expect(naturalDurationMinutes(entry.key), entry.value, reason: entry.key);
    }
    expect(naturalDurationMinutes('in thirty days'), isNull);
    expect(naturalDurationMinutes('30 minutes or 45 minutes'), isNull);
  });

  test('explicit study windows do not reinterpret question ranges as clocks', () {
    for (final source in ['tomorrow evening', '明天晚上', 'tonight']) {
      final window = naturalStudyWindow(source)!;
      expect([window.startMinute, window.endMinute], [1080, 1320]);
    }
    for (final source in ['from 6 to 8 pm', '18:00-20:00', '晚上六点到八点']) {
      final window = naturalStudyWindow(source)!;
      expect([window.startMinute, window.endMinute], [1080, 1200], reason: source);
    }
    expect(naturalStudyWindow('questions 1-8'), isNull);
    expect(naturalStudyWindow('not in the evening'), isNull);
    expect(naturalStudyWindow('20:00-18:00'), isNull);
    expect(naturalDate('tonight', now), dayOnly(now));
  });

  test('spoken evening, half hours and a subject after 考 keep distinct meanings', () {
    expect(naturalDate('明晚看物理', DateTime(2026, 12, 31)), DateTime(2027, 1, 1));
    for (final text in ['明晚7点到7点半', '明天晚上七点到七点半']) {
      final window = naturalStudyWindow(text)!;
      expect([window.startMinute, window.endMinute], [1140, 1170]);
    }
    final study = parseDrafts('明晚花半小时看物理', now).single;
    expect(study.kind, TaskKind.review);
    expect(study.scheduledFor, DateTime(2026, 12, 21));
    expect(study.due, isNull);
    final exam = parseDrafts('30天后考生物', now).single;
    expect(exam.kind, TaskKind.exam);
    expect(exam.due, DateTime(2027, 1, 19));
    expect(parseDrafts('明晚不考数学', now), isEmpty);
    for (final text in ['明天备考数学', '思考物理题', '参考生物作业']) {
      expect(hasPositiveIntent(text, examIntent), isFalse);
    }
    expect(spokenStudy.hasMatch('看电影，明天有数学课'), isFalse);
  });

  test('negation applies to the mentioned action, not unrelated positive intent', () {
    final exam = RegExp(r'考试|\bexam\b', caseSensitive: false);
    final review = RegExp(r'复习|\breview\b', caseSensitive: false);
    for (final source in ["I don't want to review biology", "I don't need any biology review", '今天不想复习数学']) {
      expect(hasPositiveIntent(source, review), isFalse, reason: source);
    }
    for (final source in ['Math review tomorrow, not an exam', '不是考试，明天复习数学', 'not an exam but review math', '明天晚上复习数学半小时，不是明天考试']) {
      expect(hasPositiveIntent(source, exam), isFalse, reason: source);
      expect(hasPositiveIntent(source, review), isTrue, reason: source);
    }
    expect(hasPositiveIntent('the exam was cancelled', exam), isFalse);
  });

  test('basic parser preserves source and separates desired study day from deadline', () {
    const source = 'Review Math tomorrow evening for half an hour, not an exam';
    final result = parseBasicInput(source, now);
    expect(result.questions, isEmpty);
    final task = result.drafts.single;
    expect(task.kind, TaskKind.review);
    expect(task.due, isNull);
    expect(task.scheduledFor, DateTime(2026, 12, 21));
    expect(task.minutes, 30);
    expect(task.sourceQuote, source);
    expect([task.windowStartMinute, task.windowEndMinute], [1080, 1320]);
    final homework = parseDrafts('Math homework due Friday, study tomorrow evening', now).single;
    expect(homework.due, DateTime(2026, 12, 25));
    expect(homework.scheduledFor, DateTime(2026, 12, 21));
    final chinese = parseDrafts('明天晚上复习数学半小时，不是明天考试', now).single;
    expect(chinese.kind, TaskKind.review);
    expect(chinese.due, isNull);
    expect(chinese.scheduledFor, DateTime(2026, 12, 21));
  });

  test('basic parser recognizes exam dates but never creates work from negation or past events', () {
    for (final source in ['Physics exam in thirty days', '物理三十天后考试']) {
      final exam = parseDrafts(source, now).single;
      expect(exam.kind, TaskKind.exam);
      expect(exam.due, DateTime(2027, 1, 19));
      expect(exam.scheduledFor, isNull);
    }
    for (final source in [
      "I don't need to review biology", '今天不复习数学，也没有考试',
      'Physics exam yesterday', 'My biology exam was last week', 'The exam was cancelled',
    ]) {
      expect(parseDrafts(source, now), isEmpty, reason: source);
    }
  });

  test('explicit clarification completes one review and preserves combined evidence', () {
    for (final source in [
      '复习\nClarification: 数学，明天晚上半小时',
      'Review\nClarification: Math, tomorrow evening for half an hour',
    ]) {
      expect(clarifiedStudyQuote(source), source);
      final result = parseBasicInput(source, now);
      expect(result.questions, isEmpty);
      final task = result.drafts.single;
      expect(task.kind, TaskKind.review);
      expect(task.subject, 'Math');
      expect(task.minutes, 30);
      expect(task.scheduledFor, DateTime(2026, 12, 21));
      expect(task.due, isNull);
      expect([task.windowStartMinute, task.windowEndMinute], [1080, 1320]);
      expect(task.sourceQuote, source);
    }
  });

  test('clarification binding rejects unrelated tasks and mismatched model evidence', () {
    const source = '复习\nClarification: 数学，明天晚上半小时';
    expect(clarifiedStudyQuote(source, quote: '复习', subject: 'Math'), source);
    expect(clarifiedStudyQuote(source, quote: '数学', subject: 'Math'), isNull);
    expect(clarifiedStudyQuote(source, quote: '复习', subject: 'Physics'), isNull);
    for (final answer in [
      '数学，物理考试明天', '数学，明天做英语作业', '数学，明天或后天',
      '数学，I do not want to review', 'Physics exam tomorrow',
    ]) {
      final input = '复习\nClarification: $answer';
      expect(clarifiedStudyQuote(input), isNull, reason: answer);
      final result = parseBasicInput(input, now);
      expect(result.drafts, isEmpty, reason: answer);
      expect(result.questions, isNotEmpty, reason: answer);
    }
    expect(clarifiedStudyQuote('复习\n英语预习\nClarification: 数学，明天晚上半小时'), isNull);
  });

  test('basic parser asks instead of silently inventing ambiguous drafts', () {
    for (final source in [
      'review', '复习', 'hello', 'Review math tomorrow or Friday',
      'Move Math review from tomorrow to Friday', 'Review Math every week',
    ]) {
      final result = parseBasicInput(source, now);
      expect(result.drafts, isEmpty, reason: source);
      expect(result.questions, isNotEmpty, reason: source);
    }
  });
}
