import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../../domain/entities/student_model.dart';
import '../../providers/student_provider.dart';
import '../../providers/theme_provider.dart';
import '../../screens/documents/widgets/student_profile_modal.dart';
import '../../screens/documents/widgets/upload_ocr_modal.dart';
import '../../screens/students/widgets/add_student_modal.dart';

class _PaletteItem {
  final String title;
  final String subtitle;
  final IconData icon;
  final String group;
  final String? shortcut;
  final VoidCallback onSelect;

  const _PaletteItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.group,
    required this.onSelect,
    this.shortcut,
  });
}

/// Global Desktop Command & Quick-Search Palette (Ctrl+K).
/// Lets users jump to any tab, trigger common actions, or search students by
/// LRN/name from anywhere in the workspace.
class CommandPaletteDialog extends ConsumerStatefulWidget {
  final String userRole;
  final List<String> availableTabs;
  final void Function(String tabLabel) onSelectTab;
  final VoidCallback onToggleSidebar;

  const CommandPaletteDialog({
    super.key,
    required this.userRole,
    required this.availableTabs,
    required this.onSelectTab,
    required this.onToggleSidebar,
  });

  static Future<void> show(
    BuildContext context, {
    required String userRole,
    required List<String> availableTabs,
    required void Function(String tabLabel) onSelectTab,
    required VoidCallback onToggleSidebar,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.35),
      builder: (_) => CommandPaletteDialog(
        userRole: userRole,
        availableTabs: availableTabs,
        onSelectTab: onSelectTab,
        onToggleSidebar: onToggleSidebar,
      ),
    );
  }

  @override
  ConsumerState<CommandPaletteDialog> createState() =>
      _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<CommandPaletteDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  int _selectedIndex = 0;
  Timer? _debounce;
  bool _isSearchingStudents = false;
  List<StudentModel> _studentResults = const [];

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_onQueryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.removeListener(_onQueryChanged);
    _searchCtrl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    final q = _searchCtrl.text.trim();
    setState(() => _selectedIndex = 0);

    _debounce?.cancel();
    if (q.length < 2) {
      if (_studentResults.isNotEmpty || _isSearchingStudents) {
        setState(() {
          _studentResults = const [];
          _isSearchingStudents = false;
        });
      }
      return;
    }

    setState(() => _isSearchingStudents = true);
    _debounce = Timer(const Duration(milliseconds: 220), () async {
      try {
        final page = await ref
            .read(studentRepositoryProvider)
            .getStudents(search: q, limit: 6);
        if (!mounted || _searchCtrl.text.trim() != q) return;
        setState(() {
          _studentResults = page.students;
          _isSearchingStudents = false;
          _selectedIndex = 0;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() => _isSearchingStudents = false);
      }
    });
  }

  IconData _iconForTab(String label) {
    switch (label) {
      case 'Dashboard':
        return Icons.dashboard_outlined;
      case 'Students':
        return Icons.school_outlined;
      case 'Documents':
        return Icons.folder_outlined;
      case 'Archives':
        return Icons.archive_outlined;
      case 'Reports':
        return Icons.bar_chart_rounded;
      case 'Users':
        return Icons.people_outline_rounded;
      case 'Activity History':
        return Icons.history_rounded;
      case 'Settings':
        return Icons.settings_outlined;
      default:
        return Icons.chevron_right_rounded;
    }
  }

  List<_PaletteItem> _buildItems(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final items = <_PaletteItem>[];

    // 1. Live student results first when searching
    for (final student in _studentResults) {
      final gradeSec = student.gradeSection.isNotEmpty
          ? ' · ${student.gradeSection}'
          : '';
      items.add(
        _PaletteItem(
          title: student.listDisplayName,
          subtitle: 'LRN ${student.lrn}$gradeSec',
          icon: Icons.person_search_rounded,
          group: 'STUDENTS',
          onSelect: () {
            final hostContext = Navigator.of(context, rootNavigator: true).context;
            Navigator.of(context).pop();
            showStudentProfileModal(
              hostContext,
              studentId: student.id,
              userRole: widget.userRole,
            );
          },
        ),
      );
    }

    // 2. Quick Actions
    final actions = <_PaletteItem>[
      if (widget.userRole == 'admin' || widget.userRole == 'teacher') ...[
        _PaletteItem(
          title: 'Upload Documents',
          subtitle: 'Scan or upload student SF9, SF10, and requirements',
          icon: Icons.cloud_upload_outlined,
          group: 'QUICK ACTIONS',
          onSelect: () {
            final hostContext = Navigator.of(context, rootNavigator: true).context;
            Navigator.of(context).pop();
            UploadOcrModal.show(hostContext);
          },
        ),
        _PaletteItem(
          title: 'Add Student',
          subtitle: 'Create a student record manually or via OCR scan',
          icon: Icons.person_add_alt_1_outlined,
          group: 'QUICK ACTIONS',
          onSelect: () {
            final hostContext = Navigator.of(context, rootNavigator: true).context;
            Navigator.of(context).pop();
            AddStudentModal.show(hostContext);
          },
        ),
      ],
      _PaletteItem(
        title: isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
        subtitle: 'Toggle application appearance theme',
        icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        group: 'QUICK ACTIONS',
        onSelect: () {
          ref
              .read(themeModeProvider.notifier)
              .setThemeMode(isDark ? 'light' : 'dark');
          Navigator.of(context).pop();
        },
      ),
      _PaletteItem(
        title: 'Toggle Sidebar',
        subtitle: 'Collapse or expand the navigation sidebar',
        icon: Icons.view_sidebar_outlined,
        group: 'QUICK ACTIONS',
        shortcut: 'Ctrl+B',
        onSelect: () {
          Navigator.of(context).pop();
          widget.onToggleSidebar();
        },
      ),
    ];

    for (final act in actions) {
      if (q.isEmpty ||
          act.title.toLowerCase().contains(q) ||
          act.subtitle.toLowerCase().contains(q)) {
        items.add(act);
      }
    }

    // 3. Navigation tabs
    for (int i = 0; i < widget.availableTabs.length; i++) {
      final label = widget.availableTabs[i];
      if (q.isEmpty || label.toLowerCase().contains(q)) {
        items.add(
          _PaletteItem(
            title: label,
            subtitle: 'Go to $label',
            icon: _iconForTab(label),
            group: 'NAVIGATION',
            shortcut: i < 9 ? 'Ctrl+${i + 1}' : null,
            onSelect: () {
              Navigator.of(context).pop();
              widget.onSelectTab(label);
            },
          ),
        );
      }
    }

    return items;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final items = _buildItems(context);
    final safeIdx = items.isEmpty ? 0 : _selectedIndex.clamp(0, items.length - 1);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () {
          if (items.isNotEmpty) {
            setState(() => _selectedIndex = (safeIdx + 1) % items.length);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): () {
          if (items.isNotEmpty) {
            setState(() =>
                _selectedIndex = (safeIdx - 1 + items.length) % items.length);
          }
        },
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (items.isNotEmpty) items[safeIdx].onSelect();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).pop();
        },
      },
      child: Dialog(
        backgroundColor:
            isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
          ),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Search input row
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 20,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.textSecondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _inputFocus,
                        decoration: InputDecoration(
                          hintText:
                              'Search students (LRN or name), actions, or tabs…',
                          hintStyle: TextStyle(
                            fontSize: 14,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.textSecondary,
                          ),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                        style: TextStyle(
                          fontSize: 14,
                          color: isDark
                              ? AppColors.darkTextPrimary
                              : AppColors.textPrimary,
                        ),
                        onSubmitted: (_) {
                          if (items.isNotEmpty) items[safeIdx].onSelect();
                        },
                      ),
                    ),
                    if (_isSearchingStudents)
                      const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.primaryGreen,
                          ),
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkSurface2
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: isDark
                              ? AppColors.darkBorder
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: Text(
                        'ESC',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: isDark
                              ? AppColors.darkTextSecondary
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
              ),
              // Results list
              Flexible(
                child: items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          'No matching students, actions, or tabs.',
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.textSecondary,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: items.length,
                        itemBuilder: (ctx, i) {
                          final item = items[i];
                          final showHeader =
                              i == 0 || items[i - 1].group != item.group;
                          final isSelected = i == safeIdx;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (showHeader)
                                Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    16,
                                    i == 0 ? 4 : 10,
                                    16,
                                    4,
                                  ),
                                  child: Text(
                                    item.group,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.7,
                                      color: isDark
                                          ? AppColors.darkTextSecondary
                                          : AppColors.textSecondary,
                                    ),
                                  ),
                                ),
                              InkWell(
                                onTap: item.onSelect,
                                onHover: (hovering) {
                                  if (hovering && _selectedIndex != i) {
                                    setState(() => _selectedIndex = i);
                                  }
                                },
                                child: Container(
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 1,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? AppColors.primaryGreen.withValues(
                                            alpha: isDark ? 0.22 : 0.10,
                                          )
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        item.icon,
                                        size: 18,
                                        color: isSelected
                                            ? AppColors.primaryGreen
                                            : (isDark
                                                ? AppColors.darkTextSecondary
                                                : AppColors.textSecondary),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              item.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w600,
                                                color: isDark
                                                    ? AppColors.darkTextPrimary
                                                    : AppColors.textPrimary,
                                              ),
                                            ),
                                            Text(
                                              item.subtitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: isDark
                                                    ? AppColors
                                                        .darkTextSecondary
                                                    : AppColors.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (item.shortcut != null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? AppColors.darkSurface2
                                                : Colors.grey.shade100,
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            item.shortcut!,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w600,
                                              color: isDark
                                                  ? AppColors.darkTextSecondary
                                                  : AppColors.textSecondary,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
              Divider(
                height: 1,
                color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Text(
                      '↑↓ Navigate   ↵ Open   Esc Close',
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'Ctrl+K',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primaryGreen,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
