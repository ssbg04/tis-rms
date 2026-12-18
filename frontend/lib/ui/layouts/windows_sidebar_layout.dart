import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/constants/app_colors.dart';
import '../screens/dashboard/dashboard_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/students/students_screen.dart';
import '../screens/documents/documents_screen.dart';
import '../screens/archives/archives_screen.dart';
import '../screens/reports/reports_screen.dart';
import '../screens/users/users_screen.dart';
import '../screens/audit_trail/audit_trail_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'; // Import Riverpod
import '../providers/dashboard_provider.dart';
import '../providers/student_provider.dart' hide academicYearsProvider;
import '../providers/document_provider.dart';
import '../providers/archives_provider.dart';
import '../providers/reports_provider.dart';
import '../providers/users_provider.dart';
import '../providers/activity_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/setup_provider.dart';
import '../providers/system_settings_provider.dart';
import '../shared/dialogs/logout_dialog.dart';
import '../shared/widgets/abstract_background.dart';
import '../providers/navigation_provider.dart';
import '../providers/connected_users_provider.dart';
import '../shared/widgets/server_connection_pill.dart';
import '../shared/widgets/user_avatar.dart';
import '../shared/widgets/app_guided_tour.dart';
import '../shared/widgets/app_logo.dart';
import '../../core/services/biometric_auth_service.dart';

import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:window_manager/window_manager.dart';
import '../screens/capstone_members/capstone_members_screen.dart';
import '../screens/documentation/documentation_screen.dart';
import '../shared/dialogs/command_palette_dialog.dart';
import '../shared/dialogs/disconnected_dialog.dart';

// Dummy screen for placeholders
class PlaceholderScreen extends StatelessWidget {
  final String title;
  const PlaceholderScreen(this.title, {super.key});
  @override
  Widget build(BuildContext context) =>
      Center(child: Text(title, style: const TextStyle(fontSize: 24)));
}

class WindowsSidebarLayout extends ConsumerStatefulWidget {
  final String userRole;
  final bool initialMinimized;

  const WindowsSidebarLayout({
    super.key,
    required this.userRole,
    this.initialMinimized = false,
  });

  @override
  ConsumerState<WindowsSidebarLayout> createState() =>
      _WindowsSidebarLayoutState();
}

class _WindowsSidebarLayoutState extends ConsumerState<WindowsSidebarLayout>
    with SingleTickerProviderStateMixin {
  final Set<int> _visitedIndices = {};
  Timer? _holdTimer;
  late final AnimationController _pageTransitionController;
  late final CurvedAnimation _pageFadeCurve;
  late final CurvedAnimation _pageSlideCurve;
  late final Animation<Offset> _pageSlideAnimation;
  late bool _isMinimized;
  bool _isExitDialogOpen = false;
  List<String> _navTabLabels = const [];
  final Map<String, GlobalKey> _tourNavKeys = {};

  GlobalKey _navKeyFor(String label) =>
      _tourNavKeys.putIfAbsent(label, GlobalKey.new);

  static const List<LogicalKeyboardKey> _digitKeys = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  static const List<LogicalKeyboardKey> _numpadKeys = [
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];

  @override
  void initState() {
    super.initState();
    _isMinimized = widget.initialMinimized;
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    _pageTransitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: 1.0,
    );
    _pageFadeCurve = CurvedAnimation(
      parent: _pageTransitionController,
      curve: const Interval(0.0, 0.85, curve: Curves.easeOut),
    );
    _pageSlideCurve = CurvedAnimation(
      parent: _pageTransitionController,
      curve: Curves.easeOutCubic,
    );
    _pageSlideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.012),
      end: Offset.zero,
    ).animate(_pageSlideCurve);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      ref.read(heartbeatServiceProvider).onConnectionLost = () {
        if (mounted) {
          DisconnectedDialog.show(
            context,
            onReconnected: () {
              final activeTab = ref.read(activeTabProvider);
              _reloadTabContent(activeTab);
            },
          );
        }
      };

      final pendingBioUser = ref.read(pendingBiometricPromptUsernameProvider);
      if (pendingBioUser != null) {
        ref.read(pendingBiometricPromptUsernameProvider.notifier).state = null;
        await Future.delayed(const Duration(milliseconds: 350));
        if (!mounted) return;
        await BiometricAuthService.promptEnableIfEligible(
          context,
          ref,
          pendingBioUser,
        );
        if (!mounted) return;
        await Future.delayed(const Duration(milliseconds: 300));
      } else {
        await Future.delayed(const Duration(milliseconds: 700));
      }

      if (!mounted) return;
      final user = ref.read(authProvider).valueOrNull;
      if (user != null &&
          await GuidedTourService.shouldAutoStart(user.id) &&
          mounted) {
        _startGuidedTour(markUserId: user.id);
      }
    });
  }

  @override
  void didUpdateWidget(covariant WindowsSidebarLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialMinimized != widget.initialMinimized) {
      setState(() => _isMinimized = widget.initialMinimized);
    }
  }

  @override
  void dispose() {
    GuidedTourService.dismiss();
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    _holdTimer?.cancel();
    _pageFadeCurve.dispose();
    _pageSlideCurve.dispose();
    _pageTransitionController.dispose();
    super.dispose();
  }

  void _openCommandPalette() {
    CommandPaletteDialog.show(
      context,
      userRole: widget.userRole,
      availableTabs: _navTabLabels,
      onSelectTab: _selectTab,
      onToggleSidebar: () => setState(() => _isMinimized = !_isMinimized),
    );
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        keyboard.isMetaPressed) {
      return false;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyK) {
      _openCommandPalette();
      return true;
    }
    if (key == LogicalKeyboardKey.keyB) {
      setState(() => _isMinimized = !_isMinimized);
      return true;
    }

    int idx = _digitKeys.indexOf(key);
    if (idx == -1) {
      idx = _numpadKeys.indexOf(key);
    }
    if (idx != -1 && idx < _navTabLabels.length) {
      _selectTab(_navTabLabels[idx]);
      return true;
    }

    return false;
  }

  void _selectTab(String label) {
    HapticFeedback.selectionClick();
    ref.read(activeTabProvider.notifier).setTab(label);
    _reloadTabContent(label);
  }

  List<TourStep> _buildTourSteps(bool isAdmin) {
    return [
      const TourStep(
        id: 'welcome',
        title: 'Welcome to TIS RMS',
        description:
            'Take a quick tour of the workspace. On Windows, press Ctrl+K for Quick Search & Commands, Ctrl+1–Ctrl+8 to switch tabs, and Ctrl+B to collapse or expand the sidebar.',
        icon: Icons.waving_hand_rounded,
      ),
      TourStep(
        id: 'dashboard',
        title: 'Dashboard',
        description:
            'View live KPIs, the active school year summary, recent activity, and quick actions at a glance.',
        icon: Icons.dashboard_rounded,
        targetKey: _navKeyFor('Dashboard'),
        onBeforeStep: () => _selectTab('Dashboard'),
      ),
      TourStep(
        id: 'students',
        title: 'Students',
        description:
            'Add students manually or with OCR scanning, run bulk CSV imports, and manage grade-level enrollments.',
        icon: Icons.people_rounded,
        targetKey: _navKeyFor('Students'),
        onBeforeStep: () => _selectTab('Students'),
      ),
      TourStep(
        id: 'documents',
        title: 'Documents',
        description:
            'Browse student folders, upload with 1 Type → Auto-Match, manage the print queue, and recover files from the recycle bin.',
        icon: Icons.folder_rounded,
        targetKey: _navKeyFor('Documents'),
        onBeforeStep: () => _selectTab('Documents'),
      ),
      if (isAdmin) ...[
        TourStep(
          id: 'archives',
          title: 'Archives',
          description:
              'Access graduated and archived student records along with their historical documents.',
          icon: Icons.archive_rounded,
          targetKey: _navKeyFor('Archives'),
          onBeforeStep: () => _selectTab('Archives'),
        ),
        TourStep(
          id: 'users',
          title: 'Users',
          description:
              'Manage teacher and admin accounts, assign roles, and review activity history.',
          icon: Icons.manage_accounts_rounded,
          targetKey: _navKeyFor('Users'),
          onBeforeStep: () => _selectTab('Users'),
        ),
      ],
      TourStep(
        id: 'settings',
        title: 'Settings',
        description:
            'Customize your profile avatar, configure 2FA and session security, manage academic years, sections, and requirements, or replay this tour anytime.',
        icon: Icons.settings_rounded,
        targetKey: _navKeyFor('Settings'),
        onBeforeStep: () => _selectTab('Settings'),
      ),
    ];
  }

  void _startGuidedTour({int? markUserId}) {
    if (!mounted) return;
    if (_isMinimized) {
      setState(() => _isMinimized = false);
    }
    final isAdmin = widget.userRole == 'admin';
    GuidedTourService.start(
      context,
      steps: _buildTourSteps(isAdmin),
      onComplete: () {
        if (markUserId != null) {
          GuidedTourService.markCompleted(markUserId);
        }
      },
    );
  }

  void _reloadTabContent(String label) {
    switch (label) {
      case 'Dashboard':
        ref.invalidate(dashboardDataProvider);
        break;
      case 'Students':
        ref.read(studentViewTabProvider.notifier).state = StudentViewTab.enrolled;
        ref.read(studentEnrolledSearchProvider.notifier).state = '';
        ref.read(studentAllSearchProvider.notifier).state = '';
        ref.read(studentQueryProvider.notifier).reset();
        ref.invalidate(studentPageProvider);
        break;
      case 'Documents':
        ref.invalidate(foldersProvider);
        ref.invalidate(documentPageProvider);
        break;
      case 'Archives':
        ref.invalidate(archivePageProvider);
        break;
      case 'Reports':
        ref.invalidate(reportStatsProvider);
        ref.invalidate(academicYearsProvider);
        ref.invalidate(yearlyComparisonProvider);
        break;
      case 'Users':
        ref.read(userSearchQueryProvider.notifier).state = '';
        ref.invalidate(usersProvider);
        break;
      case 'History':
      case 'Activity History':
        ref.invalidate(activityQueryProvider);
        ref.invalidate(recentActivitiesPageProvider);
        ref.invalidate(userHistoryQueryProvider);
        ref.invalidate(userHistoryPageProvider);
        break;
      case 'Settings':
        ref.invalidate(academicYearsListProvider);
        ref.invalidate(sectionsListProvider);
        ref.invalidate(gradeLevelsListProvider);
        ref.invalidate(systemSettingsProvider);
        ref.invalidate(profileProvider);
        ref.invalidate(requirementsSettingsProvider);
        break;
    }
  }

  void _showCapstoneMembers(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const CapstoneMembersScreen()),
    );
  }

  Widget _buildNavItem(
    Map<String, Object> tab,
    bool isSelected,
    bool isCategoryHeader, {
    required bool showExpanded,
    bool isFirstItem = false,
    String? shortcutLabel,
  }) {
    final String label = tab['label'] as String;
    final String? category = tab['category'] as String?;
    final IconData icon = tab['icon'] as IconData;
    final IconData activeIcon = (tab['activeIcon'] as IconData?) ?? icon;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final primaryColor = theme.colorScheme.primary;
    final tooltipMsg = shortcutLabel != null ? '$label ($shortcutLabel)' : label;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isCategoryHeader && category != null && showExpanded)
          Padding(
            padding: EdgeInsets.only(
              left: 14,
              bottom: 4,
              top: isFirstItem ? 4 : 10,
            ),
            child: Text(
              category.toUpperCase(),
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.68),
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2.0),
          child: Tooltip(
            message: tooltipMsg,
            waitDuration: const Duration(milliseconds: 450),
            child: Material(
              key: _navKeyFor(label),
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                hoverColor: onSurface.withValues(alpha: 0.05),
                onTap: () => _selectTab(label),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  height: 38,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppColors.primaryGreen
                            .withValues(alpha: isDark ? 0.18 : 0.11)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isSelected
                          ? AppColors.primaryGreen
                              .withValues(alpha: isDark ? 0.32 : 0.22)
                          : Colors.transparent,
                      width: 1,
                    ),
                  ),
                  child: showExpanded
                      ? Row(
                          children: [
                            const SizedBox(width: 10),
                            Icon(
                              isSelected ? activeIcon : icon,
                              color: isSelected
                                  ? primaryColor
                                  : onSurface.withValues(alpha: 0.62),
                              size: 19,
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                label,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: isSelected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? primaryColor
                                      : onSurface.withValues(alpha: 0.84),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                        )
                      : Center(
                          child: Icon(
                            isSelected ? activeIcon : icon,
                            color: isSelected
                                ? primaryColor
                                : onSurface.withValues(alpha: 0.62),
                            size: 21,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final allTabs = [
      {
        'category': 'MAIN',
        'label': 'Dashboard',
        'icon': Icons.dashboard_outlined,
        'activeIcon': Icons.dashboard,
        'screen': const DashboardScreen(),
        'roles': ['admin', 'teacher'],
      },
      {
        'category': 'MAIN',
        'label': 'Students',
        'icon': Icons.people_outline,
        'activeIcon': Icons.people,
        'screen': StudentsScreen(userRole: widget.userRole),
        'roles': ['admin', 'teacher'],
      },
      {
        'category': 'MAIN',
        'label': 'Documents',
        'icon': Icons.folder_outlined,
        'activeIcon': Icons.folder,
        'screen': DocumentsScreen(userRole: widget.userRole),
        'roles': ['admin', 'teacher'],
      },
      {
        'category': 'MAIN',
        'label': 'Archives',
        'icon': Icons.archive_outlined,
        'activeIcon': Icons.archive,
        'screen': ArchivesScreen(userRole: widget.userRole),
        'roles': ['admin'],
      },
      {
        'category': 'ADMINISTRATION',
        'label': 'Reports',
        'icon': Icons.bar_chart,
        'activeIcon': Icons.bar_chart,
        'screen': ReportsScreen(userRole: widget.userRole),
        'roles': ['admin'],
      },
      {
        'category': 'ADMINISTRATION',
        'label': 'Users',
        'icon': Icons.manage_accounts_outlined,
        'activeIcon': Icons.manage_accounts,
        'screen': const UsersScreen(),
        'roles': ['admin'],
      },
      {
        'category': 'ADMINISTRATION',
        'label': 'Activity History',
        'icon': Icons.manage_history_outlined,
        'activeIcon': Icons.manage_history_rounded,
        'screen': AuditTrailScreen(userRole: widget.userRole),
        'roles': ['admin'],
      },
      {
        'category': 'ADMINISTRATION',
        'label': 'Settings',
        'icon': Icons.settings_outlined,
        'activeIcon': Icons.settings,
        'screen': SettingsScreen(userRole: widget.userRole),
        'roles': ['admin', 'teacher'],
      },
    ];
    final tabs = allTabs
        .where(
          (tab) => (tab['roles'] as List<String>).contains(widget.userRole),
        )
        .toList();
    final navTabs = tabs;
    _navTabLabels = navTabs.map((t) => t['label'] as String).toList();

    ref.listen<String>(activeTabProvider, (prev, next) {
      if (prev != next) {
        _pageTransitionController.forward(from: 0.0);
      }
    });

    ref.listen<int>(guidedTourTriggerProvider, (prev, next) {
      if (prev != null && next != prev && mounted) {
        final user = ref.read(authProvider).valueOrNull;
        _startGuidedTour(markUserId: user?.id);
      }
    });

    final activeTab = ref.watch(activeTabProvider);
    int currentIndex = tabs.indexWhere((t) => t['label'] == activeTab);
    if (currentIndex == -1) currentIndex = 0; // Fallback to Dashboard

    _visitedIndices.add(currentIndex);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;

        // If an editable text input has focus, unfocus it first before navigating
        final primaryFocus = FocusManager.instance.primaryFocus;
        if (primaryFocus != null &&
            primaryFocus.hasFocus &&
            primaryFocus.context != null) {
          final isEditable = primaryFocus.context!.widget is EditableText ||
              primaryFocus.context!
                      .findAncestorWidgetOfExactType<EditableText>() !=
                  null;
          if (isEditable) {
            primaryFocus.unfocus();
            return;
          }
        }

        if (activeTab != 'Dashboard') {
          if (ref.read(tabBackRegistryProvider).tryHandle(activeTab)) {
            return;
          }
          _selectTab('Dashboard');
          return;
        }

        if (_isExitDialogOpen) return;
        _isExitDialogOpen = true;
        try {
          final shouldExit = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              title: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
                  SizedBox(width: 10),
                  Text('Confirm Exit'),
                ],
              ),
              content: const Text('Are you sure you want to exit the app?'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text(
                    'CANCEL',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text(
                    'EXIT',
                    style: TextStyle(
                      color: Colors.redAccent,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          );

          if (shouldExit == true) {
            SystemNavigator.pop();
          }
        } finally {
          if (mounted) {
            _isExitDialogOpen = false;
          }
        }
      },
      child: Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: Column(
            children: [
              if (!kIsWeb &&
                  (Platform.isWindows || Platform.isLinux || Platform.isMacOS))
                SizedBox(
                  height: 32,
                  child: WindowCaption(
                    brightness: Brightness.dark,
                    backgroundColor: AppColors.primaryGreen,
                    title: const Text(
                      'TIS RMS',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Row(
                  children: [
                    // Minimalist Collapsible Windows Sidebar
                    RepaintBoundary(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOutCubic,
                        width: _isMinimized ? 68 : 248,
                        clipBehavior: Clip.hardEdge,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          border: Border(
                            right: BorderSide(
                              color: Theme.of(context).dividerColor,
                              width: 1,
                            ),
                          ),
                        ),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final showExpanded =
                                !_isMinimized && constraints.maxWidth >= 190;
                            return Column(
                              children: [
                                _buildSidebarHeader(context, showExpanded),
                                _buildQuickSearchButton(context, showExpanded),
                                const SizedBox(height: 4),
                                Expanded(
                                  child: ListView.builder(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    itemCount: navTabs.length,
                                    itemBuilder: (context, index) {
                                      final tab = navTabs[index];
                                      final isSelected =
                                          tab['label'] ==
                                          tabs[currentIndex]['label'];
                                      final isCategoryHeader =
                                          index == 0 ||
                                          navTabs[index - 1]['category'] !=
                                              tab['category'];
                                        return _buildNavItem(
                                          tab,
                                          isSelected,
                                          isCategoryHeader,
                                          showExpanded: showExpanded,
                                          isFirstItem: index == 0,
                                          shortcutLabel: 'Ctrl+${index + 1}',
                                        );
                                    },
                                  ),
                                ),
                                _buildSidebarFooter(
                                  context,
                                  showExpanded,
                                  activeTab,
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),

                    // ==========================================
                    // MAIN CONTENT AREA
                    // ==========================================
                    Expanded(
                      child: AbstractBackground(
                        child: FadeTransition(
                          opacity: _pageFadeCurve,
                          child: SlideTransition(
                            position: _pageSlideAnimation,
                            child: RepaintBoundary(
                              child: IndexedStack(
                                index: currentIndex,
                                children: tabs.asMap().entries.map((entry) {
                                  return _visitedIndices.contains(entry.key)
                                      ? entry.value['screen'] as Widget
                                      : const SizedBox.shrink();
                                }).toList(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    );
  }

  Widget _buildQuickSearchButton(BuildContext context, bool showExpanded) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextSecondary : AppColors.textSecondary;
    final fill = isDark ? AppColors.darkSurface2 : const Color(0xFFF3F5F4);
    final border = isDark ? AppColors.darkBorder : Colors.grey.shade300;

    if (!showExpanded) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Tooltip(
          message: 'Quick Search (Ctrl+K)',
          waitDuration: const Duration(milliseconds: 300),
          child: Material(
            color: fill,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              onTap: _openCommandPalette,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 40,
                height: 36,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: border),
                ),
                child: Icon(Icons.search_rounded, size: 18, color: muted),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Material(
        color: fill,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          onTap: _openCommandPalette,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: border),
            ),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 16, color: muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Quick search…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: border),
                  ),
                  child: Text(
                    'Ctrl+K',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarHeader(BuildContext context, bool showExpanded) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    if (!showExpanded) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Tooltip(
            message: 'Expand Sidebar (Ctrl+B)',
            waitDuration: const Duration(milliseconds: 300),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                hoverColor: onSurface.withValues(alpha: 0.08),
                onTap: () => setState(() => _isMinimized = false),
                child: SizedBox(
                  width: 38,
                  height: 38,
                  child: Icon(
                    Icons.view_sidebar_outlined,
                    color: onSurface.withValues(alpha: 0.8),
                    size: 21,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeYear = ref.watch(
      dashboardKpisProvider.select((a) => a.valueOrNull?.activeAcademicYear),
    );
    final cleanYear = (activeYear ?? '')
        .replaceAll(RegExp(r'^(s\.?y\.?\s*)', caseSensitive: false), '')
        .trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              GestureDetector(
                onLongPressStart: (_) {
                  _holdTimer = Timer(const Duration(seconds: 3), () {
                    _showCapstoneMembers(context);
                  });
                },
                onLongPressEnd: (_) => _holdTimer?.cancel(),
                onLongPressCancel: () => _holdTimer?.cancel(),
                child: const AppLogo(
                  width: 28,
                  height: 28,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'TIS RMS',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: onSurface,
                    letterSpacing: 0.9,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Tooltip(
                message: 'Collapse Sidebar (Ctrl+B)',
                waitDuration: const Duration(milliseconds: 300),
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    hoverColor: onSurface.withValues(alpha: 0.08),
                    onTap: () => setState(() => _isMinimized = true),
                    child: SizedBox(
                      width: 30,
                      height: 30,
                      child: Icon(
                        Icons.view_sidebar_outlined,
                        color: onSurface.withValues(alpha: 0.65),
                        size: 19,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (cleanYear.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.primaryGreen.withValues(
                  alpha: isDark ? 0.16 : 0.09,
                ),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: AppColors.primaryGreen.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.calendar_today_rounded,
                    size: 11,
                    color: isDark
                        ? AppColors.primaryGreenLight
                        : AppColors.primaryGreen,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'S.Y. $cleanYear',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isDark
                          ? AppColors.primaryGreenLight
                          : AppColors.primaryGreen,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  ({String fullName, String initials, String? avatarUrl}) _watchUserIdentity(
    WidgetRef ref,
  ) {
    final user = ref.watch(authProvider).valueOrNull;
    final fullName = user?.fullName ?? 'Unknown User';
    final initials =
        user != null && user.firstName.isNotEmpty && user.lastName.isNotEmpty
            ? '${user.firstName[0]}${user.lastName[0]}'.toUpperCase()
            : 'SA';
    return (fullName: fullName, initials: initials, avatarUrl: user?.avatarUrl);
  }

  Widget _buildSidebarFooter(
    BuildContext context,
    bool showExpanded,
    String activeTab,
  ) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(height: 1, color: Theme.of(context).dividerColor),
        if (showExpanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final identity = _watchUserIdentity(ref);
                      return Row(
                        children: [
                          UserAvatar(
                            avatarUrl: identity.avatarUrl,
                            initials: identity.initials,
                            radius: 17,
                            backgroundColor: AppColors.primaryGreen,
                            textColor: Colors.white,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  identity.fullName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                    color: onSurface,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                                const ServerConnectionInline(),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: 2),
                Tooltip(
                  message: 'User Guide & Documentation',
                  waitDuration: const Duration(milliseconds: 300),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      hoverColor: onSurface.withValues(alpha: 0.08),
                      onTap: () => DocumentationScreen.open(context),
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: Icon(
                          Icons.menu_book_outlined,
                          size: 17,
                          color: onSurface.withValues(alpha: 0.62),
                        ),
                      ),
                    ),
                  ),
                ),
                Tooltip(
                  message: 'Logout',
                  waitDuration: const Duration(milliseconds: 300),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      hoverColor: onSurface.withValues(alpha: 0.08),
                      onTap: () => showLogoutConfirmationDialog(context),
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: Icon(
                          Icons.logout_rounded,
                          size: 17,
                          color: onSurface.withValues(alpha: 0.62),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: 'User Guide & Documentation',
                  waitDuration: const Duration(milliseconds: 300),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      hoverColor: onSurface.withValues(alpha: 0.08),
                      onTap: () => DocumentationScreen.open(context),
                      child: SizedBox(
                        width: 44,
                        height: 34,
                        child: Icon(
                          Icons.menu_book_outlined,
                          size: 18,
                          color: onSurface.withValues(alpha: 0.62),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Consumer(
                  builder: (context, ref, _) {
                    final identity = _watchUserIdentity(ref);
                    final status = ref.watch(serverConnectionStatusProvider);
                    final (statusColor, statusLabel) = switch (status) {
                      ServerConnectionStatus.connected => (
                        const Color(0xFF10B981),
                        'Connected',
                      ),
                      ServerConnectionStatus.reconnecting => (
                        const Color(0xFFF59E0B),
                        'Reconnecting...',
                      ),
                      ServerConnectionStatus.offline => (
                        const Color(0xFFEF4444),
                        'Offline',
                      ),
                    };
                    final isOffline =
                        status == ServerConnectionStatus.offline;
                    return Tooltip(
                      message:
                          '${identity.fullName} (${widget.userRole.toUpperCase()}) • Server: $statusLabel',
                      waitDuration: const Duration(milliseconds: 300),
                      child: Material(
                        color: Colors.transparent,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: isOffline
                              ? () => ref
                                    .read(heartbeatServiceProvider)
                                    .checkNow()
                              : null,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              UserAvatar(
                                avatarUrl: identity.avatarUrl,
                                initials: identity.initials,
                                radius: 17,
                                backgroundColor: AppColors.primaryGreen,
                                textColor: Colors.white,
                              ),
                              Positioned(
                                right: -1,
                                bottom: -1,
                                child: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: statusColor,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.surface,
                                      width: 1.8,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 6),
                Tooltip(
                  message: 'Logout',
                  waitDuration: const Duration(milliseconds: 300),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      hoverColor: onSurface.withValues(alpha: 0.08),
                      onTap: () => showLogoutConfirmationDialog(context),
                      child: SizedBox(
                        width: 44,
                        height: 34,
                        child: Icon(
                          Icons.logout_rounded,
                          size: 18,
                          color: onSurface.withValues(alpha: 0.62),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
