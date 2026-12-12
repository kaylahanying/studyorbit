/// A date explicitly grounded in a span of the supplied text.
class NaturalDateMention {
  const NaturalDateMention(this.date, this.start, this.end, this.text);
  final DateTime date;
  final int start;
  final int end;
  final String text;
}

class NaturalStudyWindow {
  const NaturalStudyWindow(this.startMinute, this.endMinute);
  final int startMinute;
  final int endMinute;
}

const naturalSubjectAliases = {
  'Math': ['数学', '數學', 'math', 'algebra', 'calculus'],
  'English': ['英语', '英語', 'english'],
  'Physics': ['物理', 'physics'],
  'Chemistry': ['化学', '化學', 'chemistry'],
  'Biology': ['生物', 'biology'],
  'History': ['历史', '歷史', 'history'],
  'Chinese': ['语文', '語文', 'chinese'],
};

final _chineseSubjects = naturalSubjectAliases.values
    .expand((names) => names)
    .where((name) => RegExp(r'[\u3400-\u9fff]').hasMatch(name))
    .join('|');

// In speech the subject can follow 考. Bare 考 also occurs in 备考 and 思考.
final spokenExam = RegExp('(?<![备備思参參])考\\s*($_chineseSubjects)');
final examIntent = RegExp(
  r'\b(?:exam|test|quiz)\b|考试|考試|測驗|测验|' + spokenExam.pattern,
  caseSensitive: false,
);

final spokenStudy = RegExp(
  '(?:看|(?<![阅閱])[读讀]|背)(?=(?:(?:$_number|半)(?:个|個)?(?:小时|小時|分钟|分鐘))?'
  '(?:$_chineseSubjects|单词|單詞|课本|课文|笔记|教材))',
);

String? _clarificationSubject(String text) {
  final value = text.trim().toLowerCase();
  for (final entry in naturalSubjectAliases.entries) {
    if (entry.key.toLowerCase() == value || entry.value.contains(value)) {
      return entry.key;
    }
  }
  return null;
}

/// Links an explicit answer to one otherwise-vague review request. This is not
/// general conversation resolution: additional tasks, subjects, or prose need
/// normal extraction/clarification. Evidence is returned verbatim, never made up.
String? clarifiedStudyQuote(String source, {String? quote, String? subject}) {
  final lines = source.trim().split(RegExp(r'\r?\n'));
  if (lines.length != 2) return null;
  final original = RegExp(
    r'^(?:please\s+)?(review|revise|revision|复习|複習)[.!。！]?$',
    caseSensitive: false,
  ).firstMatch(lines.first.trim());
  final answer = RegExp(r'^Clarification:\s*(.+)$', caseSensitive: false)
      .firstMatch(lines.last.trim());
  if (original == null || answer == null) return null;
  final fragments = answer[1]!.split(RegExp(r'[,，]'));
  final answerSubject = _clarificationSubject(fragments.first);
  if (answerSubject == null ||
      (subject != null && _clarificationSubject(subject) != answerSubject)) {
    return null;
  }
  if (quote != null &&
      (quote.trim().isEmpty || !source.contains(quote.trim()) ||
          !quote.toLowerCase().contains(original[1]!.toLowerCase()))) {
    return null;
  }
  final details = fragments.skip(1).join(',');
  if (details.trim().isNotEmpty && !isStudyTiming(details)) return null;
  return source;
}

/// Only temporal vocabulary can update a prior request without naming a new
/// task. In particular, "Math, Physics exam tomorrow" must not link the two.
bool isStudyTiming(String details) {
  final residue = details
    .replaceAll(
      RegExp(
        r'\b(?:today|tomorrow|tonight|yesterday|now|next|this|on|at|in|for|from|to|until|after|before|later|of|an?|and|the|half|quarter|evening|morning|afternoon|days?|weeks?|hours?|hrs?|minutes?|mins?|am|pm|monday|tuesday|wednesday|thursday|friday|saturday|sunday|january|february|march|april|may|june|july|august|september|october|november|december)\b|'
        '$_number|'
        r'今天|今日|明天|明晚|后天|後天|今晚|现在|現在|开始|開始|晚上|晚间|晚間|早上|上午|早晨|下午|星期|礼拜|禮拜|分钟|分鐘|小时|小時|点|點|刻钟|刻鐘|下下|下|本|这|這|周|週|日|天|年|月|号|號|半|个|個|后|後|前|在|从|從|到|至|用|共',
        caseSensitive: false,
      ),
      '',
    )
    .replaceAll(RegExp(r'[\s,，.。:/–—-]+'), '');
  if (residue.isNotEmpty) return false;
  final dates = naturalDates(details, DateTime(2000, 1, 3));
  if (dates.isNotEmpty) return dates.map((m) => m.date).toSet().length == 1;
  return naturalDurationMinutes(details) != null ||
      naturalStudyWindow(details) != null ||
      RegExp(r'\b\d{1,2}:\d{2}\b').hasMatch(details);
}

const _smallNumbers = {
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5,
  'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14,
  'fifteen': 15, 'sixteen': 16, 'seventeen': 17, 'eighteen': 18,
  'nineteen': 19, 'twenty': 20, 'thirty': 30, 'forty': 40,
  'fifty': 50, 'sixty': 60, 'seventy': 70, 'eighty': 80, 'ninety': 90,
};
const _chineseDigits = {
  '零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '兩': 2,
  '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
};
const _numberWords =
    r'(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)';
const _number =
    r'(?:\d+|[零〇一二两兩三四五六七八九十百千万萬]+|'
    '$_numberWords(?:[ -]+(?:and[ -]+)?$_numberWords)*)';

/// Parses a cardinal, not an ordinal or an arbitrary substring of prose.
int? naturalCardinal(String text) {
  final value = text.trim().toLowerCase();
  if (RegExp(r'^\d+$').hasMatch(value)) return int.tryParse(value);
  if (RegExp(r'^[零〇一二两兩三四五六七八九十百千万萬]+$').hasMatch(value)) {
    if (!RegExp(r'[十百千万萬]').hasMatch(value)) {
      return int.tryParse(value.split('').map((c) => _chineseDigits[c]).join());
    }
    var total = 0;
    var section = 0;
    var digit = 0;
    for (final char in value.split('')) {
      if (_chineseDigits.containsKey(char)) {
        digit = _chineseDigits[char]!;
      } else {
        final unit = {'十': 10, '百': 100, '千': 1000, '万': 10000, '萬': 10000}[char]!;
        if (unit == 10000) {
          total += (section + digit) * unit;
          section = 0;
        } else {
          section += (digit == 0 ? 1 : digit) * unit;
        }
        digit = 0;
      }
    }
    return total + section + digit;
  }
  var total = 0;
  var group = 0;
  final tokens = value.replaceAll('-', ' ').split(RegExp(r'\s+'));
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    if (token == 'and' && i > 0 && i < tokens.length - 1) continue;
    if (_smallNumbers.containsKey(token)) {
      final n = _smallNumbers[token]!;
      if (i > 0 && _smallNumbers.containsKey(tokens[i - 1])) {
        final previous = _smallNumbers[tokens[i - 1]]!;
        if (previous < 20 || previous % 10 != 0 || n >= 10) return null;
      }
      group += n;
    } else if (token == 'hundred' && group > 0 && group < 10) {
      group *= 100;
    } else if (token == 'thousand' && group > 0 && total == 0) {
      total = group * 1000;
      group = 0;
    } else {
      return null;
    }
  }
  return total + group;
}

/// Recognizes duration units; calendar offsets (days/weeks) are not durations.
/// Multiple duration mentions are ambiguous unless joined as hours + minutes.
int? naturalDurationMinutes(String text) {
  final matches = <({int start, int end, int minutes, bool hours})>[];
  final pattern = RegExp(
    r'(?:(?:a\s+)?(?:half|quarter)(?:\s+of)?\s+(?:an?\s+)?hour|半(?:个|個)?小时|半(?:個)?小時|一刻钟|一刻鐘|'
    '($_number|an?|半)\\s*(?:个|個)?\\s*(hours?|hrs?|小时|小時|minutes?|mins?|分钟|分鐘)(?:半)?)',
    caseSensitive: false,
  );
  for (final match in pattern.allMatches(text)) {
    if (isNegatedMention(text, match.start)) continue;
    final raw = match[0]!.toLowerCase();
    final unit = match[2]?.toLowerCase();
    int? minutes;
    if (unit == null) {
      minutes = raw.contains('quarter') || raw.contains('刻') ? 15 : 30;
    } else {
      final number = match[1]!;
      final n = number == 'a' || number == 'an' ? 1 : naturalCardinal(number);
      if (n == null) continue;
      final hours = RegExp(r'hour|hr|小时|小時').hasMatch(unit);
      minutes = n * (hours ? 60 : 1) + (raw.endsWith('半') ? 30 : 0);
    }
    matches.add((start: match.start, end: match.end, minutes: minutes,
      hours: unit != null && RegExp(r'hour|hr|小时|小時').hasMatch(unit)));
  }
  if (matches.length == 1) return matches.single.minutes;
  if (matches.length == 2 && matches.first.hours && !matches.last.hours &&
      RegExp(r'^\s*(?:and|又|零)?\s*$').hasMatch(text.substring(matches.first.end, matches.last.start))) {
    return matches.first.minutes + matches.last.minutes;
  }
  return null;
}

DateTime _day(DateTime now, [int offset = 0]) =>
    DateTime(now.year, now.month, now.day + offset);
DateTime? _validDate(int year, int month, int day) {
  if (year < 1900 || year > 2200 || month < 1 || month > 12 || day < 1) return null;
  final date = DateTime(year, month, day);
  return date.month == month && date.day == day ? date : null;
}

/// Returns explicit mentions with source offsets. No default date is invented.
/// Invalid dates are consumed as a whole, never reinterpreted as a short date.
List<NaturalDateMention> naturalDates(String text, DateTime now) {
  final found = <NaturalDateMention>[];
  final consumed = <({int start, int end})>[];
  void collect(RegExp pattern, DateTime? Function(RegExpMatch) resolve) {
    for (final match in pattern.allMatches(text)) {
      if (consumed.any((span) => match.start < span.end && match.end > span.start)) continue;
      consumed.add((start: match.start, end: match.end));
      final date = resolve(match);
      if (date != null) found.add(NaturalDateMention(date, match.start, match.end, match[0]!));
    }
  }
  collect(RegExp(r'(?<!\d)(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?!\d)'),
      (m) => _validDate(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)));
  collect(RegExp('($_number)年($_number)月($_number)[日号號]?'),
      (m) => _validDate(naturalCardinal(m[1]!)!, naturalCardinal(m[2]!)!, naturalCardinal(m[3]!)!));
  collect(RegExp(r'(?<![\d/])(\d{1,2})/(\d{1,2})(?:/(\d{4}))?(?![\d/])'),
      (m) => _validDate(m[3] == null ? now.year : int.parse(m[3]!), int.parse(m[1]!), int.parse(m[2]!)));
  collect(RegExp('($_number)月($_number)[日号號]?'),
      (m) => _validDate(now.year, naturalCardinal(m[1]!)!, naturalCardinal(m[2]!)!));
  const months = {
    'january': 1, 'february': 2, 'march': 3, 'april': 4, 'may': 5, 'june': 6,
    'july': 7, 'august': 8, 'september': 9, 'october': 10, 'november': 11, 'december': 12,
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'jun': 6, 'jul': 7, 'aug': 8,
    'sep': 9, 'sept': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };
  final monthNames = months.keys.join('|');
  collect(RegExp('\\b($monthNames)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?\\b', caseSensitive: false),
      (m) => _validDate(m[3] == null ? now.year : int.parse(m[3]!), months[m[1]!.toLowerCase()]!, int.parse(m[2]!)));
  collect(RegExp('\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+($monthNames)\\.?(?:,?\\s+(\\d{4}))?\\b', caseSensitive: false),
      (m) => _validDate(m[3] == null ? now.year : int.parse(m[3]!), months[m[2]!.toLowerCase()]!, int.parse(m[1]!)));
  collect(RegExp('\\bin\\s+($_number)\\s+(days?|weeks?)\\b', caseSensitive: false), (m) {
    final n = naturalCardinal(m[1]!);
    return n == null ? null : _day(now, n * (m[2]!.toLowerCase().startsWith('week') ? 7 : 1));
  });
  collect(RegExp('\\b($_number)\\s+(days?|weeks?)\\s+(later|from now|ago)\\b', caseSensitive: false), (m) {
    final n = naturalCardinal(m[1]!);
    return n == null ? null : _day(now, n * (m[2]!.toLowerCase().startsWith('week') ? 7 : 1) * (m[3]!.toLowerCase() == 'ago' ? -1 : 1));
  });
  collect(RegExp('($_number)\\s*(?:个|個)?\\s*(天|日|周|週|星期|礼拜|禮拜)(?:之|以)?(后|後|前)'), (m) {
    final n = naturalCardinal(m[1]!);
    return n == null ? null : _day(now, n * (m[2] == '天' || m[2] == '日' ? 1 : 7) * (m[3] == '前' ? -1 : 1));
  });
  collect(RegExp(r'\b(?:(?:the\s+)?day after tomorrow|(?:the\s+)?day before yesterday|tomorrow|yesterday|today|tonight|now)\b|大后天|大後天|后天|後天|明天|明晚|今天|今日|今晚|昨天|昨日|前天|现在(?:开始)?|現在(?:開始)?', caseSensitive: false), (m) {
    final value = m[0]!.toLowerCase();
    if (value.contains('after tomorrow') || value == '后天' || value == '後天') return _day(now, 2);
    if (value == '大后天' || value == '大後天') return _day(now, 3);
    if (value.contains('before yesterday') || value == '前天') return _day(now, -2);
    if (value == 'tomorrow' || value == '明天' || value == '明晚') return _day(now, 1);
    if (value == 'yesterday' || value == '昨天' || value == '昨日') return _day(now, -1);
    return _day(now);
  });
  const weekdays = {'monday': 1, 'tuesday': 2, 'wednesday': 3, 'thursday': 4, 'friday': 5, 'saturday': 6, 'sunday': 7};
  collect(RegExp('\\b(?:(next|this|last)\\s+(?:week\\s+)?)?(${weekdays.keys.join('|')})\\b', caseSensitive: false), (m) {
    final weekday = weekdays[m[2]!.toLowerCase()]!;
    final qualifier = m[1]?.toLowerCase();
    if (qualifier == 'last') return _day(now, -((now.weekday - weekday + 6) % 7 + 1));
    if (m[0]!.toLowerCase().contains('week')) return _day(now, 8 - now.weekday + weekday - 1);
    var offset = (weekday - now.weekday + 7) % 7;
    if (qualifier == 'next' && offset == 0) offset = 7;
    return _day(now, offset);
  });
  collect(RegExp(r'(下下|下|这|這|本|上)?(?:周|週|星期|礼拜|禮拜)([一二三四五六日天])'), (m) {
    final weekday = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7}[m[2]]!;
    final week = m[1];
    if (week != null) {
      final shift = week == '下下' ? 14 : week == '下' ? 7 : week == '上' ? -7 : 0;
      return _day(now, weekday - now.weekday + shift);
    }
    return _day(now, (weekday - now.weekday + 7) % 7);
  });
  found.sort((a, b) => a.start.compareTo(b.start));
  return found;
}

/// A move resolves the destination, not its old `from` date. Otherwise multiple
/// different dates need a narrower clause or clarification from the caller.
DateTime? naturalDate(String text, DateTime now, {bool moveDestination = false}) {
  final mentions = naturalDates(text, now);
  if (moveDestination) {
    final destinations = mentions.where((m) => RegExp(r'(?:\bto|\buntil|改到|改为|改為|移到|挪到|调整到|調整到|推迟到|推遲到|提前到)\s*$', caseSensitive: false)
        .hasMatch(text.substring(0, m.start))).toList();
    if (destinations.length == 1) {
      final destination = destinations.single;
      final remaining = mentions.where((m) => m.start >= destination.start &&
          !isNegatedMention(text, m.start)).map((m) => m.date).toSet();
      return remaining.length == 1 ? destination.date : null;
    }
  }
  final dates = mentions.where((m) => !isNegatedMention(text, m.start)).map((m) => m.date).toSet();
  return dates.length == 1 ? dates.single : null;
}

/// Negation is local to the mention, not a keyword anywhere in the utterance.
/// Thus "review tomorrow, not an exam" still contains positive review intent.
bool isNegatedMention(String text, int start) {
  var before = text.substring(0, start).toLowerCase();
  final boundaries = RegExp(r'[,;.!?，；。！？\n]|\b(?:but|however|instead)\b|但是|但|而是|不过|不過').allMatches(before);
  if (boundaries.isNotEmpty) before = before.substring(boundaries.last.end);
  if (RegExp(r'\bnot\s+only(?:\s+an?)?\s*$', caseSensitive: false).hasMatch(before)) return false;
  if (RegExp(r"\b(?:not|no|never|don't|do not|doesn't|does not|won't|will not|cannot|can't|cancel|cancelled|canceled|skip)\s+(?:(?:an?|the|any|need|to|want|have|plan|going|be|another|more|longer|really)\s+)*$", caseSensitive: false).hasMatch(before) ||
      RegExp(r'(?:不|别|別|不用|不要|无需|無需|没有|沒有|不是|取消)(?:再|要|需要|安排|做|进行|進行|一个|一個|一次|的|我|想|是)*\s*$').hasMatch(before)) {
    return true;
  }
  final negative = RegExp(r"\b(?:don't|do not|doesn't|does not|won't|will not|cannot|can't|no|not|never)\b|不是|没有|沒有|不用|不要|无需|無需|不想|不安排", caseSensitive: false).allMatches(before);
  if (negative.isEmpty) return false;
  final scope = before.substring(negative.last.end);
  // A subject can intervene (\"don't need any biology review\"). Another
  // action ends that negation's scope (\"not an exam, I want to review\").
  if (RegExp(r'\b(?:exam|test|quiz|review|revise|study|read|homework|preview|but|want)\b|考试|考試|复习|複習|作业|作業|而是|但是', caseSensitive: false).hasMatch(scope)) return false;
  return scope.length <= 50 && scope.trim().split(RegExp(r'\s+')).length <= 6;
}

bool hasPositiveIntent(String text, RegExp intent) => intent.allMatches(text).any((m) {
  if (isNegatedMention(text, m.start)) return false;
  final after = text.substring(m.end);
  return !RegExp(r"^\s*(?:(?:is|was|has been)\s+)?(?:cancelled|canceled|not\s+(?:needed|required|happening))\b|^\s*(?:已)?(?:取消|不用了|不需要)", caseSensitive: false).hasMatch(after);
});

/// Explicit requested study windows in local minutes; no default window.
NaturalStudyWindow? naturalStudyWindow(String text) {
  text = text.replaceAll(RegExp(r'(?<=[\d一二两兩三四五六七八九十])[点點时時]半'), ':30');
  final range = RegExp(r'(?<![\d/])(\d{1,2}|[一二两兩三四五六七八九十]+)(?::(\d{2})|[点點时時])?\s*(am|pm)?\s*(?:-|–|—|to|until|至|到)\s*(\d{1,2}|[一二两兩三四五六七八九十]+)(?::(\d{2})|[点點时時])?\s*(am|pm)?(?![\d/])', caseSensitive: false).firstMatch(text);
  if (range != null && (range[2] != null || range[3] != null ||
      range[5] != null || range[6] != null || RegExp(r'[点點时時]').hasMatch(range[0]!))) {
    int? time(String hour, String? minute, String? period) {
      var h = naturalCardinal(hour)!;
      final m = int.parse(minute ?? '0');
      if (m > 59 || h > 24 || (h == 24 && m != 0)) return null;
      if (period == 'am' || period == 'pm') {
        if (h < 1 || h > 12) return null;
        h = h % 12 + (period == 'pm' ? 12 : 0);
      } else if (h < 12 && RegExp(r'\b(?:evening|tonight)\b|晚上|晚间|晚間|今晚|明晚', caseSensitive: false).hasMatch(text)) {
        h += 12;
      }
      return h * 60 + m;
    }
    final endPeriod = range[6]?.toLowerCase();
    final start = time(range[1]!, range[2], range[3]?.toLowerCase() ?? endPeriod);
    final end = time(range[4]!, range[5], endPeriod);
    if (start != null && end != null && start < end) return NaturalStudyWindow(start, end);
    return null;
  }
  final named = <NaturalStudyWindow>[];
  for (final entry in [
    (RegExp(r'\b(?:evening|tonight)\b|晚上|晚间|晚間|今晚|明晚', caseSensitive: false), const NaturalStudyWindow(1080, 1320)),
    (RegExp(r'\bmorning\b|早上|上午|早晨', caseSensitive: false), const NaturalStudyWindow(480, 720)),
    (RegExp(r'\bafternoon\b|下午', caseSensitive: false), const NaturalStudyWindow(720, 1080)),
  ]) {
    if (hasPositiveIntent(text, entry.$1)) named.add(entry.$2);
  }
  return named.length == 1 ? named.single : null;
}
