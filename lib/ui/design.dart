part of '../app.dart';

const ink = Color(0xFF1B2442),
    muted = Color(0xFF596680),
    violet = Color(0xFF4945C8),
    mint = Color(0xFFD5F3E8),
    canvas = Color(0xFFF5F7FC),
    lavender = Color(0xFFE9E9FF),
    rule = Color(0xFFE0E5F1),
    teal = Color(0xFF117261),
    _peach = Color(0xFFFFEADB),
    _rust = Color(0xFF95461F);
const _sectionStyle = TextStyle(
  color: ink,
  fontSize: 18,
  height: 1.3,
  letterSpacing: -.4,
  fontWeight: FontWeight.w800,
);
const _detail = TextStyle(color: muted, fontSize: 13, height: 1.5);
const _strong = TextStyle(
  color: ink,
  fontSize: 15,
  height: 1.4,
  fontWeight: FontWeight.w700,
);

ThemeData _studyTheme() {
  final radius = BorderRadius.circular(14);
  final shape = RoundedRectangleBorder(borderRadius: radius);
  final outline = OutlineInputBorder(
    borderRadius: radius,
    borderSide: const BorderSide(color: Color(0xFFBBC3D5)),
  );
  return ThemeData(
    useMaterial3: true,
    scaffoldBackgroundColor: canvas,
    colorScheme: ColorScheme.fromSeed(
      seedColor: violet,
      primary: violet,
      onPrimary: Colors.white,
      secondary: teal,
      secondaryContainer: lavender,
      onSecondaryContainer: violet,
      surface: Colors.white,
      onSurface: ink,
      onSurfaceVariant: muted,
      outlineVariant: rule,
    ),
    fontFamily: 'PlusJakartaSans',
    fontFamilyFallback: const ['NotoSansSC'],
    textTheme: const TextTheme(
      bodyMedium: TextStyle(fontSize: 15, height: 1.45, color: ink),
      titleMedium: _strong,
      labelLarge: TextStyle(fontWeight: FontWeight.w700),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: canvas,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: ['NotoSansSC'],
        fontSize: 19,
        color: ink,
        fontWeight: FontWeight.w800,
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      constraints: BoxConstraints(maxWidth: 680),
    ),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: rule),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      titleTextStyle: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: ['NotoSansSC'],
        color: ink,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: ['NotoSansSC'],
        color: muted,
        fontSize: 13,
        height: 1.5,
      ),
      iconColor: muted,
      minVerticalPadding: 12,
    ),
    dividerTheme: const DividerThemeData(color: rule, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      helperMaxLines: 4,
      errorMaxLines: 4,
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: const BorderSide(color: violet, width: 2),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        minimumSize: const Size(48, 48),
        side: const BorderSide(color: Color(0xFFB6BBD7)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: shape,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white,
      selectedColor: lavender,
      showCheckmark: false,
      side: WidgetStateBorderSide.resolveWith(
        (states) => BorderSide(
          color: states.contains(WidgetState.selected) ? violet : rule,
        ),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: const TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: ['NotoSansSC'],
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      elevation: 0,
      height: 72,
      indicatorColor: lavender,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontFamily: 'PlusJakartaSans',
          fontWeight: FontWeight.w700,
          color: states.contains(WidgetState.selected) ? violet : muted,
        ),
      ),
    ),
  );
}

String _dateLabel(BuildContext context, DateTime day) =>
    MaterialLocalizations.of(context).formatMediumDate(day);

const _destinations = [
  ('Plan', Icons.view_day_outlined, Icons.view_day_rounded),
  ('Tasks', Icons.check_circle_outline_rounded, Icons.check_circle_rounded),
  ('Calendar', Icons.calendar_month_outlined, Icons.calendar_month_rounded),
  ('My space', Icons.person_outline_rounded, Icons.person_rounded),
];

class _MobileNav extends StatelessWidget {
  const _MobileNav({
    required this.selected,
    required this.onSelect,
    required this.onVoice,
  });
  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback onVoice;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: rule)),
    ),
    child: NavigationBar(
      // Recording pushes a route, so the selected tab never changes.
      selectedIndex: selected < 2 ? selected : selected + 1,
      onDestinationSelected: (index) => onSelect(index < 2 ? index : index - 1),
      destinations: [
        for (final (index, item) in _destinations.indexed) ...[
          if (index == 2)
            Center(
              child: IconButton.filled(
                tooltip: 'Voice input',
                onPressed: onVoice,
                style: IconButton.styleFrom(
                  backgroundColor: violet,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.square(56),
                ),
                icon: const Icon(Icons.mic_rounded, size: 29),
              ),
            ),
          NavigationDestination(
            icon: Icon(item.$2),
            selectedIcon: Icon(item.$3, color: violet),
            label: item.$1,
          ),
        ],
      ],
    ),
  );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;
  @override
  Widget build(BuildContext context) => Container(
    width: 228,
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(right: BorderSide(color: rule)),
    ),
    child: Material(
      type: MaterialType.transparency,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
            sliver: SliverList.list(
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    children: [
                      _Mark(),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          appDisplayName,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1.3,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 40),
                for (final (index, item) in _destinations.indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      selected: selected == index,
                      selectedTileColor: lavender,
                      selectedColor: violet,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      leading: Icon(selected == index ? item.$3 : item.$2),
                      title: Text(index == 0 ? 'Evening plan' : item.$1),
                      onTap: () => onSelect(index),
                    ),
                  ),
              ],
            ),
          ),
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 12, 16, 28),
                child: Row(
                  children: [
                    Icon(Icons.lock_outline_rounded, color: muted, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text('Stored on this device', style: _detail),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Mark extends StatelessWidget {
  const _Mark();
  @override
  Widget build(BuildContext context) => Container(
    width: 42,
    height: 42,
    decoration: BoxDecoration(
      color: violet,
      borderRadius: BorderRadius.circular(14),
    ),
    child: const Stack(
      alignment: Alignment.center,
      children: [
        Positioned(
          bottom: 7,
          child: Icon(Icons.menu_book_rounded, color: Colors.white, size: 24),
        ),
        Positioned(
          top: 3,
          right: 8,
          child: Icon(Icons.auto_awesome, color: Color(0xFFFFDA8C), size: 13),
        ),
      ],
    ),
  );
}

class _PageHeading extends StatelessWidget {
  const _PageHeading({
    required this.title,
    required this.subtitle,
    required this.onAdd,
    required this.roomy,
  });
  final String title, subtitle;
  final VoidCallback? onAdd;
  final bool roomy;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: roomy ? 32 : 20, bottom: roomy ? 24 : 16),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: TextStyle(
                    color: ink,
                    fontSize: roomy ? 33 : 27,
                    fontWeight: FontWeight.w800,
                    height: 1.2,
                    letterSpacing: -1,
                  ),
                ),
              ),
              const SizedBox(height: 5),
              Text(subtitle, style: _detail),
            ],
          ),
        ),
        if (onAdd != null) ...[
          const SizedBox(width: 12),
          if (roomy)
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add study tasks'),
            )
          else
            IconButton.filled(
              tooltip: 'Add study tasks',
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              style: IconButton.styleFrom(minimumSize: const Size.square(48)),
            ),
        ] else if (!roomy)
          const _Mark(),
      ],
    ),
  );
}

class _Columns extends StatelessWidget {
  const _Columns({
    required this.primary,
    required this.secondary,
    this.equal = false,
  });
  final Widget primary, secondary;
  final bool equal;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 760 ||
          MediaQuery.textScalerOf(context).scale(14) > 20) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [primary, const SizedBox(height: 20), secondary],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: equal ? 4 : 7, child: primary),
          const SizedBox(width: 24),
          Expanded(flex: 4, child: secondary),
        ],
      );
    },
  );
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.detail,
    this.action,
  });
  final IconData icon;
  final String title, detail;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(icon, color: violet, size: 32),
          const SizedBox(height: 12),
          Text(title, style: _strong, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(detail, style: _detail, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 8), action!],
        ],
      ),
    ),
  );
}

class _StorageWarning extends StatelessWidget {
  const _StorageWarning({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .24,
      ),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _peach,
        borderRadius: BorderRadius.circular(12),
      ),
      child: SingleChildScrollView(
        child: Text(message, style: const TextStyle(color: _rust)),
      ),
    ),
  );
}

class _ProgressSummary extends StatelessWidget {
  const _ProgressSummary({required this.tasks});
  final List<StudyTask> tasks;
  @override
  Widget build(BuildContext context) {
    final work = tasks.where((t) => t.kind != TaskKind.exam);
    final done = work.where((t) => t.done).length;
    final minutes =
        tasks.fold<int>(0, (total, t) => total + t.spentSeconds) ~/ 60;
    return Card(
      color: lavender,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Study totals', style: _sectionStyle),
            const SizedBox(height: 14),
            Wrap(
              spacing: 28,
              runSpacing: 12,
              children: [
                for (final item in [
                  (work.length - done, 'To do'),
                  (done, 'Completed'),
                  (minutes, 'Focus minutes'),
                ])
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${item.$1}',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: violet,
                        ),
                      ),
                      Text(item.$2, style: _detail),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
