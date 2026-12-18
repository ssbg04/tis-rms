import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_sizes.dart';
import '../../shared/inputs/app_text_field.dart';
import '../../shared/buttons/primary_button.dart';
import '../../shared/widgets/app_error_state.dart';
import '../../shared/widgets/app_guided_tour.dart';
import '../../shared/widgets/user_avatar.dart';
import '../../providers/users_provider.dart';
import '../../providers/setup_provider.dart';
import '../../providers/system_settings_provider.dart';
import '../../providers/auth_provider.dart';
import '../../../domain/entities/setup_models.dart';
import '../../../domain/entities/system_user.dart';
import '../../providers/student_provider.dart';
import '../../shared/dialogs/error_dialog.dart';
import '../../shared/dialogs/success_dialog.dart';
import '../../shared/modals/custom_modal.dart';
import 'widgets/academic_graduation_section.dart';
import 'widgets/bulk_academic_import_modal.dart';
import 'widgets/section_roster_modal.dart';

// Fixed grade levels 7-12 — no backend management needed
const List<int> kGradeLevels = [7, 8, 9, 10, 11, 12];

// ============================================================
// TEACHER MANAGEMENT MODAL (entry point — replaces full screen)
// ============================================================
class TeacherManagementModal extends ConsumerStatefulWidget {
  final int initialTabIndex;

  const TeacherManagementModal({super.key, this.initialTabIndex = 0});

  static void open(BuildContext context, {int initialTabIndex = 0}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TeacherManagementModal(initialTabIndex: initialTabIndex),
      ),
    );
  }

  @override
  ConsumerState<TeacherManagementModal> createState() =>
      _TeacherManagementModalState();
}

class _TeacherManagementModalState extends ConsumerState<TeacherManagementModal>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  Timer? _pollingTimer;
  bool _unassignedOnly = false;

  // Interactive mini-tour target keys
  final GlobalKey _tourManageYearsKey = GlobalKey();
  final GlobalKey _tourAddSectionKey = GlobalKey();
  final GlobalKey _tourUnassignedKpiKey = GlobalKey();
  final GlobalKey _tourSectionGridKey = GlobalKey();
  final GlobalKey _tourAdvisersTabKey = GlobalKey();
  final GlobalKey _tourGraduationTabKey = GlobalKey();

  // Tab indices: 0=Academic Structure, 1=Teacher Advisers, 2=Graduation & Archiving
  static const int _tabCount = 3;

  void _startAcademicTour({int? markUserId}) {
    if (!mounted) return;
    final steps = <TourStep>[
      TourStep(
        id: 'academic_manage_years',
        title: '1. Academic Years',
        description:
            'Select or manage school years (2019–Present are pre-filled; activate the current year here).',
        icon: Icons.date_range_outlined,
        targetKey: _tourManageYearsKey,
        onBeforeStep: () => _tabController.animateTo(0),
      ),
      TourStep(
        id: 'academic_add_section',
        title: '2. Add Sections or Bulk Import',
        description:
            'Create sections one by one or paste/upload a CSV to set up all grade levels at once.',
        icon: Icons.add_box_outlined,
        targetKey: _tourAddSectionKey,
        onBeforeStep: () => _tabController.animateTo(0),
      ),
      TourStep(
        id: 'academic_unassigned_kpi',
        title: '3. Track Unassigned Sections',
        description:
            'Tap the orange Unassigned KPI card anytime to filter directly to sections without an adviser.',
        icon: Icons.warning_amber_rounded,
        targetKey: _tourUnassignedKpiKey,
        onBeforeStep: () => _tabController.animateTo(0),
      ),
      TourStep(
        id: 'academic_section_grid',
        title: '4. Quick-Assign Adviser on Card',
        description:
            'Click the adviser badge on any section card to assign or change its teacher in one tap.',
        icon: Icons.how_to_reg_outlined,
        targetKey: _tourSectionGridKey,
        onBeforeStep: () => _tabController.animateTo(0),
      ),
      TourStep(
        id: 'academic_advisers_tab',
        title: '5. Teacher Advisers',
        description:
            'Click Sections on any teacher card to assign multiple sections and toggle Current Year Only vs All Years.',
        icon: Icons.badge_outlined,
        targetKey: _tourAdvisersTabKey,
        onBeforeStep: () => _tabController.animateTo(1),
      ),
      TourStep(
        id: 'academic_graduation_tab',
        title: '6. Graduation & Archiving',
        description:
            'Promote or graduate Grade 10 & Grade 12 classes and archive end-of-year records.',
        icon: Icons.school_outlined,
        targetKey: _tourGraduationTabKey,
        onBeforeStep: () => _tabController.animateTo(2),
      ),
    ];

    GuidedTourService.start(
      context,
      steps: steps,
      onComplete: () {
        if (markUserId != null) {
          GuidedTourService.markCompleted(
            markUserId,
            scope: 'academic_management',
          );
        }
      },
    );
  }

  Future<void> _maybeAutoStartTour() async {
    await Future.delayed(const Duration(milliseconds: 700));
    if (!mounted || GuidedTourService.isRunning) return;
    final user = ref.read(authProvider).value;
    if (user == null) return;
    final shouldStart = await GuidedTourService.shouldAutoStart(
      user.id,
      scope: 'academic_management',
    );
    if (!mounted || !shouldStart || GuidedTourService.isRunning) return;
    _startAcademicTour(markUserId: user.id);
  }

  void _onUnassignedKpiTap() {
    setState(() {
      if (_tabController.index != 0) {
        _tabController.animateTo(0);
        _unassignedOnly = true;
      } else {
        _unassignedOnly = !_unassignedOnly;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: _tabCount,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 2),
    );

    // Initial fetch
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshData();
      _maybeAutoStartTour();
    });

    // Polling every 5 seconds (skipped on Web to avoid main-thread JSON stutter)
    if (!kIsWeb) {
      _pollingTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (mounted && ref.read(authProvider).value != null) {
          _refreshData();
        }
      });
    }
  }

  void _refreshData() {
    ref.invalidate(usersProvider);
    ref.invalidate(academicYearsListProvider);
    ref.invalidate(sectionsListProvider);
    ref.invalidate(gradeLevelsListProvider);
    ref.invalidate(systemSettingsProvider);
  }

  @override
  void dispose() {
    GuidedTourService.dismiss();
    _pollingTimer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isNarrow = screenSize.width < 720;
    final isMobile =
        isNarrow || Theme.of(context).platform == TargetPlatform.android;

    final sectionsAsync = ref.watch(sectionsListProvider);
    final usersAsync = ref.watch(usersProvider);

    final allSections = sectionsAsync.value ?? [];
    final allUsers = usersAsync.value ?? [];
    final teachers = allUsers.where((u) => u.role == 'teacher' && u.isActive).toList();

    final totalSections = allSections.length;
    final assignedSections = allSections.where((s) => s.teacherId != null).length;
    final unassignedSections = totalSections - assignedSections;
    final totalTeachers = teachers.length;

    final content = Column(
      children: [
        _buildKpiBanner(
          totalSections: totalSections,
          assignedSections: assignedSections,
          unassignedSections: unassignedSections,
          totalTeachers: totalTeachers,
          isDark: isDark,
          isNarrow: isNarrow,
        ),
        _buildTabBar(isNarrow),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _AcademicStructureTab(
                unassignedOnly: _unassignedOnly,
                onToggleUnassignedOnly: () =>
                    setState(() => _unassignedOnly = !_unassignedOnly),
                tourManageYearsKey: _tourManageYearsKey,
                tourAddSectionKey: _tourAddSectionKey,
                tourSectionGridKey: _tourSectionGridKey,
              ),
              const _TeacherAdvisersTab(),
              SingleChildScrollView(
                padding: EdgeInsets.all(isMobile ? 16 : 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: const AcademicGraduationSection(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
      backgroundColor: isDark ? AppColors.darkPageBackground : const Color(0xFFF8F9FA),
      appBar: AppBar(
        backgroundColor: isDark ? AppColors.darkSurfaceCard : AppColors.primaryGreen,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          'Academic & Class Management',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        actions: [
          GuidedTourHelpButton(
            onPressed: () => _startAcademicTour(),
            color: Colors.white,
            tooltip: 'Academic Management Guide',
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: _refreshData,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: content,
          ),
        ),
      ),
        ),
      ),
    );
  }

  Widget _buildKpiBanner({
    required int totalSections,
    required int assignedSections,
    required int unassignedSections,
    required int totalTeachers,
    required bool isDark,
    required bool isNarrow,
  }) {
    if (isNarrow) {
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurfaceCard : Colors.white,
          border: Border(
            bottom: BorderSide(
              color: isDark ? AppColors.darkBorder : const Color(0xFFE9ECEF),
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: _compactKpiPill(
                label: 'Sections',
                value: '$totalSections',
                icon: Icons.meeting_room_outlined,
                color: const Color(0xFF0284C7),
                isDark: isDark,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _compactKpiPill(
                label: 'Assigned',
                value: '$assignedSections',
                icon: Icons.how_to_reg_outlined,
                color: AppColors.primaryGreen,
                isDark: isDark,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: KeyedSubtree(
                key: _tourUnassignedKpiKey,
                child: _compactKpiPill(
                  label: 'Unassigned',
                  value: '$unassignedSections',
                  icon: Icons.warning_amber_rounded,
                  color: (unassignedSections > 0 || _unassignedOnly)
                      ? const Color(0xFFD97706)
                      : Colors.grey,
                  isDark: isDark,
                  isAlert: unassignedSections > 0,
                  isActive: _unassignedOnly,
                  onTap: _onUnassignedKpiTap,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final unassignedAccent = (unassignedSections > 0 || _unassignedOnly)
        ? const Color(0xFFD97706)
        : Colors.grey;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.darkBorder : const Color(0xFFE9ECEF),
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _kpiCard(
              label: 'Total Sections',
              value: '$totalSections',
              icon: Icons.meeting_room_outlined,
              iconColor: const Color(0xFF0284C7),
              bgColor: const Color(0xFF0284C7).withValues(alpha: isDark ? 0.16 : 0.1),
              isDark: isDark,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _kpiCard(
              label: 'Assigned Advisers',
              value: '$assignedSections',
              icon: Icons.how_to_reg_outlined,
              iconColor: AppColors.primaryGreen,
              bgColor: AppColors.primaryGreen.withValues(alpha: isDark ? 0.16 : 0.1),
              isDark: isDark,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: KeyedSubtree(
              key: _tourUnassignedKpiKey,
              child: _kpiCard(
                label: 'Unassigned',
                value: '$unassignedSections',
                icon: Icons.warning_amber_rounded,
                iconColor: unassignedAccent,
                bgColor: (unassignedSections > 0 || _unassignedOnly)
                    ? const Color(0xFFD97706).withValues(alpha: isDark ? 0.2 : 0.14)
                    : (isDark ? AppColors.darkSurface2 : const Color(0xFFF1F3F5)),
                isDark: isDark,
                isAlert: unassignedSections > 0,
                isActive: _unassignedOnly,
                onTap: _onUnassignedKpiTap,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _kpiCard(
              label: 'Active Teachers',
              value: '$totalTeachers',
              icon: Icons.person_outline_rounded,
              iconColor: const Color(0xFF7C3AED),
              bgColor: const Color(0xFF7C3AED).withValues(alpha: isDark ? 0.16 : 0.1),
              isDark: isDark,
            ),
          ),
        ],
      ),
    );
  }

  Widget _compactKpiPill({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    required bool isDark,
    bool isAlert = false,
    bool isActive = false,
    VoidCallback? onTap,
  }) {
    final pill = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
      decoration: BoxDecoration(
        color: isActive
            ? color.withValues(alpha: isDark ? 0.26 : 0.15)
            : (isAlert
                ? color.withValues(alpha: isDark ? 0.16 : 0.08)
                : (isDark ? AppColors.darkSurface2 : const Color(0xFFF8F9FA))),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive
              ? color
              : (isAlert
                  ? color.withValues(alpha: 0.4)
                  : (isDark ? AppColors.darkBorder : const Color(0xFFE9ECEF))),
          width: isActive ? 1.6 : 1,
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: (isAlert || isActive)
                    ? color
                    : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
              ),
            ),
            const SizedBox(width: 3),
            Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                color: isActive
                    ? (isDark ? Colors.white : color)
                    : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );

    if (onTap == null) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: pill,
      ),
    );
  }

  Widget _kpiCard({
    required String label,
    required String value,
    required IconData icon,
    required Color iconColor,
    required Color bgColor,
    required bool isDark,
    bool isAlert = false,
    bool isActive = false,
    VoidCallback? onTap,
  }) {
    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: isActive
            ? iconColor.withValues(alpha: isDark ? 0.2 : 0.1)
            : (isDark ? AppColors.darkSurface2 : const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive
              ? iconColor
              : (isAlert
                  ? iconColor.withValues(alpha: 0.4)
                  : (isDark ? AppColors.darkBorder : const Color(0xFFE2E8F0))),
          width: isActive ? 1.8 : 1,
        ),
        boxShadow: isActive
            ? [
                BoxShadow(
                  color: iconColor.withValues(alpha: isDark ? 0.22 : 0.16),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, size: 18, color: iconColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: (isAlert || isActive)
                        ? iconColor
                        : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                    color: isActive
                        ? (isDark ? Colors.white : iconColor)
                        : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null)
            Icon(
              isActive ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
              size: 15,
              color: isActive
                  ? iconColor
                  : (isDark ? AppColors.darkTextMuted : Colors.grey.shade400),
            ),
        ],
      ),
    );

    if (onTap == null) return card;
    return Tooltip(
      message: isActive
          ? 'Filtering unassigned sections (click to show all)'
          : 'Click to filter unassigned sections',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: card,
        ),
      ),
    );
  }

  Widget _buildTabBar(bool isNarrow) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 12 : 20,
        vertical: isNarrow ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.darkBorder : const Color(0xFFE9ECEF),
          ),
        ),
      ),
      child: Container(
        height: isNarrow ? 38 : 44,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurface2 : const Color(0xFFF1F3F5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: TabBar(
          controller: _tabController,
          indicator: BoxDecoration(
            color: isDark ? AppColors.darkSurfaceCard : Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          indicatorSize: TabBarIndicatorSize.tab,
          dividerColor: Colors.transparent,
          labelColor: AppColors.primaryGreen,
          unselectedLabelColor: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
          labelPadding: EdgeInsets.symmetric(horizontal: isNarrow ? 6 : 12),
          labelStyle: TextStyle(
            fontSize: isNarrow ? 11.5 : 13,
            fontWeight: FontWeight.bold,
          ),
          tabs: [
            Tab(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.account_tree_outlined, size: isNarrow ? 14 : 16),
                    SizedBox(width: isNarrow ? 4 : 8),
                    Text(isNarrow ? 'Structure' : 'Academic Structure'),
                  ],
                ),
              ),
            ),
            Tab(
              key: _tourAdvisersTabKey,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.badge_outlined, size: isNarrow ? 14 : 16),
                    SizedBox(width: isNarrow ? 4 : 8),
                    Text(isNarrow ? 'Advisers' : 'Teacher Advisers'),
                  ],
                ),
              ),
            ),
            Tab(
              key: _tourGraduationTabKey,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.school_outlined, size: isNarrow ? 14 : 16),
                    SizedBox(width: isNarrow ? 4 : 8),
                    Text(isNarrow ? 'Graduation' : 'Graduation & Archiving'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// TEACHER ADVISERS TAB
// ============================================================
enum _TeacherFilter { all, assigned, unassigned }

class _TeacherAdvisersTab extends ConsumerStatefulWidget {
  const _TeacherAdvisersTab();

  @override
  ConsumerState<_TeacherAdvisersTab> createState() => _TeacherAdvisersTabState();
}

class _TeacherAdvisersTabState extends ConsumerState<_TeacherAdvisersTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  _TeacherFilter _teacherFilter = _TeacherFilter.all;
  bool _currentYearOnly = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshAdvisers() async {
    ref.invalidate(usersProvider);
    ref.invalidate(sectionsListProvider);
    ref.invalidate(academicYearsListProvider);
    try {
      await Future.wait([
        ref.refresh(usersProvider.future),
        ref.refresh(sectionsListProvider.future),
      ]);
    } catch (_) {}
  }

  Widget _buildFilterChip({
    required _TeacherFilter filter,
    required String label,
    required bool isSelected,
    required bool isDark,
    Color? activeColor,
  }) {
    final color = activeColor ?? AppColors.primaryGreen;
    return InkWell(
      onTap: () => setState(() => _teacherFilter = filter),
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: isDark ? 0.25 : 0.12)
              : (isDark ? AppColors.darkSurface2 : const Color(0xFFF1F3F5)),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? color : (isDark ? AppColors.darkBorder : Colors.grey.shade300),
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color: isSelected
                ? (isDark ? Colors.white : color)
                : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
          ),
        ),
      ),
    );
  }

  Widget _buildYearScopeChip({required bool isDark, required bool hasActiveYear}) {
    final isActive = _currentYearOnly;
    const color = Color(0xFF0284C7);
    return Tooltip(
      message: isActive
          ? 'Showing active academic year sections only (click for all years)'
          : 'Showing sections across all years (click for current year only)',
      child: InkWell(
        onTap: hasActiveYear
            ? () => setState(() => _currentYearOnly = !_currentYearOnly)
            : null,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: isActive
                ? color.withValues(alpha: isDark ? 0.24 : 0.12)
                : (isDark ? AppColors.darkSurface2 : const Color(0xFFF1F3F5)),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isActive
                  ? color
                  : (isDark ? AppColors.darkBorder : Colors.grey.shade300),
              width: isActive ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isActive ? Icons.event_available_rounded : Icons.history_rounded,
                size: 13,
                color: isActive
                    ? (isDark ? Colors.white : color)
                    : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
              ),
              const SizedBox(width: 5),
              Text(
                isActive ? 'Current Year Only' : 'All Years',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                  color: isActive
                      ? (isDark ? Colors.white : color)
                      : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(usersProvider);
    final sectionsAsync = ref.watch(sectionsListProvider);
    final yearsAsync = ref.watch(academicYearsListProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return usersAsync.when(
      data: (users) {
        final teachers = users.where((u) => u.role == 'teacher' && u.isActive).toList();
        if (teachers.isEmpty) {
          return RefreshIndicator(
            onRefresh: _refreshAdvisers,
            color: AppColors.primaryGreen,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: SizedBox(
                height: 360,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.people_outline,
                        size: 64,
                        color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'No active teachers found.',
                        style: TextStyle(
                          color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Create teachers in User Settings.',
                        style: TextStyle(
                          color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        final allSections = sectionsAsync.value ?? [];
        final years = yearsAsync.value ?? [];
        final activeYearIds = years
            .where((y) => y.status == 'active')
            .map((y) => y.id)
            .toSet();
        final scopedSections = (_currentYearOnly && activeYearIds.isNotEmpty)
            ? allSections.where((s) => activeYearIds.contains(s.academicYearId)).toList()
            : allSections;

        final assignedTeacherIds = scopedSections.map((s) => s.teacherId).whereType<int>().toSet();
        final assignedCount = teachers.where((t) => assignedTeacherIds.contains(t.id)).length;
        final unassignedCount = teachers.length - assignedCount;

        final filteredTeachers = teachers.where((t) {
          if (_teacherFilter == _TeacherFilter.assigned && !assignedTeacherIds.contains(t.id)) {
            return false;
          }
          if (_teacherFilter == _TeacherFilter.unassigned && assignedTeacherIds.contains(t.id)) {
            return false;
          }
          if (_searchQuery.isEmpty) return true;
          final q = _searchQuery.toLowerCase();
          final text = '${t.firstName} ${t.lastName} ${t.username}'.toLowerCase();
          return text.contains(q);
        }).toList();

        final searchField = SizedBox(
          height: 38,
          child: AppTextField(
            controller: _searchController,
            hintText: 'Search teacher name or @username...',
            prefixIcon: Icons.search,
            showClearButton: true,
            style: const TextStyle(fontSize: 13),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
            onChanged: (val) => setState(() => _searchQuery = val.trim()),
          ),
        );

        final filterChips = <Widget>[
          _buildFilterChip(
            filter: _TeacherFilter.all,
            label: 'All (${teachers.length})',
            isSelected: _teacherFilter == _TeacherFilter.all,
            isDark: isDark,
          ),
          _buildFilterChip(
            filter: _TeacherFilter.assigned,
            label: 'Assigned ($assignedCount)',
            isSelected: _teacherFilter == _TeacherFilter.assigned,
            isDark: isDark,
            activeColor: AppColors.primaryGreen,
          ),
          _buildFilterChip(
            filter: _TeacherFilter.unassigned,
            label: 'Unassigned ($unassignedCount)',
            isSelected: _teacherFilter == _TeacherFilter.unassigned,
            isDark: isDark,
            activeColor: Colors.amber.shade700,
          ),
          _buildYearScopeChip(
            isDark: isDark,
            hasActiveYear: activeYearIds.isNotEmpty,
          ),
        ];

        return Column(
          children: [
            // Search & Filter Header
            Container(
              color: isDark ? AppColors.darkSurfaceCard : Colors.white,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 860) {
                    return Row(
                      children: [
                        Expanded(child: searchField),
                        const SizedBox(width: 12),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: filterChips,
                        ),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      searchField,
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (int i = 0; i < filterChips.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              filterChips[i],
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            const Divider(height: 1),
            // Teachers Responsive Grid
            Expanded(
              child: filteredTeachers.isEmpty
                  ? RefreshIndicator(
                      onRefresh: _refreshAdvisers,
                      color: AppColors.primaryGreen,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: SizedBox(
                          height: 280,
                          child: Center(
                            child: Text(
                              _searchQuery.isNotEmpty
                                  ? 'No teachers match "$_searchQuery"'
                                  : 'No teachers match the selected filter.',
                              style: TextStyle(
                                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _refreshAdvisers,
                      color: AppColors.primaryGreen,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isDesktop = constraints.maxWidth >= 860;
                          final int crossAxisCount = isDesktop ? 2 : 1;
                          final int rowCount = (filteredTeachers.length / crossAxisCount).ceil();
                          const double spacing = 12;

                          return ListView.builder(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: EdgeInsets.all(isDesktop ? 20 : AppSizes.p16),
                            itemCount: rowCount,
                            itemBuilder: (context, rowIndex) {
                              final startIndex = rowIndex * crossAxisCount;
                              return Padding(
                                padding: EdgeInsets.only(
                                  bottom: rowIndex < rowCount - 1 ? spacing : 0,
                                ),
                                child: IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: List.generate(crossAxisCount, (colIndex) {
                                      final itemIndex = startIndex + colIndex;
                                      final hasLeftGap = colIndex > 0;
                                      if (itemIndex >= filteredTeachers.length) {
                                        return Expanded(
                                          child: Padding(
                                            padding: EdgeInsets.only(
                                              left: hasLeftGap ? spacing : 0,
                                            ),
                                            child: const SizedBox.shrink(),
                                          ),
                                        );
                                      }
                                      final teacher = filteredTeachers[itemIndex];
                                      final teacherSections = scopedSections
                                          .where((s) => s.teacherId == teacher.id)
                                          .toList()
                                        ..sort((a, b) {
                                          final aActive = activeYearIds.contains(a.academicYearId) ? 0 : 1;
                                          final bActive = activeYearIds.contains(b.academicYearId) ? 0 : 1;
                                          if (aActive != bActive) return aActive.compareTo(bActive);
                                          return a.gradeLevel.compareTo(b.gradeLevel);
                                        });
                                      return Expanded(
                                        child: Padding(
                                          padding: EdgeInsets.only(
                                            left: hasLeftGap ? spacing : 0,
                                          ),
                                          child: _TeacherCard(
                                            teacher: teacher,
                                            assignedSections: teacherSections,
                                            activeYearIds: activeYearIds,
                                            currentYearOnly: _currentYearOnly,
                                          ),
                                        ),
                                      );
                                    }),
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: AppErrorState.fromError(error: e, onRetry: () => ref.invalidate(usersProvider))),
    );
  }
}

class _TeacherCard extends StatefulWidget {
  final SystemUser teacher;
  final List<SectionModel> assignedSections;
  final Set<int> activeYearIds;
  final bool currentYearOnly;

  const _TeacherCard({
    required this.teacher,
    required this.assignedSections,
    required this.activeYearIds,
    required this.currentYearOnly,
  });

  @override
  State<_TeacherCard> createState() => _TeacherCardState();
}

class _TeacherCardState extends State<_TeacherCard> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sections = widget.assignedSections;
    const maxVisible = 2;
    final hasOverflow = sections.length > maxVisible;
    final displayed = (_isExpanded || !hasOverflow)
        ? sections
        : sections.take(maxVisible).toList();
    final overflowCount = sections.length - maxVisible;

    return Material(
      color: isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite,
      borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
        onTap: () => showDialog(
          context: context,
          builder: (_) => TeacherDetailModal(teacher: widget.teacher),
        ),
        child: Container(
          padding: const EdgeInsets.all(AppSizes.p12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
            border: Border.all(color: isDark ? AppColors.darkBorder : Colors.grey.shade200),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  UserAvatar(
                    avatarUrl: widget.teacher.avatarUrl,
                    initials: widget.teacher.initials,
                    radius: 19,
                    backgroundColor:
                        AppColors.primaryGreen.withValues(alpha: 0.12),
                    textColor: AppColors.primaryGreen,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${widget.teacher.lastName}, ${widget.teacher.firstName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: isDark
                                ? AppColors.darkTextPrimary
                                : AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '@${widget.teacher.username}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primaryGreen,
                      side: BorderSide(
                        color: AppColors.primaryGreen
                            .withValues(alpha: isDark ? 0.4 : 0.25),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) =>
                          TeacherSectionsModal(teacher: widget.teacher),
                    ),
                    icon: const Icon(Icons.edit_note, size: 15),
                    label: const Text(
                      'Sections',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Assigned Sections Chips (full card width)
              if (sections.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ...displayed.map((s) {
                      final isActiveYear = widget.activeYearIds.isEmpty ||
                          widget.activeYearIds.contains(s.academicYearId);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: isActiveYear
                              ? AppColors.primaryGreen
                                  .withValues(alpha: isDark ? 0.18 : 0.08)
                              : (isDark
                                  ? AppColors.darkSurface2
                                  : const Color(0xFFF1F5F9)),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isActiveYear
                                ? AppColors.primaryGreen
                                    .withValues(alpha: isDark ? 0.35 : 0.25)
                                : (isDark
                                    ? AppColors.darkBorder
                                    : const Color(0xFFCBD5E1)),
                          ),
                        ),
                        child: Text(
                          'G${s.gradeLevel} · ${s.name}${s.academicYearRange != null ? ' (${s.academicYearRange})' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight:
                                isActiveYear ? FontWeight.w600 : FontWeight.w500,
                            color: isActiveYear
                                ? (isDark
                                    ? AppColors.darkTextPrimary
                                    : AppColors.primaryGreen)
                                : (isDark
                                    ? AppColors.darkTextMuted
                                    : const Color(0xFF64748B)),
                          ),
                        ),
                      );
                    }),
                    if (hasOverflow)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => setState(() => _isExpanded = !_isExpanded),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkSurface2
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isDark
                                  ? AppColors.darkBorder
                                  : Colors.grey.shade300,
                            ),
                          ),
                          child: Text(
                            _isExpanded ? 'Show less' : '+$overflowCount more',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: isDark
                                  ? AppColors.darkTextSecondary
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ),
                      ),
                  ],
                )
              else
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkSurface2
                        : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    widget.currentYearOnly
                        ? 'No sections in active year'
                        : 'No sections assigned',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark
                          ? AppColors.darkTextMuted
                          : Colors.grey.shade500,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// TEACHER DETAIL MODAL
// ============================================================
class TeacherDetailModal extends ConsumerWidget {
  final SystemUser teacher;
  const TeacherDetailModal({super.key, required this.teacher});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final teacherSecsAsync = ref.watch(teacherSectionsProvider(teacher.id));
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CustomModal(
      title:
          '${teacher.firstName}${teacher.middleName != null ? ' ${teacher.middleName}' : ''} ${teacher.lastName}${teacher.extension != null ? ' ${teacher.extension}' : ''}',
      icon: Icons.person,
      maxWidth: 520,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              left: AppSizes.p20,
              right: AppSizes.p20,
              top: AppSizes.p16,
            ),
            child: Row(
              children: [
                UserAvatar(
                  avatarUrl: teacher.avatarUrl,
                  initials: teacher.initials,
                  radius: 20,
                  backgroundColor: AppColors.primaryGreen.withValues(
                    alpha: 0.15,
                  ),
                  textColor: AppColors.primaryGreen,
                ),
                const SizedBox(width: 12),
                Text(
                  '@${teacher.username}',
                  style: TextStyle(color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600, fontSize: 14),
                ),
              ],
            ),
          ),

          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSizes.p20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Contact info
                  Text(
                    'Contact Information',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.p8),
                  _DetailRow(
                    icon: Icons.email_outlined,
                    label: 'Email',
                    value: teacher.email ?? 'Not set',
                  ),
                  _DetailRow(
                    icon: Icons.phone_outlined,
                    label: 'Phone',
                    value: teacher.phone ?? 'Not set',
                  ),
                  const SizedBox(height: AppSizes.p16),

                  // Assigned sections
                  Text(
                    'Assigned Sections',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSizes.p8),
                  teacherSecsAsync.when(
                    data: (sections) {
                      if (sections.isEmpty) {
                        return Container(
                          padding: const EdgeInsets.all(AppSizes.p12),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Colors.orange.withValues(alpha: 0.2),
                            ),
                          ),
                          child: const Row(
                            children: [
                              Icon(
                                Icons.info_outline,
                                size: 16,
                                color: Colors.orange,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'No sections assigned yet.',
                                style: TextStyle(
                                  color: Colors.orange,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      // Group by academic year
                      final Map<String, List<SectionModel>> grouped = {};
                      for (var s in sections) {
                        final key = s.academicYearRange ?? 'Unknown Year';
                        grouped.putIfAbsent(key, () => []).add(s);
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: grouped.entries.map((entry) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Text(
                                  entry.key,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: isDark ? AppColors.darkTextPrimary : AppColors.primaryGreen,
                                  ),
                                ),
                              ),
                              ...entry.value.map((sec) => _AssignedSectionItem(section: sec)),
                              const SizedBox(height: 10),
                            ],
                          );
                        }).toList(),
                      );
                    },
                    loading: () => const Center(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                    error: (e, _) => Text(
                      'Error: $e',
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Actions
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSizes.p20,
              vertical: AppSizes.p12,
            ),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primaryGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () {
                  Navigator.pop(context);
                  showDialog(
                    context: context,
                    barrierDismissible: true,
                    builder: (_) => TeacherSectionsModal(teacher: teacher),
                  );
                },
                icon: const Icon(Icons.edit_note, size: 20),
                label: const Text(
                  'Manage Sections',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSizes.p8),
      child: Row(
        children: [
          Icon(icon, size: 16, color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500),
          const SizedBox(width: 8),
          Text(
            '$label: ',
            style: TextStyle(fontSize: 13, color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500),
          ),
          Flexible(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AssignedSectionItem extends ConsumerWidget {
  final SectionModel section;

  const _AssignedSectionItem({required this.section});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final query = SectionRosterQuery(
      section: section.name,
      gradeLevel: section.gradeLevel.toString(),
      schoolYear: section.academicYearRange ?? '',
    );
    final countAsync = ref.watch(sectionStudentCountProvider(query));

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Grade ${section.gradeLevel} – ${section.name}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  color: isDark ? Colors.white : const Color(0xFF0F172A),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  section.academicYearRange ?? 'Active',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primaryGreen,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.school_outlined,
                    size: 15,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  countAsync.when(
                    data: (count) => Text(
                      '$count ${count == 1 ? "student" : "students"}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ),
                    loading: () => Text(
                      'Loading count...',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ),
                    error: (err, stack) => Text(
                      'Roster available',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  SectionRosterModal.show(context, section: section);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Text(
                        'View Students',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryGreen,
                        ),
                      ),
                      SizedBox(width: 4),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 13,
                        color: AppColors.primaryGreen,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================
// ACADEMIC YEARS OVERVIEW MODAL (Manage all years, dates & activation)
// ============================================================
class AcademicYearsOverviewModal extends ConsumerWidget {
  const AcademicYearsOverviewModal({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => const AcademicYearsOverviewModal(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final yearsAsync = ref.watch(academicYearsListProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CustomModal(
      title: 'Manage Academic Years',
      icon: Icons.calendar_month,
      maxWidth: 620,
      content: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSizes.p16, AppSizes.p12, AppSizes.p16, AppSizes.p8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Old/manual academic years are added as Inactive. Activating one deactivates all others.',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.primaryGreen,
                            side: const BorderSide(color: AppColors.primaryGreen),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: () => AutoGenerateAcademicYearsModal.show(context),
                          icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                          label: const Text('Auto-Generate', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primaryGreen,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: () => showDialog(
                            context: context,
                            builder: (_) => const AcademicYearFormModal(),
                          ),
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Add Year', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: yearsAsync.when(
                data: (years) {
                  if (years.isEmpty) {
                    return const Center(child: Text('No academic years created.'));
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.all(AppSizes.p16),
                    itemCount: years.length,
                    itemBuilder: (context, index) {
                      final year = years[index];
                      final isActive = year.status == 'active';
                      return Container(
                        margin: const EdgeInsets.only(bottom: AppSizes.p8),
                        padding: const EdgeInsets.symmetric(horizontal: AppSizes.p12, vertical: 10),
                        decoration: BoxDecoration(
                          color: isActive
                              ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.08 : 0.04)
                              : (isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite),
                          borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
                          border: Border.all(
                            color: isActive
                                ? AppColors.primaryGreen.withValues(alpha: 0.35)
                                : (isDark ? AppColors.darkBorder : Colors.grey.shade200),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.calendar_today,
                              color: isActive
                                  ? AppColors.primaryGreen
                                  : (isDark ? AppColors.darkTextSecondary : Colors.grey.shade400),
                              size: 18,
                            ),
                            const SizedBox(width: AppSizes.p12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    year.yearRange,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                      color: isActive
                                          ? AppColors.primaryGreen
                                          : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                                    ),
                                  ),
                                  if (year.startDate != null || year.endDate != null)
                                    Text(
                                      '${year.startDate ?? ""} to ${year.endDate ?? ""}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: isDark ? AppColors.darkTextMuted : Colors.grey.shade500,
                                      ),
                                    ),
                                  const SizedBox(height: 2),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: isActive
                                          ? AppColors.success.withValues(alpha: 0.12)
                                          : (isDark ? AppColors.darkSurface2 : Colors.grey.withValues(alpha: 0.1)),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      isActive ? 'ACTIVE' : 'INACTIVE',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: isActive
                                            ? AppColors.success
                                            : (isDark ? AppColors.darkTextSecondary : Colors.grey.shade500),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!isActive)
                              TextButton(
                                onPressed: () async {
                                  try {
                                    await ref.read(setupMutationProvider.notifier).updateAcademicYear(
                                          id: year.id,
                                          yearRange: year.yearRange,
                                          status: 'active',
                                          startDate: year.startDate,
                                          endDate: year.endDate,
                                        );
                                    if (context.mounted) {
                                      showSuccessDialog(
                                        context,
                                        title: 'Activated',
                                        message: '"${year.yearRange}" is now the active academic year.',
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      showErrorDialog(
                                        context,
                                        'Activation Failed',
                                        e.toString().replaceAll('Exception: ', ''),
                                      );
                                    }
                                  }
                                },
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                ),
                                child: const Text('Set Active', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                              ),
                            IconButton(
                              icon: Icon(Icons.edit, color: Colors.blue.shade400, size: 18),
                              onPressed: () => showDialog(
                                context: context,
                                builder: (_) => AcademicYearFormModal(year: year),
                              ),
                              tooltip: 'Edit',
                            ),
                            IconButton(
                              icon: Icon(Icons.delete, color: AppColors.error.withValues(alpha: 0.7), size: 18),
                              onPressed: () => _confirmDeleteYear(context, ref, year),
                              tooltip: 'Delete',
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: AppErrorState.fromError(error: e, onRetry: () => ref.invalidate(academicYearsListProvider))),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteYear(BuildContext context, WidgetRef ref, AcademicYearModel year) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
        title: const Text('Delete Academic Year', style: TextStyle(color: AppColors.error)),
        content: Text(
          'Delete "${year.yearRange}"? This will also delete all sections in it.',
          style: TextStyle(color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('CANCEL', style: TextStyle(color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: Colors.white),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await ref.read(setupMutationProvider.notifier).deleteAcademicYear(year.id);
                if (!context.mounted) return;
                showSuccessDialog(context, title: 'Deleted', message: '"${year.yearRange}" has been deleted.');
              } catch (e) {
                if (!context.mounted) return;
                showErrorDialog(context, 'Deletion Failed', e.toString().replaceAll('Exception: ', ''));
              }
            },
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// ACADEMIC STRUCTURE TAB (Years + Sections + Grade 7-12 + Advisers)
// ============================================================
class _AcademicStructureTab extends ConsumerStatefulWidget {
  final bool unassignedOnly;
  final VoidCallback onToggleUnassignedOnly;
  final GlobalKey tourManageYearsKey;
  final GlobalKey tourAddSectionKey;
  final GlobalKey tourSectionGridKey;

  const _AcademicStructureTab({
    required this.unassignedOnly,
    required this.onToggleUnassignedOnly,
    required this.tourManageYearsKey,
    required this.tourAddSectionKey,
    required this.tourSectionGridKey,
  });

  @override
  ConsumerState<_AcademicStructureTab> createState() => _AcademicStructureTabState();
}

class _AcademicStructureTabState extends ConsumerState<_AcademicStructureTab>
    with SingleTickerProviderStateMixin {
  int? _filterYearId;
  int? _filterGradeLevel;
  bool _filtersInitialized = false;
  late TabController _gradeTabController;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    // 0 = All Grades, 1..6 = Grade 7..12
    _gradeTabController = TabController(length: kGradeLevels.length + 1, vsync: this);
    _gradeTabController.addListener(_onGradeTabChanged);
  }

  void _onGradeTabChanged() {
    if (!_gradeTabController.indexIsChanging) {
      setState(() {
        if (_gradeTabController.index == 0) {
          _filterGradeLevel = null;
        } else {
          _filterGradeLevel = kGradeLevels[_gradeTabController.index - 1];
        }
      });
    }
  }

  @override
  void dispose() {
    _gradeTabController.removeListener(_onGradeTabChanged);
    _gradeTabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _openAdviserSelector(BuildContext context, SectionModel section) {
    showDialog(
      context: context,
      builder: (_) => _SectionAdviserSelectorModal(section: section),
    );
  }

  Future<void> _refreshStructure() async {
    ref.invalidate(academicYearsListProvider);
    ref.invalidate(sectionsListProvider);
    ref.invalidate(gradeLevelsListProvider);
    ref.invalidate(usersProvider);
    try {
      await Future.wait([
        ref.refresh(academicYearsListProvider.future),
        ref.refresh(sectionsListProvider.future),
      ]);
    } catch (_) {}
  }

  Widget _buildUnassignedToggleChip({
    required int unassignedCount,
    required bool isDark,
    double height = 44,
    bool compact = false,
  }) {
    final isActive = widget.unassignedOnly;
    const accent = Color(0xFFD97706);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onToggleUnassignedOnly,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: height,
          padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 12),
          decoration: BoxDecoration(
            color: isActive
                ? accent.withValues(alpha: isDark ? 0.25 : 0.14)
                : (isDark ? AppColors.darkSurface2 : const Color(0xFFF8FAFC)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isActive
                  ? accent
                  : (isDark ? AppColors.darkBorder : const Color(0xFFCBD5E1)),
              width: isActive ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: compact ? 14 : 15,
                color: isActive
                    ? (isDark ? Colors.amber.shade300 : accent)
                    : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
              ),
              SizedBox(width: compact ? 4 : 6),
              Text(
                compact
                    ? 'Unassigned ($unassignedCount)'
                    : 'Unassigned Only ($unassignedCount)',
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12,
                  fontWeight: isActive ? FontWeight.bold : FontWeight.w600,
                  color: isActive
                      ? (isDark ? Colors.white : accent)
                      : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sectionsAsync = ref.watch(sectionsListProvider);
    final yearsAsync = ref.watch(academicYearsListProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isNarrow = MediaQuery.of(context).size.width < 700 ||
        Theme.of(context).platform == TargetPlatform.android;

    return yearsAsync.when(
      data: (years) {
        final uniqueYears = <int, AcademicYearModel>{};
        for (final y in years) {
          uniqueYears.putIfAbsent(y.id, () => y);
        }
        final dedupedYears = uniqueYears.values.toList();

        if (!_filtersInitialized && dedupedYears.isNotEmpty) {
          final active = dedupedYears.firstWhere(
            (y) => y.status == 'active',
            orElse: () => dedupedYears.first,
          );
          Future.microtask(() {
            if (mounted) {
              setState(() {
                _filterYearId = active.id;
                _filtersInitialized = true;
              });
            }
          });
        }

        final validYearIds = dedupedYears.map((y) => y.id).toSet();
        final safeFilterYearId = validYearIds.contains(_filterYearId)
            ? _filterYearId
            : null;

        final allSections = sectionsAsync.value ?? [];
        final yearScopedSections = safeFilterYearId != null
            ? allSections.where((s) => s.academicYearId == safeFilterYearId).toList()
            : allSections;
        final unassignedInScopeCount =
            yearScopedSections.where((s) => s.teacherId == null).length;

        final baseFiltered = yearScopedSections.where((s) {
          if (widget.unassignedOnly && s.teacherId != null) return false;
          if (_searchQuery.isNotEmpty) {
            final q = _searchQuery.toLowerCase();
            final nameMatch = s.name.toLowerCase().contains(q);
            final adviserMatch = (s.teacherFullName ?? '').toLowerCase().contains(q);
            if (!nameMatch && !adviserMatch) return false;
          }
          return true;
        }).toList();

        final gradeCounts = <int, int>{};
        for (final s in baseFiltered) {
          gradeCounts[s.gradeLevel] = (gradeCounts[s.gradeLevel] ?? 0) + 1;
        }

        final yearDropdown = AppDropdownField<int?>(
          key: ValueKey('structure_year_$safeFilterYearId'),
          value: safeFilterYearId,
          hintText: 'All Academic Years',
          prefixIcon: Icons.calendar_today_outlined,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          suffixIcon: safeFilterYearId != null
              ? IconButton(
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                  ),
                  tooltip: 'Show All Years',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _filterYearId = null),
                )
              : null,
          items: [
            const DropdownMenuItem<int?>(
              value: null,
              child: Text(
                'All Academic Years',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ...dedupedYears.map(
              (y) => DropdownMenuItem<int?>(
                value: y.id,
                child: Text(
                  y.yearRange + (y.status == 'active' ? ' (Active)' : ''),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          onChanged: (v) => setState(() => _filterYearId = v),
        );

        final sectionSearchField = SizedBox(
          height: 44,
          child: AppTextField(
            controller: _searchController,
            hintText: 'Search section...',
            prefixIcon: Icons.search,
            showClearButton: true,
            style: const TextStyle(fontSize: 13),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            onChanged: (val) => setState(() => _searchQuery = val.trim()),
          ),
        );

        return Column(
          children: [
            // Controls toolbar
            Container(
              color: isDark ? AppColors.darkSurfaceCard : Colors.white,
              padding: EdgeInsets.fromLTRB(
                isNarrow ? 12 : 20,
                isNarrow ? 10 : 14,
                isNarrow ? 12 : 20,
                isNarrow ? 10 : 12,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 560) {
                    const unassignedAccent = Color(0xFFD97706);
                    final isUnassignedActive = widget.unassignedOnly;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: KeyedSubtree(
                                key: widget.tourManageYearsKey,
                                child: yearDropdown,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Row(
                              key: widget.tourAddSectionKey,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  height: 40,
                                  width: 40,
                                  child: PopupMenuButton<String>(
                                    tooltip: 'More actions',
                                    padding: EdgeInsets.zero,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    onSelected: (action) {
                                      if (action == 'years') {
                                        AcademicYearsOverviewModal.show(context);
                                      } else if (action == 'import') {
                                        BulkAcademicImportModal.show(context);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'years',
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.date_range,
                                              size: 18,
                                              color: AppColors.primaryGreen,
                                            ),
                                            SizedBox(width: 10),
                                            Text('Manage Academic Years'),
                                          ],
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'import',
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.upload_file,
                                              size: 18,
                                              color: AppColors.primaryGreen,
                                            ),
                                            SizedBox(width: 10),
                                            Text('Bulk Import CSV'),
                                          ],
                                        ),
                                      ),
                                    ],
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? AppColors.darkSurface2
                                            : const Color(0xFFF8FAFC),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: isDark
                                              ? AppColors.darkBorder
                                              : const Color(0xFFCBD5E1),
                                        ),
                                      ),
                                      child: Icon(
                                        Icons.more_horiz_rounded,
                                        size: 20,
                                        color: isDark
                                            ? AppColors.darkTextPrimary
                                            : AppColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                SizedBox(
                                  height: 40,
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.primaryGreen,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    onPressed: () => showDialog(
                                      context: context,
                                      builder: (_) => SectionFormModal(
                                        defaultAcademicYearId: safeFilterYearId,
                                        defaultGradeLevel: _filterGradeLevel,
                                      ),
                                    ),
                                    icon: const Icon(Icons.add, size: 17),
                                    label: const Text(
                                      'Add',
                                      maxLines: 1,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 38,
                                child: AppTextField(
                                  controller: _searchController,
                                  hintText: 'Search section or adviser...',
                                  prefixIcon: Icons.search,
                                  showClearButton: true,
                                  style: const TextStyle(fontSize: 13),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  onChanged: (val) =>
                                      setState(() => _searchQuery = val.trim()),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Tooltip(
                              message: 'Filter unassigned sections',
                              child: InkWell(
                                onTap: widget.onToggleUnassignedOnly,
                                borderRadius: BorderRadius.circular(10),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  height: 38,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isUnassignedActive
                                        ? unassignedAccent.withValues(
                                            alpha: isDark ? 0.25 : 0.14,
                                          )
                                        : (isDark
                                            ? AppColors.darkSurface2
                                            : const Color(0xFFF8FAFC)),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isUnassignedActive
                                          ? unassignedAccent
                                          : (isDark
                                              ? AppColors.darkBorder
                                              : const Color(0xFFCBD5E1)),
                                      width: isUnassignedActive ? 1.5 : 1,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.warning_amber_rounded,
                                        size: 15,
                                        color: isUnassignedActive
                                            ? (isDark
                                                ? Colors.amber.shade300
                                                : unassignedAccent)
                                            : (isDark
                                                ? AppColors.darkTextSecondary
                                                : AppColors.textSecondary),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '$unassignedInScopeCount',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: isUnassignedActive
                                              ? (isDark
                                                  ? Colors.white
                                                  : unassignedAccent)
                                              : (isDark
                                                  ? AppColors.darkTextSecondary
                                                  : AppColors.textSecondary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  }

                  return SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 10,
                      children: [
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 10,
                          runSpacing: 8,
                          children: [
                            SizedBox(width: 220, child: yearDropdown),
                            SizedBox(width: 200, child: sectionSearchField),
                            _buildUnassignedToggleChip(
                              unassignedCount: unassignedInScopeCount,
                              isDark: isDark,
                            ),
                            SizedBox(
                              key: widget.tourManageYearsKey,
                              height: 44,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppColors.primaryGreen,
                                  side: const BorderSide(color: AppColors.primaryGreen),
                                  padding: const EdgeInsets.symmetric(horizontal: 14),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () => AcademicYearsOverviewModal.show(context),
                                icon: const Icon(Icons.date_range, size: 16),
                                label: const Text(
                                  'Manage Years',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                        Wrap(
                          key: widget.tourAddSectionKey,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 10,
                          runSpacing: 8,
                          children: [
                            SizedBox(
                              height: 44,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppColors.primaryGreen,
                                  side: const BorderSide(color: AppColors.primaryGreen),
                                  padding: const EdgeInsets.symmetric(horizontal: 14),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () => BulkAcademicImportModal.show(context),
                                icon: const Icon(Icons.upload_file, size: 16),
                                label: const Text(
                                  'Bulk Import',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                            SizedBox(
                              height: 44,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primaryGreen,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 16),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () => showDialog(
                                  context: context,
                                  builder: (_) => SectionFormModal(
                                    defaultAcademicYearId: safeFilterYearId,
                                    defaultGradeLevel: _filterGradeLevel,
                                  ),
                                ),
                                icon: const Icon(Icons.add, size: 18),
                                label: const Text(
                                  'Add Section',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),

            // Grade Tabs Filtering
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                horizontal: isNarrow ? 8 : 16,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkSurfaceCard : const Color(0xFFF8FAFC),
                border: Border(
                  top: BorderSide(
                    color: isDark ? AppColors.darkBorder : const Color(0xFFE2E8F0),
                  ),
                  bottom: BorderSide(
                    color: isDark ? AppColors.darkBorder : const Color(0xFFE2E8F0),
                  ),
                ),
              ),
              child: TabBar(
                controller: _gradeTabController,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.primaryGreen,
                unselectedLabelColor: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                indicatorColor: AppColors.primaryGreen,
                indicatorWeight: 2.5,
                dividerColor: Colors.transparent,
                labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                unselectedLabelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.normal),
                tabs: [
                  Tab(text: 'All Grades (${baseFiltered.length})'),
                  ...kGradeLevels.map(
                    (g) => Tab(text: 'Grade $g (${gradeCounts[g] ?? 0})'),
                  ),
                ],
              ),
            ),

            // Sections Grid
            Expanded(
              child: KeyedSubtree(
                key: widget.tourSectionGridKey,
                child: sectionsAsync.when(
                data: (_) {
                  final filtered = _filterGradeLevel != null
                      ? baseFiltered
                          .where((s) => s.gradeLevel == _filterGradeLevel)
                          .toList()
                      : baseFiltered;

                  if (filtered.isEmpty) {
                    final emptyTitle = _searchQuery.isNotEmpty
                        ? 'No sections match "$_searchQuery".'
                        : widget.unassignedOnly
                            ? (_filterGradeLevel != null
                                ? 'No unassigned sections in Grade $_filterGradeLevel.'
                                : 'All sections in this view have advisers assigned.')
                            : (_filterGradeLevel != null
                                ? 'No sections found for Grade $_filterGradeLevel.'
                                : 'No sections found.');
                    final emptySubtitle = _searchQuery.isNotEmpty || widget.unassignedOnly
                        ? 'Try clearing your search or toggling off "Unassigned Only".'
                        : 'Try adjusting the academic year or click "+ Add Section" to add one.';
                    return RefreshIndicator(
                      onRefresh: _refreshStructure,
                      color: AppColors.primaryGreen,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(32),
                        child: SizedBox(
                          height: 280,
                          child: Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.segment,
                                  size: 48,
                                  color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  emptyTitle,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  emptySubtitle,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }

                  return RefreshIndicator(
                    onRefresh: _refreshStructure,
                    color: AppColors.primaryGreen,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        final int crossAxisCount = width >= 1080
                            ? 3
                            : (width >= 640 ? 2 : 1);
                        final int rowCount = (filtered.length / crossAxisCount).ceil();
                        const double spacing = 12;

                        return ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.all(isNarrow ? 12 : 20),
                          itemCount: rowCount,
                          itemBuilder: (context, rowIndex) {
                            final startIndex = rowIndex * crossAxisCount;
                            return Padding(
                              padding: EdgeInsets.only(
                                bottom: rowIndex < rowCount - 1 ? spacing : 0,
                              ),
                              child: IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: List.generate(crossAxisCount, (colIndex) {
                                    final itemIndex = startIndex + colIndex;
                                    final hasLeftGap = colIndex > 0;
                                    if (itemIndex >= filtered.length) {
                                      return Expanded(
                                        child: Padding(
                                          padding: EdgeInsets.only(
                                            left: hasLeftGap ? spacing : 0,
                                          ),
                                          child: const SizedBox.shrink(),
                                        ),
                                      );
                                    }
                                    final section = filtered[itemIndex];
                                    return Expanded(
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          left: hasLeftGap ? spacing : 0,
                                        ),
                                        child: _buildSectionCard(context, section, isDark),
                                      ),
                                    );
                                  }),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: AppErrorState.fromError(error: e)),
              ),
              ),
            ),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: AppErrorState.fromError(
          error: e,
          onRetry: () => ref.invalidate(sectionsListProvider),
        ),
      ),
    );
  }

  Widget _buildSectionCard(BuildContext context, SectionModel section, bool isDark) {
    final isUnassigned = section.teacherId == null;
    const amberAccent = Color(0xFFD97706);
    final baseSurface = isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite;
    final cardColor = isUnassigned
        ? Color.alphaBlend(
            amberAccent.withValues(alpha: isDark ? 0.06 : 0.03),
            baseSurface,
          )
        : baseSurface;
    final borderColor = isUnassigned
        ? amberAccent.withValues(alpha: isDark ? 0.55 : 0.45)
        : (isDark ? AppColors.darkBorder : const Color(0xFFE2E8F0));

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: isUnassigned ? 1.25 : 1,
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Grade level badge
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.18 : 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: Text(
                    'G${section.gradeLevel}',
                    style: const TextStyle(
                      color: AppColors.primaryGreen,
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Section name + school year pill
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      section.name,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if ((section.academicYearRange ?? '').isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkSurface2 : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          section.academicYearRange!,
                          style: TextStyle(
                            color: isDark ? AppColors.darkTextSecondary : const Color(0xFF475569),
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              // Compact Edit / Delete buttons
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                    icon: Icon(
                      Icons.edit_outlined,
                      color: isDark ? Colors.blue.shade300 : Colors.blue.shade500,
                      size: 18,
                    ),
                    tooltip: 'Edit Section',
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => SectionFormModal(section: section),
                    ),
                  ),
                  IconButton(
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                    icon: Icon(
                      Icons.delete_outline,
                      color: AppColors.error.withValues(alpha: 0.78),
                      size: 18,
                    ),
                    tooltip: 'Delete Section',
                    onPressed: () => _confirmDeleteSection(context, ref, section),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Interactive Adviser Pill
          _buildAdviserChip(context, section, isDark),
        ],
      ),
    );
  }

  Widget _buildAdviserChip(BuildContext context, SectionModel section, bool isDark) {
    if (section.teacherFullName != null) {
      return InkWell(
        onTap: () => _openAdviserSelector(context, section),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.16 : 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.35 : 0.25),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.person, size: 13, color: AppColors.primaryGreen),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  'Adviser: ${section.teacherFullName}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark ? AppColors.darkTextPrimary : AppColors.primaryGreen,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.edit_outlined,
                size: 12,
                color: isDark ? AppColors.darkTextSecondary : AppColors.primaryGreen.withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      );
    }

    return InkWell(
      onTap: () => _openAdviserSelector(context, section),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.amber.withValues(alpha: isDark ? 0.15 : 0.08),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Colors.amber.withValues(alpha: isDark ? 0.35 : 0.28),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.person_add_outlined,
              size: 13,
              color: isDark ? Colors.amber.shade300 : Colors.amber.shade700,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                'No Adviser Assigned • Click to assign',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.amber.shade300 : Colors.amber.shade800,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteSection(
    BuildContext context,
    WidgetRef ref,
    SectionModel section,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
        title: const Text('Delete Section', style: TextStyle(color: AppColors.error)),
        content: Text(
          'Are you sure you want to delete section "${section.name}"?',
          style: TextStyle(color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('CANCEL', style: TextStyle(color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: Colors.white),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await ref.read(setupMutationProvider.notifier).deleteSection(section.id);
                if (!context.mounted) return;
                showSuccessDialog(
                  context,
                  title: 'Section Deleted',
                  message: '"${section.name}" has been deleted.',
                );
              } catch (e) {
                if (!context.mounted) return;
                showErrorDialog(
                  context,
                  'Deletion Failed',
                  e.toString().replaceAll('Exception: ', ''),
                );
              }
            },
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// SECTION ADVISER SELECTOR MODAL (1-click quick adviser assignment)
// ============================================================
class _SectionAdviserSelectorModal extends ConsumerStatefulWidget {
  final SectionModel section;
  const _SectionAdviserSelectorModal({required this.section});

  @override
  ConsumerState<_SectionAdviserSelectorModal> createState() =>
      _SectionAdviserSelectorModalState();
}

class _SectionAdviserSelectorModalState
    extends ConsumerState<_SectionAdviserSelectorModal> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _isLoading = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _assignAdviser(int? teacherId, String teacherName) async {
    setState(() => _isLoading = true);
    try {
      await ref.read(setupMutationProvider.notifier).setSectionAdviser(
            sectionId: widget.section.id,
            teacherId: teacherId,
          );
      if (!mounted) return;
      Navigator.pop(context);
      showSuccessDialog(
        context,
        title: 'Adviser Updated',
        message: teacherId != null
            ? '$teacherName assigned as adviser for section "${widget.section.name}".'
            : 'Adviser removed from section "${widget.section.name}".',
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        'Failed to Assign Adviser',
        e.toString().replaceAll('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(usersProvider);
    final sectionsAsync = ref.watch(sectionsListProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CustomModal(
      title: 'Assign Class Adviser',
      icon: Icons.person_pin_outlined,
      maxWidth: 520,
      content: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Section Info Card
            Container(
              padding: const EdgeInsets.all(AppSizes.p12),
              margin: const EdgeInsets.fromLTRB(AppSizes.p16, AppSizes.p12, AppSizes.p16, AppSizes.p8),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: isDark ? AppColors.darkBorder : Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: AppColors.primaryGreen.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Center(
                      child: Text(
                        'G${widget.section.gradeLevel}',
                        style: const TextStyle(
                          color: AppColors.primaryGreen,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.section.name,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          'Academic Year: ${widget.section.academicYearRange ?? "Unknown"}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.section.teacherFullName != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.primaryGreen.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'Current: ${widget.section.teacherFullName}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryGreen,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Search Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSizes.p16, vertical: AppSizes.p4),
              child: AppTextField(
                controller: _searchController,
                hintText: 'Search teacher name or username...',
                prefixIcon: Icons.search,
                showClearButton: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                onChanged: (val) =>
                    setState(() => _searchQuery = val.trim().toLowerCase()),
              ),
            ),

            // Options List
            Expanded(
              child: usersAsync.when(
                data: (users) {
                  final teachers = users.where((u) => u.role == 'teacher' && u.isActive).toList();
                  final allSections = sectionsAsync.value ?? [];

                  final filteredTeachers = teachers.where((t) {
                    if (_searchQuery.isEmpty) return true;
                    final text = '${t.firstName} ${t.lastName} ${t.username}'.toLowerCase();
                    return text.contains(_searchQuery);
                  }).toList();

                  return ListView(
                    padding: const EdgeInsets.all(AppSizes.p16),
                    children: [
                      // "Unassign / Clear Adviser" Tile
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                            color: widget.section.teacherId == null
                                ? AppColors.primaryGreen
                                : (isDark ? AppColors.darkBorder : Colors.grey.shade200),
                          ),
                        ),
                        tileColor: widget.section.teacherId == null
                            ? AppColors.primaryGreen.withValues(alpha: 0.08)
                            : (isDark ? AppColors.darkSurfaceCard : Colors.white),
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: Colors.grey.withValues(alpha: 0.2),
                          child: const Icon(Icons.person_off_outlined, size: 16, color: Colors.grey),
                        ),
                        title: const Text('None (Unassigned)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        subtitle: const Text('Leave this section without an adviser', style: TextStyle(fontSize: 11)),
                        trailing: widget.section.teacherId == null
                            ? const Icon(Icons.check_circle, color: AppColors.primaryGreen, size: 20)
                            : null,
                        onTap: _isLoading ? null : () => _assignAdviser(null, 'No Adviser'),
                      ),
                      const SizedBox(height: 8),
                      const Divider(height: 16),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          'Teachers (${filteredTeachers.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                          ),
                        ),
                      ),
                      ...filteredTeachers.map((teacher) {
                        final isCurrent = widget.section.teacherId == teacher.id;
                        final advisingCount = allSections.where((s) => s.teacherId == teacher.id).length;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? AppColors.primaryGreen.withValues(alpha: 0.08)
                                : (isDark ? AppColors.darkSurfaceCard : Colors.white),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isCurrent
                                  ? AppColors.primaryGreen
                                  : (isDark ? AppColors.darkBorder : Colors.grey.shade200),
                            ),
                          ),
                          child: ListTile(
                            leading: UserAvatar(
                              avatarUrl: teacher.avatarUrl,
                              initials: teacher.initials,
                              radius: 18,
                              backgroundColor: AppColors.primaryGreen.withValues(alpha: 0.15),
                              textColor: AppColors.primaryGreen,
                            ),
                            title: Text(
                              '${teacher.lastName}, ${teacher.firstName}',
                              style: TextStyle(
                                fontWeight: isCurrent ? FontWeight.bold : FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            subtitle: Text(
                              '@${teacher.username} • Advises $advisingCount ${advisingCount == 1 ? "section" : "sections"}',
                              style: const TextStyle(fontSize: 11),
                            ),
                            trailing: isCurrent
                                ? const Icon(Icons.check_circle, color: AppColors.primaryGreen, size: 20)
                                : const Icon(Icons.arrow_forward_ios, size: 14),
                            onTap: _isLoading
                                ? null
                                : () => _assignAdviser(teacher.id, '${teacher.lastName}, ${teacher.firstName}'),
                          ),
                        );
                      }),
                    ],
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: AppErrorState.fromError(error: e)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Generic filter dropdown widget
// ============================================================
// ACADEMIC YEAR FORM MODAL
// ============================================================
class AcademicYearFormModal extends ConsumerStatefulWidget {
  final AcademicYearModel? year;
  const AcademicYearFormModal({super.key, this.year});

  @override
  ConsumerState<AcademicYearFormModal> createState() =>
      _AcademicYearFormModalState();
}

/// Formats text strictly to XXXX-XXXX (e.g. 2025-2026)
class YearRangeInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (oldValue.text.length > newValue.text.length) {
      if (oldValue.text.endsWith('-') && newValue.text.length == 4) {
        final shortened = newValue.text.substring(0, 3);
        return TextEditingValue(
          text: shortened,
          selection: TextSelection.collapsed(offset: shortened.length),
        );
      }
    }

    final digitsOnly = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.length > 8) {
      return oldValue;
    }

    final buffer = StringBuffer();
    for (int i = 0; i < digitsOnly.length; i++) {
      if (i == 4) {
        buffer.write('-');
      }
      buffer.write(digitsOnly[i]);
    }

    final formatted = buffer.toString();
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

class _AcademicYearFormModalState extends ConsumerState<AcademicYearFormModal> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _yearRangeController;
  late String _status;
  DateTime? _startDate;
  DateTime? _endDate;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _yearRangeController = TextEditingController(
      text: widget.year?.yearRange ?? '',
    );
    // Default: editing keeps current status; adding defaults to inactive (old years)
    _status = widget.year?.status ?? 'inactive';
    _startDate = widget.year?.startDate != null ? DateTime.tryParse(widget.year!.startDate!) : null;
    _endDate = widget.year?.endDate != null ? DateTime.tryParse(widget.year!.endDate!) : null;
  }

  String? _formatYmd(DateTime? dt) {
    if (dt == null) return null;
    return '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _yearRangeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.year != null;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isNarrow =
        MediaQuery.of(context).size.width < 600 ||
        Theme.of(context).platform == TargetPlatform.android;
    return CustomModal(
      title: isEditing ? 'Edit Academic Year' : 'Add Academic Year',
      icon: Icons.calendar_today,
      maxWidth: 520,
      content: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(isNarrow ? 12 : AppSizes.p20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              if (!isEditing)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isDark ? Colors.blue.withValues(alpha: 0.15) : Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: isDark ? Colors.blue.withValues(alpha: 0.3) : Colors.blue.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline, size: 14, color: isDark ? Colors.blueAccent : Colors.blue),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'New academic years are added as Inactive by default. Set to Active to make it the current year (this will deactivate all others).',
                            style: TextStyle(fontSize: 11, color: isDark ? Colors.blueAccent : Colors.blue),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const Text(
                'Year Range',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              AppTextField(
                hintText: 'Year Range (e.g. 2025-2026)',
                controller: _yearRangeController,
                prefixIcon: Icons.calendar_today,
                keyboardType: TextInputType.number,
                maxLength: 9,
                counterText: '',
                inputFormatters: [
                  YearRangeInputFormatter(),
                ],
                validator: (v) {
                  final val = v?.trim() ?? '';
                  if (val.isEmpty) return 'Year range is required';
                  final regex = RegExp(r'^(\d{4})-(\d{4})$');
                  final match = regex.firstMatch(val);
                  if (match == null) {
                    return 'Invalid format. Use XXXX-XXXX (e.g. 2025-2026)';
                  }
                  final startYear = int.tryParse(match.group(1)!);
                  final endYear = int.tryParse(match.group(2)!);
                  if (startYear == null || endYear == null) {
                    return 'Invalid year format';
                  }
                  if (endYear != startYear + 1) {
                    return 'End year must be start year + 1 ($startYear-${startYear + 1})';
                  }
                  final currentYear = DateTime.now().year;
                  if (startYear > currentYear) {
                    return 'Cannot add future academic year beyond $currentYear-${currentYear + 1}';
                  }
                  return null;
                },
              ),
              const SizedBox(height: AppSizes.p16),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                  ),
                  color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                ),
                child: SwitchListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 2,
                  ),
                  title: Text(
                    _status == 'active'
                        ? 'Active Academic Year'
                        : 'Inactive Academic Year',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    _status == 'active'
                        ? (isNarrow
                            ? 'Active (will deactivate others)'
                            : 'Currently active (will deactivate other years)')
                        : 'Inactive (archived / previous year)',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.textSecondary,
                    ),
                  ),
                  secondary: Icon(
                    _status == 'active'
                        ? Icons.check_circle_outline_rounded
                        : Icons.pause_circle_outline_rounded,
                    color: _status == 'active'
                        ? AppColors.success
                        : AppColors.textSecondary,
                  ),
                  value: _status == 'active',
                  activeTrackColor: AppColors.primaryGreen,
                  onChanged: (val) {
                    setState(() {
                      _status = val ? 'active' : 'inactive';
                    });
                  },
                ),
              ),
              const SizedBox(height: AppSizes.p16),
              const Text(
                'Academic Year Dates',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  final isCompact = constraints.maxWidth < 400;

                  Widget buildDateField({
                    required String label,
                    required DateTime? date,
                    required VoidCallback onTap,
                    required VoidCallback onClear,
                  }) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                            ),
                            color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: onTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.calendar_today_outlined,
                                    size: 16,
                                    color: AppColors.primaryGreen,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      date != null ? _formatYmd(date)! : 'Select date',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: date != null ? FontWeight.w600 : FontWeight.normal,
                                        color: date != null
                                            ? (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary)
                                            : (isDark ? AppColors.darkTextMuted : AppColors.textMuted),
                                      ),
                                    ),
                                  ),
                                  if (date != null)
                                    GestureDetector(
                                      onTap: onClear,
                                      child: const Icon(Icons.clear, size: 16, color: Colors.grey),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  final startField = buildDateField(
                    label: 'Start Date (Optional)',
                    date: _startDate,
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _startDate ?? DateTime.now(),
                        firstDate: DateTime(1990),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) {
                        setState(() {
                          _startDate = picked;
                          if (_endDate != null && _endDate!.isBefore(picked)) {
                            _endDate = null;
                          }
                        });
                      }
                    },
                    onClear: () => setState(() => _startDate = null),
                  );

                  final endField = buildDateField(
                    label: 'End Date (Optional)',
                    date: _endDate,
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _endDate ?? (_startDate ?? DateTime.now()),
                        firstDate: _startDate ?? DateTime(1990),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) {
                        setState(() => _endDate = picked);
                      }
                    },
                    onClear: () => setState(() => _endDate = null),
                  );

                  if (isCompact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        startField,
                        const SizedBox(height: 10),
                        endField,
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(child: startField),
                      const SizedBox(width: 12),
                      Expanded(child: endField),
                    ],
                  );
                },
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          side: BorderSide(
                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppSizes.radiusMedium,
                            ),
                          ),
                        ),
                        child: Text(
                          'CANCEL',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: PrimaryButton(
                        label: isEditing ? 'UPDATE' : 'CREATE',
                        isLoading: _isLoading,
                        onPressed: _handleSubmit,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  ),
);
}

  Future<void> _handleSubmit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);
    try {
      final startStr = _formatYmd(_startDate);
      final endStr = _formatYmd(_endDate);
      if (widget.year != null) {
        await ref
            .read(setupMutationProvider.notifier)
            .updateAcademicYear(
              id: widget.year!.id,
              yearRange: _yearRangeController.text.trim(),
              status: _status,
              startDate: startStr,
              endDate: endStr,
            );
      } else {
        await ref
            .read(setupMutationProvider.notifier)
            .createAcademicYear(
              yearRange: _yearRangeController.text.trim(),
              status: _status,
              startDate: startStr,
              endDate: endStr,
            );
      }
      if (!mounted) return;
      Navigator.pop(context);
      showSuccessDialog(
        context,
        title: widget.year != null
            ? 'Updated'
            : 'Academic Year Created',
        message: widget.year != null
            ? 'Academic year has been successfully updated.'
            : 'Academic year has been successfully created.',
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        widget.year != null ? 'Update Failed' : 'Creation Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}

// ============================================================
// AUTO-GENERATE ACADEMIC YEARS MODAL
// ============================================================
class AutoGenerateAcademicYearsModal extends ConsumerStatefulWidget {
  const AutoGenerateAcademicYearsModal({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      builder: (_) => const AutoGenerateAcademicYearsModal(),
    );
  }

  @override
  ConsumerState<AutoGenerateAcademicYearsModal> createState() =>
      _AutoGenerateAcademicYearsModalState();
}

class _AutoGenerateAcademicYearsModalState
    extends ConsumerState<AutoGenerateAcademicYearsModal> {
  late int _startYear;
  late int _endYear;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    final currentYear = DateTime.now().year;
    _startYear = (currentYear - 5).clamp(2000, currentYear);
    _endYear = currentYear;
  }

  List<String> _getGeneratedYearRanges() {
    final ranges = <String>[];
    if (_startYear > _endYear) return ranges;
    for (int y = _startYear; y <= _endYear; y++) {
      ranges.add('$y-${y + 1}');
    }
    return ranges;
  }

  Future<void> _handleGenerate(List<AcademicYearModel> existingYears) async {
    final generatedRanges = _getGeneratedYearRanges();
    if (generatedRanges.isEmpty) return;

    final existingSet = existingYears.map((y) => y.yearRange.trim()).toSet();
    final toCreate =
        generatedRanges.where((r) => !existingSet.contains(r)).toList();

    if (toCreate.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('All selected academic years already exist.'),
          backgroundColor: Colors.orange,
        ),
      );
      Navigator.pop(context);
      return;
    }

    setState(() => _isLoading = true);

    int createdCount = 0;
    int failedCount = 0;

    for (final range in toCreate) {
      try {
        await ref.read(setupMutationProvider.notifier).createAcademicYear(
              yearRange: range,
              status: 'inactive',
            );
        createdCount++;
      } catch (_) {
        failedCount++;
      }
    }

    if (!mounted) return;
    setState(() => _isLoading = false);

    ref.invalidate(academicYearsListProvider);
    Navigator.pop(context);

    if (createdCount > 0) {
      final alreadyCount = generatedRanges.length - toCreate.length;
      final extraMsg = alreadyCount > 0 ? ' ($alreadyCount already existed)' : '';
      showSuccessDialog(
        context,
        title: 'Academic Years Created',
        message: 'Successfully generated $createdCount academic year${createdCount > 1 ? "s" : ""}$extraMsg.',
      );
    } else if (failedCount > 0) {
      showErrorDialog(
        context,
        'Generation Failed',
        'Failed to create academic years. Please try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final currentYear = DateTime.now().year;
    final yearsAsync = ref.watch(academicYearsListProvider);
    final existingYears = yearsAsync.asData?.value ?? [];
    final existingSet = existingYears.map((y) => y.yearRange.trim()).toSet();

    final generatedRanges = _getGeneratedYearRanges();
    final newRanges =
        generatedRanges.where((r) => !existingSet.contains(r)).toList();

    final availableStartYears = List.generate(
      (currentYear - 2000) + 1,
      (index) => 2000 + index,
    );

    final availableEndYears = List.generate(
      (currentYear - _startYear) + 1,
      (index) => _startYear + index,
    );

    return CustomModal(
      title: 'Auto-Generate Academic Years',
      icon: Icons.auto_awesome_rounded,
      maxWidth: 500,
      content: Padding(
        padding: const EdgeInsets.all(AppSizes.p20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.primaryGreen.withValues(alpha: 0.12)
                    : AppColors.primaryGreen.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.primaryGreen.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: AppColors.primaryGreen,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Select a start and end year to automatically generate all intervening academic years. Generated years are created as Inactive.',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textPrimary,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Start Year',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                          ),
                          color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int>(
                            isExpanded: true,
                            value: _startYear,
                            items: availableStartYears.map((y) {
                              return DropdownMenuItem<int>(
                                value: y,
                                child: Text('$y'),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(() {
                                  _startYear = val;
                                  if (_endYear < _startYear) {
                                    _endYear = _startYear;
                                  }
                                });
                              }
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'End Year',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                          ),
                          color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int>(
                            isExpanded: true,
                            value: availableEndYears.contains(_endYear)
                                ? _endYear
                                : availableEndYears.last,
                            items: availableEndYears.map((y) {
                              return DropdownMenuItem<int>(
                                value: y,
                                child: Text('$y'),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(() => _endYear = val);
                              }
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            // Preview
            Text(
              'Generated Academic Years (${generatedRanges.length}):',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Container(
              constraints: const BoxConstraints(maxHeight: 140),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: isDark ? AppColors.darkSurface2 : Colors.grey.shade100,
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                ),
              ),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: generatedRanges.map((range) {
                    final exists = existingSet.contains(range);
                    return Chip(
                      label: Text(
                        exists ? '$range (exists)' : range,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: exists ? FontWeight.normal : FontWeight.w600,
                          color: exists
                              ? (isDark ? Colors.grey.shade500 : Colors.grey.shade600)
                              : (isDark
                                  ? AppColors.primaryGreen
                                  : AppColors.primaryGreen),
                        ),
                      ),
                      backgroundColor: exists
                          ? (isDark ? AppColors.darkSurfaceCard : Colors.grey.shade200)
                          : AppColors.primaryGreen.withValues(alpha: 0.12),
                      side: BorderSide(
                        color: exists
                            ? (isDark ? AppColors.darkBorder : Colors.grey.shade300)
                            : AppColors.primaryGreen.withValues(alpha: 0.4),
                      ),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    );
                  }).toList(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              newRanges.isNotEmpty
                  ? '${newRanges.length} new academic year${newRanges.length > 1 ? "s" : ""} will be created.'
                  : 'All selected academic years already exist in the system.',
              style: TextStyle(
                fontSize: 12,
                color: newRanges.isNotEmpty
                    ? (isDark ? AppColors.darkTextSecondary : Colors.grey.shade700)
                    : Colors.orange.shade700,
                fontStyle: FontStyle.italic,
              ),
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      side: BorderSide(
                        color: isDark
                            ? AppColors.darkBorder
                            : Colors.grey.shade300,
                      ),
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    onPressed: (_isLoading || newRanges.isEmpty)
                        ? null
                        : () => _handleGenerate(existingYears),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primaryGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text('Generate (${newRanges.length})'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// SECTION FORM MODAL
// ============================================================
class SectionFormModal extends ConsumerStatefulWidget {
  final SectionModel? section;
  final int? defaultAcademicYearId;
  final int? defaultGradeLevel;
  const SectionFormModal({
    super.key,
    this.section,
    this.defaultAcademicYearId,
    this.defaultGradeLevel,
  });

  @override
  ConsumerState<SectionFormModal> createState() => _SectionFormModalState();
}

class _SectionFormModalState extends ConsumerState<SectionFormModal> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nameController;
  int? _selectedGradeLevel;
  int? _selectedAcademicYearId;
  int? _selectedTeacherId;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.section?.name ?? '');
    _selectedGradeLevel =
        widget.section?.gradeLevel ?? widget.defaultGradeLevel;
    _selectedAcademicYearId =
        widget.section?.academicYearId ?? widget.defaultAcademicYearId;
    _selectedTeacherId = widget.section?.teacherId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isEditing = widget.section != null;
    final yearsAsync = ref.watch(academicYearsListProvider);
    final gradeLevelsAsync = ref.watch(gradeLevelsListProvider);
    final usersAsync = ref.watch(usersProvider);
    final isNarrow =
        MediaQuery.of(context).size.width < 600 ||
        Theme.of(context).platform == TargetPlatform.android;

    return CustomModal(
      title: isEditing ? 'Edit Section' : 'Add Section',
      icon: Icons.segment,
      maxWidth: 520,
      content: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(isNarrow ? 12 : AppSizes.p20),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppTextField(
                    label: 'Section Name',
                    isRequired: true,
                    hintText: 'e.g., Rizal',
                    controller: _nameController,
                    prefixIcon: Icons.segment,
                    validator: (v) => v?.trim().isEmpty == true
                        ? 'Section name is required'
                        : null,
                  ),
                  const SizedBox(height: AppSizes.p16),
                  gradeLevelsAsync.when(
                    data: (gradeLevels) {
                      final uniqueGrades = <int, GradeLevelModel>{};
                      for (final g in gradeLevels) {
                        uniqueGrades.putIfAbsent(g.level, () => g);
                      }
                      final gradeItems = uniqueGrades.isNotEmpty
                          ? (uniqueGrades.values.toList()
                            ..sort((a, b) => a.level.compareTo(b.level)))
                          : kGradeLevels
                              .map(
                                (g) => GradeLevelModel(
                                  id: g,
                                  level: g,
                                  name: 'Grade $g',
                                ),
                              )
                              .toList();
                      final validLevels = gradeItems.map((g) => g.level).toSet();
                      final safeGradeLevel = validLevels.contains(_selectedGradeLevel)
                          ? _selectedGradeLevel
                          : null;

                      return AppDropdownField<int>(
                        key: ValueKey('section_grade_$safeGradeLevel'),
                        label: 'Grade Level',
                        isRequired: true,
                        hintText: 'Select grade level',
                        prefixIcon: Icons.grade_outlined,
                        value: safeGradeLevel,
                        items: gradeItems.map((g) {
                          return DropdownMenuItem<int>(
                            value: g.level,
                            child: Text(
                              g.name.isNotEmpty ? g.name : 'Grade ${g.level}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          );
                        }).toList(),
                        onChanged: (v) => setState(() => _selectedGradeLevel = v),
                        validator: (v) => v == null ? 'Grade level is required' : null,
                      );
                    },
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (_, _) {
                      final validLevels = kGradeLevels.toSet();
                      final safeGradeLevel = validLevels.contains(_selectedGradeLevel)
                          ? _selectedGradeLevel
                          : null;
                      return AppDropdownField<int>(
                        key: ValueKey('section_grade_fallback_$safeGradeLevel'),
                        label: 'Grade Level',
                        isRequired: true,
                        hintText: 'Select grade level',
                        prefixIcon: Icons.grade_outlined,
                        value: safeGradeLevel,
                        items: kGradeLevels.map((g) {
                          return DropdownMenuItem<int>(
                            value: g,
                            child: Text('Grade $g'),
                          );
                        }).toList(),
                        onChanged: (v) => setState(() => _selectedGradeLevel = v),
                        validator: (v) => v == null ? 'Grade level is required' : null,
                      );
                    },
                  ),
                  const SizedBox(height: AppSizes.p16),
                  yearsAsync.when(
                    data: (years) {
                      final uniqueYears = <int, AcademicYearModel>{};
                      for (final y in years) {
                        uniqueYears.putIfAbsent(y.id, () => y);
                      }
                      final dedupedYears = uniqueYears.values.toList();

                      // Auto-select active year if none selected
                      if (_selectedAcademicYearId == null && dedupedYears.isNotEmpty) {
                        final active = dedupedYears.firstWhere(
                          (y) => y.status == 'active',
                          orElse: () => dedupedYears.first,
                        );
                        _selectedAcademicYearId = active.id;
                      }
                      final validIds = dedupedYears.map((y) => y.id).toSet();
                      final safeYear = validIds.contains(_selectedAcademicYearId)
                          ? _selectedAcademicYearId
                          : null;
                      return AppDropdownField<int>(
                        key: ValueKey('section_year_$safeYear'),
                        label: 'Academic Year',
                        isRequired: true,
                        hintText: 'Select academic year',
                        prefixIcon: Icons.calendar_today_outlined,
                        value: safeYear,
                        items: dedupedYears.map((y) {
                          return DropdownMenuItem<int>(
                            value: y.id,
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    y.yearRange,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (y.status == 'active') ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.success.withValues(
                                        alpha: 0.15,
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Text(
                                      'Active',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: AppColors.success,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        }).toList(),
                        onChanged: (v) =>
                            setState(() => _selectedAcademicYearId = v),
                        validator: (v) =>
                            v == null ? 'Academic year is required' : null,
                      );
                    },
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Text('Error loading academic years: $e'),
                  ),
                  const SizedBox(height: AppSizes.p16),
                  // Class Adviser (Optional)
                  usersAsync.when(
                    data: (users) {
                      final uniqueTeachers = <int, SystemUser>{};
                      for (final u in users) {
                        if (u.role == 'teacher' && u.isActive) {
                          uniqueTeachers.putIfAbsent(u.id, () => u);
                        }
                      }
                      final teachers = uniqueTeachers.values.toList()
                        ..sort((a, b) => a.lastName.compareTo(b.lastName));
                      final validTeacherIds = teachers.map((t) => t.id).toSet();
                      final safeTeacherId = validTeacherIds.contains(_selectedTeacherId)
                          ? _selectedTeacherId
                          : null;
                      return AppDropdownField<int?>(
                        key: ValueKey('section_adviser_$safeTeacherId'),
                        label: 'Class Adviser',
                        isRequired: false,
                        hintText: 'None / Unassigned',
                        prefixIcon: Icons.person_outline,
                        value: safeTeacherId,
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text('None / Unassigned'),
                          ),
                          ...teachers.map((t) {
                            return DropdownMenuItem<int?>(
                              value: t.id,
                              child: Text(
                                '${t.lastName}, ${t.firstName} (@${t.username})',
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }),
                        ],
                        onChanged: (v) => setState(() => _selectedTeacherId = v),
                      );
                    },
                    loading: () => const SizedBox.shrink(),
                    error: (_, _) => const SizedBox.shrink(),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(context),
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              side: BorderSide(
                                color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppSizes.radiusMedium,
                                ),
                              ),
                            ),
                            child: Text(
                              'CANCEL',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: PrimaryButton(
                            label: isEditing ? 'UPDATE' : 'CREATE',
                            isLoading: _isLoading,
                            onPressed: _handleSubmit,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleSubmit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);
    try {
      if (widget.section != null) {
        await ref
            .read(setupMutationProvider.notifier)
            .updateSection(
              id: widget.section!.id,
              name: _nameController.text.trim(),
              gradeLevel: _selectedGradeLevel!,
              academicYearId: _selectedAcademicYearId!,
              teacherId: _selectedTeacherId,
            );
      } else {
        await ref
            .read(setupMutationProvider.notifier)
            .createSection(
              name: _nameController.text.trim(),
              gradeLevel: _selectedGradeLevel!,
              academicYearId: _selectedAcademicYearId!,
              teacherId: _selectedTeacherId,
            );
      }
      if (!mounted) return;
      Navigator.pop(context);
      showSuccessDialog(
        context,
        title: widget.section != null ? 'Section Updated' : 'Section Created',
        message: widget.section != null
            ? 'Section has been successfully updated.'
            : 'Section has been successfully created.',
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        widget.section != null ? 'Update Failed' : 'Creation Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}

// ============================================================
// TEACHER SECTIONS ASSIGN MODAL
// ============================================================
class TeacherSectionsModal extends ConsumerStatefulWidget {
  final SystemUser teacher;
  const TeacherSectionsModal({super.key, required this.teacher});

  @override
  ConsumerState<TeacherSectionsModal> createState() =>
      _TeacherSectionsModalState();
}

class _TeacherSectionsModalState extends ConsumerState<TeacherSectionsModal> {
  final List<int> _selectedSectionIds = [];
  bool _isInitialized = false;
  bool _isLoading = false;
  String _searchQuery = '';
  int? _selectedYearId;

  @override
  Widget build(BuildContext context) {
    final sectionsAsync = ref.watch(sectionsListProvider);
    final teacherSecsAsync = ref.watch(
      teacherSectionsProvider(widget.teacher.id),
    );
    final yearsAsync = ref.watch(academicYearsListProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CustomModal(
      title: 'Assign Sections',
      icon: Icons.edit_note,
      maxWidth: 600,
      headerActions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Text(
            '${widget.teacher.firstName} ${widget.teacher.lastName}',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
      content: SizedBox(
        height: 600,
        child: Column(
          children: [
            Expanded(
              child: sectionsAsync.when(
                data: (allSections) {
                  return teacherSecsAsync.when(
                    data: (assignedSections) {
                      if (!_isInitialized) {
                        _selectedSectionIds
                          ..clear()
                          ..addAll(assignedSections.map((s) => s.id));
                        _isInitialized = true;
                      }

                      return yearsAsync.when(
                        data: (years) {
                          if (years.isEmpty) {
                            return const Center(
                              child: Text('No academic years found.'),
                            );
                          }

                          if (_selectedYearId == null) {
                            final active = years.firstWhere(
                              (y) => y.status == 'active',
                              orElse: () => years.first,
                            );
                            _selectedYearId = active.id;
                          }

                          final activeYearSections = allSections
                              .where((s) => s.academicYearId == _selectedYearId)
                              .toList();

                          return DefaultTabController(
                            length: kGradeLevels.length + 1,
                            child: Column(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    AppSizes.p16,
                                    AppSizes.p16,
                                    AppSizes.p16,
                                    0,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: SizedBox(
                                          height: 48,
                                          child: AppTextField(
                                            hintText: 'Search sections...',
                                            prefixIcon: Icons.search,
                                            onChanged: (val) => setState(
                                              () => _searchQuery = val
                                                  .toLowerCase(),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Container(
                                        height: 48,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
                                          border: Border.all(
                                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<int>(
                                            value: _selectedYearId,
                                            icon: const Icon(
                                              Icons.expand_more,
                                              size: 18,
                                              color: AppColors.primaryGreen,
                                            ),
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                                              fontWeight: FontWeight.w600,
                                            ),
                                            items: years.map((y) {
                                              return DropdownMenuItem(
                                                value: y.id,
                                                child: Text(
                                                  y.yearRange +
                                                      (y.status == 'active'
                                                          ? ' (Active)'
                                                          : ''),
                                                ),
                                              );
                                            }).toList(),
                                            onChanged: (val) {
                                              if (val != null) {
                                                setState(
                                                  () => _selectedYearId = val,
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TabBar(
                                  isScrollable: true,
                                  tabAlignment: TabAlignment.start,
                                  labelColor: AppColors.primaryGreen,
                                  unselectedLabelColor: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                                  indicatorColor: AppColors.primaryGreen,
                                  tabs: [
                                    const Tab(text: 'All'),
                                    ...kGradeLevels.map(
                                      (g) => Tab(text: 'Grade $g'),
                                    ),
                                  ],
                                ),
                                Expanded(
                                  child: TabBarView(
                                    children: [
                                      // ALL tab
                                      (() {
                                        final allGradesSections =
                                            activeYearSections.where((s) {
                                              if (_searchQuery.isNotEmpty &&
                                                  !s.name
                                                      .toLowerCase()
                                                      .contains(_searchQuery)) {
                                                return false;
                                              }
                                              return true;
                                            }).toList();
                                        if (allGradesSections.isEmpty) {
                                          return Center(
                                            child: Text(
                                              'No sections found',
                                              style: TextStyle(
                                                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                                              ),
                                            ),
                                          );
                                        }
                                        return ListView.builder(
                                          padding: const EdgeInsets.all(
                                            AppSizes.p16,
                                          ),
                                          itemCount: allGradesSections.length,
                                          itemBuilder: (context, index) {
                                            final sec =
                                                allGradesSections[index];
                                            final isChecked =
                                                _selectedSectionIds.contains(
                                                  sec.id,
                                                );
                                            return CheckboxListTile(
                                              activeColor:
                                                  AppColors.primaryGreen,
                                              title: Text(
                                                '${sec.name} (Grade ${sec.gradeLevel})',
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  color: isDark ? AppColors.darkTextPrimary : null,
                                                ),
                                              ),
                                              value: isChecked,
                                              onChanged: (val) {
                                                setState(() {
                                                  if (val == true) {
                                                    _selectedSectionIds.add(
                                                      sec.id,
                                                    );
                                                  } else {
                                                    _selectedSectionIds.remove(
                                                      sec.id,
                                                    );
                                                  }
                                                });
                                              },
                                            );
                                          },
                                        );
                                      })(),
                                      // INDIVIDUAL Grade tabs
                                      ...kGradeLevels.map((grade) {
                                        final gradeSections = activeYearSections
                                            .where((s) {
                                              if (s.gradeLevel != grade) {
                                                return false;
                                              }
                                              if (_searchQuery.isNotEmpty &&
                                                  !s.name
                                                      .toLowerCase()
                                                      .contains(_searchQuery)) {
                                                return false;
                                              }
                                              return true;
                                            })
                                            .toList();

                                        if (gradeSections.isEmpty) {
                                          return Center(
                                            child: Text(
                                              'No sections found for Grade $grade',
                                              style: TextStyle(
                                                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade500,
                                              ),
                                            ),
                                          );
                                        }

                                        return ListView.builder(
                                          padding: const EdgeInsets.all(
                                            AppSizes.p16,
                                          ),
                                          itemCount: gradeSections.length,
                                          itemBuilder: (context, index) {
                                            final sec = gradeSections[index];
                                            final isChecked =
                                                _selectedSectionIds.contains(
                                                  sec.id,
                                                );
                                            return CheckboxListTile(
                                              activeColor:
                                                  AppColors.primaryGreen,
                                              title: Text(
                                                sec.name,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  color: isDark ? AppColors.darkTextPrimary : null,
                                                ),
                                              ),
                                              value: isChecked,
                                              onChanged: (val) {
                                                setState(() {
                                                  if (val == true) {
                                                    _selectedSectionIds.add(
                                                      sec.id,
                                                    );
                                                  } else {
                                                    _selectedSectionIds.remove(
                                                      sec.id,
                                                    );
                                                  }
                                                });
                                              },
                                            );
                                          },
                                        );
                                      }),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                        loading: () =>
                            const Center(child: CircularProgressIndicator()),
                        error: (e, _) => Text('Error: $e'),
                      );
                    },
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Text('Error: $e'),
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Text('Error: $e'),
              ),
            ),

            // Action buttons
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.p20,
                vertical: AppSizes.p12,
              ),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: isDark ? AppColors.darkBorder : Colors.grey.shade200)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          side: BorderSide(
                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppSizes.radiusMedium,
                            ),
                          ),
                        ),
                        child: Text(
                          'CANCEL',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: PrimaryButton(
                        label: 'SAVE',
                        isLoading: _isLoading,
                        onPressed: _handleSave,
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

  Future<void> _handleSave() async {
    setState(() => _isLoading = true);
    try {
      await ref
          .read(setupMutationProvider.notifier)
          .updateTeacherSections(
            teacherId: widget.teacher.id,
            sectionIds: _selectedSectionIds,
          );
      if (!mounted) return;
      Navigator.pop(context);
      showSuccessDialog(
        context,
        title: 'Assignments Saved',
        message: 'Teacher sections have been successfully updated.',
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        'Save Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}

// ============================================================
// Keep TeacherManagementScreen as an alias for backward compatibility
// (unused now but prevents any residual reference errors)
// ============================================================
class TeacherManagementScreen extends StatelessWidget {
  const TeacherManagementScreen({super.key});
  @override
  Widget build(BuildContext context) => const TeacherManagementModal();
}
