import 'package:flutter/material.dart';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_sizes.dart';
import '../../shared/inputs/app_text_field.dart';
import '../../shared/dialogs/success_dialog.dart';
import '../../shared/dialogs/error_dialog.dart';
import '../../providers/auth_provider.dart';
import '../../providers/navigation_provider.dart';
import '../../../core/utils/validators.dart';
import 'requirements_settings_screen.dart';
import '../templates/templates_screen.dart';
import '../../shared/widgets/app_error_state.dart';
import 'package:dio/dio.dart';
import '../../shared/dialogs/update_available_dialog.dart';
import '../../providers/setup_provider.dart';
import 'teacher_management_screen.dart';
import '../../providers/system_settings_provider.dart';
import '../../providers/theme_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/users_provider.dart';
import '../../../core/services/haptic_service.dart';
import 'security_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/services/app_update_service.dart';
import '../../../core/services/windows_desktop_service.dart';
import '../capstone_members/capstone_members_screen.dart';
import '../documentation/documentation_screen.dart';
import '../setup/setup_wizard_screen.dart';
import 'widgets/report_issue_modal.dart';
import '../../shared/dialogs/privacy_compliance_dialog.dart';
import '../../shared/widgets/user_avatar.dart';
import '../../shared/widgets/app_guided_tour.dart';
import '../../../domain/entities/user_model.dart';
class TitleCaseTextInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.text.isEmpty) {
      return newValue.copyWith(text: '');
    }

    String newText = '';
    bool capitalizeNext = true;

    for (int i = 0; i < newValue.text.length; i++) {
      String char = newValue.text[i];
      if (capitalizeNext && char.trim().isNotEmpty) {
        newText += char.toUpperCase();
        capitalizeNext = false;
      } else {
        newText += char;
      }
      
      if (char == ' ' || char == '-') {
        capitalizeNext = true;
      }
    }

    return TextEditingValue(
      text: newText,
      selection: newValue.selection,
    );
  }
}

class UpperCaseTextFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    return TextEditingValue(
      text: newValue.text.toUpperCase(),
      selection: newValue.selection,
    );
  }
}


enum SettingsCategory {
  profile,
  reminders,
  uploadQueue,
  appearance,
  about,
}

class SettingsScreen extends ConsumerStatefulWidget {
  final String? userRole;
  const SettingsScreen({super.key, this.userRole});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  // Profile controllers
  final _firstNameCtrl = TextEditingController();
  final _middleNameCtrl = TextEditingController();
  final _lastNameCtrl = TextEditingController();
  final _extCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();

  final _profileFormKey = GlobalKey<FormState>();
  final _tourProfileKey = GlobalKey();
  final _tourSecurityKey = GlobalKey();
  final _tourAdminToolsKey = GlobalKey();
  bool _isCheckingSettingsTour = false;

  int? _lastUserId;
  bool _isProfileLoading = false;
  ProviderSubscription<String>? _tabListener;

  final ScrollController _scrollController = ScrollController();
  bool _showTopFade = false;
  bool _showBottomFade = true;

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final offset = _scrollController.offset;
    final maxExtent = _scrollController.position.maxScrollExtent;
    final showTop = offset > 4;
    final showBottom = maxExtent > 0 && offset < (maxExtent - 8);
    if (showTop != _showTopFade || showBottom != _showBottomFade) {
      setState(() {
        _showTopFade = showTop;
        _showBottomFade = showBottom;
      });
    }
  }


  // Collapsible sections state
  SettingsCategory _selectedCategory = SettingsCategory.profile;
  bool _isCheckingUpdate = false;
  AppUpdateInfo? _updateInfo;
  String? _updateStatusMessage;
  PackageInfo? _packageInfo;
  String? _architectureLabel;
  int _installerCacheSizeBytes = 0;
  final ValueNotifier<int> _subpageRefreshTick = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _subpageRefreshTick.value++;
  }
  bool _isClearingCache = false;

  void _collapseAllSections() {
    _selectedCategory = SettingsCategory.profile;
  }
  void _refreshAllSettingsData() {
    ref.invalidate(academicYearsListProvider);
    ref.invalidate(sectionsListProvider);
    ref.invalidate(gradeLevelsListProvider);
    ref.invalidate(systemSettingsProvider);
    ref.invalidate(profileProvider);
  }

  void _ensureTourTargetVisible(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.3,
        duration: Duration.zero,
      );
    }
  }

  void _startSettingsTour({int? markUserId}) {
    if (!mounted) return;
    final isAdmin = widget.userRole == 'admin';
    final steps = <TourStep>[
      TourStep(
        id: 'settings_profile',
        title: 'Profile & Avatar',
        description:
            'Update your details, upload & crop a custom profile picture, or choose from 12 free preset avatars.',
        icon: Icons.person_outline_rounded,
        targetKey: _tourProfileKey,
        onBeforeStep: () => _ensureTourTargetVisible(_tourProfileKey),
      ),
      TourStep(
        id: 'settings_security',
        title: 'Account Security & Devices',
        description:
            'Set up 2FA, biometric or device lock sign-in, and instantly sign out any other logged-in device remotely.',
        icon: Icons.security_rounded,
        targetKey: _tourSecurityKey,
        onBeforeStep: () => _ensureTourTargetVisible(_tourSecurityKey),
      ),
      if (isAdmin)
        TourStep(
          id: 'settings_admin_tools',
          title: 'Requirements, Templates & Classes',
          description:
              'Customize mandatory JHS/SHS document requirements, official templates, and academic years/sections.',
          icon: Icons.folder_copy_outlined,
          targetKey: _tourAdminToolsKey,
          onBeforeStep: () => _ensureTourTargetVisible(_tourAdminToolsKey),
        )
      else
        TourStep(
          id: 'settings_appearance_support',
          title: 'Appearance & Support',
          description:
              'Switch Light/Dark themes, adjust preferences, or replay the Guided Tour anytime under About & Support.',
          icon: Icons.palette_outlined,
          targetKey: _tourAdminToolsKey,
          onBeforeStep: () => _ensureTourTargetVisible(_tourAdminToolsKey),
        ),
    ];

    GuidedTourService.start(
      context,
      steps: steps,
      onComplete: () {
        if (markUserId != null) {
          GuidedTourService.markCompleted(markUserId, scope: 'settings');
        }
      },
    );
  }

  Future<void> _maybeAutoStartSettingsTour() async {
    if (_isCheckingSettingsTour) return;
    _isCheckingSettingsTour = true;
    try {
      await Future.delayed(const Duration(milliseconds: 800));
      if (!mounted ||
          GuidedTourService.isRunning ||
          ref.read(activeTabProvider) != 'Settings') {
        return;
      }
      final user = ref.read(profileProvider).valueOrNull;
      if (user == null) return;
      final shouldStart = await GuidedTourService.shouldAutoStart(
        user.id,
        scope: 'settings',
      );
      if (!mounted ||
          !shouldStart ||
          GuidedTourService.isRunning ||
          ref.read(activeTabProvider) != 'Settings') {
        return;
      }
      _startSettingsTour(markUserId: user.id);
    } finally {
      _isCheckingSettingsTour = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadPackageInfo();
    _checkForUpdatesSilently();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onScroll();
      _refreshAllSettingsData();
      _maybeAutoStartSettingsTour();
      _tabListener = ref.listenManual<String>(activeTabProvider, (
        previous,
        next,
      ) {
        if (!mounted) return;
        if (previous == 'Settings' && next != 'Settings') {
          setState(() {
            _collapseAllSections();
          });
        }
        if (next == 'Settings') {
          _refreshAllSettingsData();
          if (previous != 'Settings') {
            setState(() {
              _collapseAllSections();
            });
            _firstNameCtrl.clear();
            _middleNameCtrl.clear();
            _lastNameCtrl.clear();
            _extCtrl.clear();
            _phoneCtrl.clear();
            _emailCtrl.clear();
            _profileFormKey.currentState?.reset();
            _lastUserId = null;
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _onScroll();
              _maybeAutoStartSettingsTour();
            }
          });
        }
      });
    });
  }

  @override
  void dispose() {
    _subpageRefreshTick.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _tabListener?.close();
    _firstNameCtrl.dispose();
    _middleNameCtrl.dispose();
    _lastNameCtrl.dispose();
    _extCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }

  bool _hasProfileChanges() {
    final user = ref.read(profileProvider).asData?.value;
    if (user == null) return false;
    
    return _firstNameCtrl.text.trim() != user.firstName ||
           _middleNameCtrl.text.trim() != (user.middleName ?? '') ||
           _lastNameCtrl.text.trim() != user.lastName ||
           _extCtrl.text.trim() != (user.extension ?? '') ||
           _phoneCtrl.text.trim() != (user.phone ?? '') ||
           _emailCtrl.text.trim() != (user.email ?? '');
  }

  void _revertProfileChanges() {
    final user = ref.read(profileProvider).asData?.value;
    if (user != null) {
      _firstNameCtrl.text = user.firstName;
      _middleNameCtrl.text = user.middleName ?? '';
      _lastNameCtrl.text = user.lastName;
      _extCtrl.text = user.extension ?? '';
      _phoneCtrl.text = user.phone ?? '';
      _emailCtrl.text = user.email ?? '';
    }
  }

  Future<bool> _promptToConfirmSave() async {
    final ctrl = TextEditingController();
    final dialogFormKey = GlobalKey<FormState>();

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Confirm Changes'),
          content: Form(
            key: dialogFormKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Type "CONFIRM" to save your profile changes.'),
                const SizedBox(height: 16),
                AppTextField(
                  hintText: 'CONFIRM',
                  controller: ctrl,
                  validator: (v) {
                    if (v == null || v.trim().toUpperCase() != 'CONFIRM') {
                      return 'Please type CONFIRM';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL', style: TextStyle(color: Colors.grey)),
            ),
            TextButton(
              onPressed: () {
                if (dialogFormKey.currentState!.validate()) {
                  Navigator.pop(ctx, true);
                }
              },
              child: const Text(
                'SAVE',
                style: TextStyle(
                  color: AppColors.primaryGreen,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        );
      },
    );

    return result ?? false;
  }

  Future<bool> _handleUpdateProfile() async {
    if (!(_profileFormKey.currentState?.validate() ?? false)) {
      return false;
    }

    final isConfirmed = await _promptToConfirmSave();
    if (!isConfirmed) {
      return false;
    }

    setState(() => _isProfileLoading = true);
    try {
      final repo = ref.read(authRepositoryProvider);
      await repo.updateProfile(
        firstName: _firstNameCtrl.text.trim(),
        middleName: _middleNameCtrl.text.trim(),
        lastName: _lastNameCtrl.text.trim(),
        extension: _extCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        email: _emailCtrl.text.trim(),
      );
      ref.invalidate(profileProvider);
      if (!mounted) return true;
      showSuccessDialog(context, message: 'Profile updated successfully!');
      return true;
    } catch (e) {
      if (!mounted) return false;
      showErrorDialog(
        context,
        'Update Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
      _revertProfileChanges();
      return false;
    } finally {
      if (mounted) setState(() => _isProfileLoading = false);
    }
  }

  Future<bool> _handleProfileBackNavigation(BuildContext navContext) async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_hasProfileChanges()) return true;

    final action = await showDialog<String>(
      context: navContext,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved Changes'),
        content: const Text(
          'You have unsaved profile changes. Would you like to save or discard them before leaving?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('keep'),
            child: const Text('Keep Editing'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('discard'),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Discard'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop('save'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryGreen,
              foregroundColor: Colors.white,
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (action == 'discard') {
      if (mounted) {
        setState(() => _revertProfileChanges());
      }
      return true;
    }
    if (action == 'save') {
      return await _handleUpdateProfile();
    }
    return false;
  }




  Future<void> _handleDeactivateAccount(BuildContext context, WidgetRef ref) async {
    // Step 1: First confirmation
    final step1 = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final isNarrow =
            MediaQuery.of(ctx).size.width < 600 ||
            Theme.of(ctx).platform == TargetPlatform.android;
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: AppColors.error, size: 28),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Deactivate Account',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: AppColors.error,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'Deactivating your account will immediately revoke your access to the system.\n\n'
            'Your data and records will be preserved. An administrator can reactivate your account later.\n\n'
            'Are you sure you want to continue?',
          ),
          actions: [
            if (isNarrow)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.error,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('YES, CONTINUE'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('CANCEL'),
                  ),
                ],
              )
            else
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('CANCEL', style: TextStyle(color: Colors.grey)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.error,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('YES, CONTINUE'),
                  ),
                ],
              ),
          ],
        );
      },
    );

    if (step1 != true) return;

    // Brief delay to allow Step 1 dialog transition to complete
    await Future.delayed(const Duration(milliseconds: 150));
    if (!context.mounted) return;

    // Step 2: Type DEACTIVATE confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const _DeactivateConfirmationDialog(),
    );

    if (confirmed != true) return;

    // Brief delay to allow dialog pop animation to finish before logout invalidates tree
    await Future.delayed(const Duration(milliseconds: 200));
    if (!context.mounted) return;

    try {
      await ref.read(authProvider.notifier).requestSelfDeactivation();
      // requestSelfDeactivation calls logout() internally — app will navigate to login
    } catch (e) {
      if (!context.mounted) return;
      showErrorDialog(
        context,
        'Deactivation Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
    }
  }

  bool _isSendingManualReminder = false;

  Future<void> _handleManualRemindTeachers() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.mark_email_read_outlined, color: AppColors.primaryGreen, size: 24),
            SizedBox(width: 8),
            Expanded(child: Text('Send Teacher Reminders')),
          ],
        ),
        content: const Text(
          'Send reminder emails to all active advisory teachers with the list of students in their assigned sections who currently have missing document requirements?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryGreen,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('SEND REMINDERS'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSendingManualReminder = true);
    try {
      final res = await ref.read(usersProvider.notifier).remindTeachers();
      if (!mounted) return;
      showSuccessDialog(
        context,
        title: 'Reminders Sent',
        message: res['message']?.toString() ?? 'Teacher reminders sent successfully.',
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        'Reminder Failed',
        e.toString().replaceAll('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _isSendingManualReminder = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(activeTabProvider, (previous, next) {
      if (next == 'Settings') {
        _refreshAllSettingsData();
      }
    });
    final profileAsync = ref.watch(profileProvider);
    final pendingCategory = ref.watch(pendingSettingsCategoryProvider);

    if (pendingCategory == 'profile' && profileAsync.valueOrNull != null) {
      final targetUser = profileAsync.valueOrNull!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (ref.read(pendingSettingsCategoryProvider) != 'profile') return;
        ref.read(pendingSettingsCategoryProvider.notifier).state = null;
        if (MediaQuery.of(context).size.width < 800) {
          _openSubpage(context, SettingsCategory.profile, targetUser);
        } else {
          setState(() => _selectedCategory = SettingsCategory.profile);
        }
      });
    }

    return KeyedSubtree(
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          FocusManager.instance.primaryFocus?.unfocus();
        },
        child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
        child: profileAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => AppErrorState.fromError(
            error: err,
            onRetry: () => ref.invalidate(profileProvider),
          ),
          data: (user) {
            if (_lastUserId != user.id) {
              Future.microtask(() {
                if (mounted) {
                  _firstNameCtrl.text = user.firstName;
                  _middleNameCtrl.text = user.middleName ?? '';
                  _lastNameCtrl.text = user.lastName;
                  _extCtrl.text = user.extension ?? '';
                  _phoneCtrl.text = user.phone ?? '';
                  _emailCtrl.text = user.email ?? '';
                  setState(() => _lastUserId = user.id);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      _onScroll();
                      _maybeAutoStartSettingsTour();
                    }
                  });
                }
              });
            }

            final isDark = Theme.of(context).brightness == Brightness.dark;
            final isMobile = MediaQuery.sizeOf(context).width < 800;

            return isMobile
                ? _buildMobileMasterMenu(user, isDark)
                : _buildDesktopMasterDetail(user, isDark);
          },
        ),
      ),
    ),
  ),
);
}

  Widget _buildDesktopMasterDetail(UserModel user, bool isDark) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSizes.p24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 280,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(scrollbars: false),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: AppSizes.p24),
                    child: _buildDesktopSidebar(user, isDark),
                  ),
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    0,
                    AppSizes.p24,
                    8,
                    AppSizes.p48,
                  ),
                  child: _buildActiveDetail(user, isDark),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _userInitials(UserModel user) {
    final first = user.firstName.trim();
    final last = user.lastName.trim();
    if (first.isNotEmpty && last.isNotEmpty) {
      return '${first[0]}${last[0]}'.toUpperCase();
    }
    if (first.isNotEmpty) return first[0].toUpperCase();
    if (last.isNotEmpty) return last[0].toUpperCase();
    return 'U';
  }

  Future<void> _openAvatarPicker(
    BuildContext pickerContext,
    UserModel user,
  ) async {
    HapticService.light();
    final result = await AvatarPickerDialog.show(
      pickerContext,
      initials: _userInitials(user),
      currentAvatarUrl: user.avatarUrl,
      onUploadFile: (file) async {
        final url = await ref.read(authProvider.notifier).uploadAvatarFile(file);
        ref.invalidate(usersProvider);
        return url;
      },
      onSelectPreset: (presetId) async {
        final url = await ref
            .read(authProvider.notifier)
            .setAvatarPreset(presetId);
        ref.invalidate(usersProvider);
        return url;
      },
      onRemove: () async {
        await ref.read(authProvider.notifier).removeAvatar();
        ref.invalidate(usersProvider);
      },
    );
    if (result != null && mounted) {
      ref.invalidate(profileProvider);
      ref.invalidate(usersProvider);
    }
  }

  Widget _buildDesktopSidebar(UserModel user, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : Colors.white,
        borderRadius: BorderRadius.circular(AppSizes.radiusLarge),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        ),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.25)
                : Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkSurface2 : const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark ? Colors.white12 : const Color(0xFFE5E7EB),
              ),
            ),
            child: Row(
              children: [
                UserAvatar(
                  avatarUrl: user.avatarUrl,
                  initials: _userInitials(user),
                  radius: 20,
                  backgroundColor: AppColors.primaryGreen,
                  textColor: Colors.white,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${user.firstName} ${user.lastName}',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.primaryGreen.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          user.role.toUpperCase().replaceAll('_', ' '),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primaryGreen,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),
          _buildSidebarGroupLabel('ACCOUNT', isDark),
          _buildSidebarNavItem(
            key: _tourProfileKey,
            icon: Icons.person_outline_rounded,
            title: 'Profile Details',
            category: SettingsCategory.profile,
            isDark: isDark,
          ),
          _buildSidebarActionTile(
            key: _tourSecurityKey,
            icon: Icons.security_rounded,
            title: 'Account Security',
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SecurityScreen(
                    user: user,
                    onDeactivateAccount: _handleDeactivateAccount,
                  ),
                ),
              );
            },
            isDark: isDark,
          ),
          const SizedBox(height: 12),
          if (widget.userRole == 'admin') ...[
            _buildSidebarGroupLabel('ADMINISTRATION', isDark),
            _buildSidebarNavItem(
              icon: Icons.mark_email_read_outlined,
              title: 'Remind Teachers',
              category: SettingsCategory.reminders,
              isDark: isDark,
            ),
            _buildSidebarNavItem(
              icon: Icons.queue_outlined,
              title: 'Upload & Queue',
              category: SettingsCategory.uploadQueue,
              isDark: isDark,
            ),
            _buildSidebarActionTile(
              key: _tourAdminToolsKey,
              icon: Icons.folder_copy_outlined,
              title: 'Document Requirements',
              onTap: () => RequirementsModal.open(context),
              isDark: isDark,
            ),
            _buildSidebarActionTile(
              icon: Icons.file_present_rounded,
              title: 'Document Templates',
              onTap: () => TemplatesModal.open(context),
              isDark: isDark,
            ),
            _buildSidebarActionTile(
              icon: Icons.manage_accounts_outlined,
              title: 'Academic & Classes',
              subtitle: 'Academic years, classes, teachers & auto-graduation',
              onTap: () => TeacherManagementModal.open(context),
              isDark: isDark,
            ),
            const SizedBox(height: 12),
          ],
          _buildSidebarGroupLabel('PREFERENCES & SYSTEM', isDark),
          _buildSidebarNavItem(
            key: widget.userRole == 'admin' ? null : _tourAdminToolsKey,
            icon: Icons.palette_outlined,
            title: 'Appearance & Feedback',
            category: SettingsCategory.appearance,
            isDark: isDark,
          ),
          _buildSidebarNavItem(
            icon: Icons.info_outline_rounded,
            title: 'About & Support',
            category: SettingsCategory.about,
            isDark: isDark,
            badge: (_updateInfo?.hasUpdate ?? false) ? _buildUpdateBadge() : null,
          ),
        ],
      ),
    );
  }

  Widget _buildUpdateBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.primaryGreen.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: AppColors.primaryGreen.withValues(alpha: 0.35),
        ),
      ),
      child: const Text(
        'Update',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: AppColors.primaryGreen,
        ),
      ),
    );
  }

  Widget _buildSidebarNavItem({
    Key? key,
    required IconData icon,
    required String title,
    required SettingsCategory category,
    required bool isDark,
    Widget? badge,
  }) {
    final isSelected = _selectedCategory == category;
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          HapticService.light();
          setState(() => _selectedCategory = category);
          if (category == SettingsCategory.about) {
            _refreshInstallerCacheSize();
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: isSelected
                ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.2 : 0.1)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: isSelected
                ? const Border(
                    left: BorderSide(
                      color: AppColors.primaryGreen,
                      width: 3.5,
                    ),
                  )
                : null,
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: isSelected
                    ? AppColors.primaryGreen
                    : (isDark ? AppColors.darkTextSecondary : Colors.grey.shade700),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected
                        ? (isDark ? Colors.white : AppColors.primaryGreen)
                        : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 8),
                badge,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarActionTile({
    Key? key,
    required IconData icon,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          HapticService.light();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade700,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 16,
                color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarGroupLabel(String label, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.8,
          color: isDark ? AppColors.darkTextMuted : Colors.grey.shade500,
        ),
      ),
    );
  }

  Widget _buildActiveDetail(UserModel user, bool isDark) {
    final helpButton = GuidedTourHelpButton(
      onPressed: () => _startSettingsTour(),
      tooltip: 'Settings Guide',
    );
    switch (_selectedCategory) {
      case SettingsCategory.profile:
        return _buildSectionCard(
          title: 'Profile Details',
          subtitle: 'Manage your personal details, credentials, and contact info.',
          icon: Icons.person_outline_rounded,
          headerTrailing: helpButton,
          child: _buildProfileSection(user, isDark),
        );
      case SettingsCategory.reminders:
        return _buildSectionCard(
          title: 'Remind Teachers',
          subtitle: 'Automated email dispatch for grading deadlines and missing documents.',
          icon: Icons.mark_email_read_outlined,
          headerTrailing: helpButton,
          child: _buildTeacherRemindersSection(isDark),
        );
      case SettingsCategory.uploadQueue:
        return _buildSectionCard(
          title: 'Batch Upload & Queue Limit',
          subtitle: 'Configure max queued documents and worker concurrency for DepEd hardware.',
          icon: Icons.queue_outlined,
          headerTrailing: helpButton,
          child: _buildUploadQueueSection(isDark),
        );
      case SettingsCategory.appearance:
        return _buildSectionCard(
          title: 'Appearance & Feedback',
          subtitle: 'Personalize themes, haptic feedback, and audio effects.',
          icon: Icons.palette_outlined,
          headerTrailing: helpButton,
          child: _buildAppearanceSection(isDark),
        );
      case SettingsCategory.about:
        return _buildSectionCard(
          title: 'About, Support & System Information',
          subtitle: 'App version, diagnostics, documentation, and local storage cache.',
          icon: Icons.info_outline_rounded,
          headerTrailing: helpButton,
          child: _buildAboutSection(isDark),
        );
    }
  }

  Widget _buildMobileMasterMenu(UserModel user, bool isDark) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AppSizes.p16, AppSizes.p20, AppSizes.p16, AppSizes.p48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildSidebarGroupLabel('ACCOUNT', isDark),
              const Spacer(),
              GuidedTourHelpButton(
                onPressed: () => _startSettingsTour(),
                tooltip: 'Settings Guide',
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildMobileProfileCard(user, isDark, key: _tourProfileKey),
          const SizedBox(height: 20),
          _buildSidebarGroupLabel('ACCOUNT SECURITY', isDark),
          const SizedBox(height: 6),
          _buildMobileGroupedCard([
            _buildMobileTile(
              key: _tourSecurityKey,
              icon: Icons.security_rounded,
              title: 'Account Security',
              subtitle: '2FA, session timeouts & password security',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SecurityScreen(
                      user: user,
                      onDeactivateAccount: _handleDeactivateAccount,
                    ),
                  ),
                );
              },
              isDark: isDark,
            ),
          ], isDark),
          const SizedBox(height: 20),
          if (widget.userRole == 'admin') ...[
            _buildSidebarGroupLabel('ADMINISTRATION', isDark),
            const SizedBox(height: 6),
            _buildMobileGroupedCard([
              _buildMobileTile(
                key: _tourAdminToolsKey,
                icon: Icons.folder_copy_outlined,
                title: 'Document Requirements',
                subtitle: 'Configure JHS & SHS requirements',
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => RequirementsModal.open(context),
                isDark: isDark,
              ),
              _buildMobileTileDivider(isDark),
              _buildMobileTile(
                icon: Icons.file_present_rounded,
                title: 'Document Templates',
                subtitle: 'Manage DepEd form templates & files',
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => TemplatesModal.open(context),
                isDark: isDark,
              ),
              _buildMobileTileDivider(isDark),
              _buildMobileTile(
                icon: Icons.manage_accounts_outlined,
                title: 'Academic & Class Management',
                subtitle: 'Academic years, classes, teachers & auto-graduation',
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => TeacherManagementModal.open(context),
                isDark: isDark,
              ),
              _buildMobileTileDivider(isDark),
              _buildMobileTile(
                icon: Icons.mark_email_read_outlined,
                title: 'Remind Teachers',
                subtitle: 'Teacher deadline email reminders',
                onTap: () => _openSubpage(context, SettingsCategory.reminders, user),
                isDark: isDark,
              ),
              _buildMobileTileDivider(isDark),
              _buildMobileTile(
                icon: Icons.queue_outlined,
                title: 'Upload & Queue',
                subtitle: 'Batch queue limit & concurrency',
                onTap: () => _openSubpage(context, SettingsCategory.uploadQueue, user),
                isDark: isDark,
              ),
            ], isDark),
            const SizedBox(height: 20),
          ],
          _buildSidebarGroupLabel('PREFERENCES', isDark),
          const SizedBox(height: 6),
          _buildMobileGroupedCard([
            _buildMobileTile(
              key: widget.userRole == 'admin' ? null : _tourAdminToolsKey,
              icon: Icons.palette_outlined,
              title: 'Appearance & Feedback',
              subtitle: 'Themes, sound effects & haptics',
              onTap: () => _openSubpage(context, SettingsCategory.appearance, user),
              isDark: isDark,
            ),
          ], isDark),
          const SizedBox(height: 20),
          _buildSidebarGroupLabel('SYSTEM', isDark),
          const SizedBox(height: 6),
          _buildMobileGroupedCard([
            _buildMobileTile(
              icon: Icons.info_outline_rounded,
              title: 'About & Support',
              subtitle: _packageInfo != null
                  ? 'v${_packageInfo!.version} • Diagnostics, docs & cache'
                  : 'Diagnostics, docs & cache',
              onTap: () => _openSubpage(context, SettingsCategory.about, user),
              isDark: isDark,
              trailing: (_updateInfo?.hasUpdate ?? false)
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildUpdateBadge(),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
                          size: 22,
                        ),
                      ],
                    )
                  : null,
            ),
          ], isDark),
        ],
      ),
    );
  }

  Widget _buildMobileProfileCard(UserModel user, bool isDark, {Key? key}) {
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openSubpage(context, SettingsCategory.profile, user),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkSurfaceCard : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
            ),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? Colors.black.withValues(alpha: 0.25)
                    : Colors.black.withValues(alpha: 0.03),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              UserAvatar(
                avatarUrl: user.avatarUrl,
                initials: _userInitials(user),
                radius: 26,
                backgroundColor: AppColors.primaryGreen,
                textColor: Colors.white,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${user.firstName} ${user.lastName}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      user.email ?? 'No email',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: AppColors.primaryGreen.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        user.role.toUpperCase().replaceAll('_', ' '),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primaryGreen,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
                size: 24,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileGroupedCard(List<Widget> children, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        ),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.25)
                : Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: children,
      ),
    );
  }

  Widget _buildMobileTile({
    Key? key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required bool isDark,
    Widget? trailing,
  }) {
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticService.light();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: AppColors.primaryGreen, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              trailing ??
                  Icon(
                    Icons.chevron_right_rounded,
                    color: isDark ? AppColors.darkTextMuted : Colors.grey.shade400,
                    size: 22,
                  ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTileDivider(bool isDark) {
    return Divider(
      height: 1,
      thickness: 1,
      indent: 52,
      color: isDark ? Colors.white10 : Colors.grey.shade100,
    );
  }

  void _openSubpage(BuildContext context, SettingsCategory category, UserModel user) {
    HapticService.light();
    if (category == SettingsCategory.about) {
      _refreshInstallerCacheSize();
    }

    String title;
    String subtitle;
    IconData icon;
    Widget Function(bool) builder;

    switch (category) {
      case SettingsCategory.profile:
        title = 'Profile Details';
        subtitle = 'Manage your personal details and credentials';
        icon = Icons.person_outline_rounded;
        builder = (isDark) => _buildProfileSection(user, isDark);
        break;
      case SettingsCategory.reminders:
        title = 'Remind Teachers';
        subtitle = 'Teacher deadline email reminders';
        icon = Icons.mark_email_read_outlined;
        builder = (isDark) => _buildTeacherRemindersSection(isDark);
        break;
      case SettingsCategory.uploadQueue:
        title = 'Upload & Queue';
        subtitle = 'Batch queue limit & concurrency';
        icon = Icons.queue_outlined;
        builder = (isDark) => _buildUploadQueueSection(isDark);
        break;
      case SettingsCategory.appearance:
        title = 'Appearance & Feedback';
        subtitle = 'Themes, sound effects & haptics';
        icon = Icons.palette_outlined;
        builder = (isDark) => _buildAppearanceSection(isDark);
        break;
      case SettingsCategory.about:
        title = 'About & Support';
        subtitle = 'System info, diagnostics & cache';
        icon = Icons.info_outline_rounded;
        builder = (isDark) => _buildAboutSection(isDark);
        break;
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) {
          final isDark = Theme.of(ctx).brightness == Brightness.dark;
          final isProfilePage = category == SettingsCategory.profile;
          var allowProfilePop = false;
          return StatefulBuilder(
            builder: (routeCtx, setRouteState) {
              Future<void> triggerProfileBack() async {
                if (!isProfilePage) {
                  Navigator.of(routeCtx).pop();
                  return;
                }
                final shouldPop = await _handleProfileBackNavigation(routeCtx);
                if (shouldPop && routeCtx.mounted) {
                  setRouteState(() => allowProfilePop = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (routeCtx.mounted) {
                      Navigator.of(routeCtx).pop();
                    }
                  });
                }
              }

              return PopScope(
                canPop: !isProfilePage || allowProfilePop,
                onPopInvokedWithResult: (didPop, result) async {
                  if (didPop || !isProfilePage) return;
                  await triggerProfileBack();
                },
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): triggerProfileBack,
                  },
                  child: Focus(
                    autofocus: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                      child: Scaffold(
                        backgroundColor:
                            isDark ? AppColors.darkPageBackground : AppColors.pageBackground,
                        appBar: AppBar(
                          backgroundColor:
                              isDark ? AppColors.darkSurfaceCard : AppColors.primaryGreen,
                          foregroundColor: Colors.white,
                          iconTheme: const IconThemeData(color: Colors.white),
                          elevation: 1,
                          title: Text(
                            title,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                              color: Colors.white,
                            ),
                          ),
                          leading: IconButton(
                            icon: const Icon(Icons.arrow_back, color: Colors.white),
                            onPressed: triggerProfileBack,
                          ),
                        ),
                        body: SingleChildScrollView(
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.all(AppSizes.p16),
                          child: _buildSectionCard(
                            title: title,
                            subtitle: subtitle,
                            icon: icon,
                            child: ValueListenableBuilder<int>(
                              valueListenable: _subpageRefreshTick,
                              builder: (_, _, _) => builder(isDark),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildSectionCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Widget child,
    Widget? headerTrailing,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(AppSizes.radiusLarge),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.25)
                : Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        ),
      ),
      padding: EdgeInsets.all(
        MediaQuery.sizeOf(context).width < 600 ? AppSizes.p16 : AppSizes.p24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: AppColors.primaryGreen, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (headerTrailing != null) ...[
                const SizedBox(width: 8),
                headerTrailing,
              ],
            ],
          ),
          const SizedBox(height: 18),
          const Divider(),
          const SizedBox(height: 18),
          child,
        ],
      ),
    );
  }

  Widget _buildProfileSection(UserModel user, bool isDark) {
    return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Consumer(
                              builder: (context, ref, _) {
                                final liveUser =
                                    ref.watch(authProvider).valueOrNull ??
                                    ref.watch(profileProvider).valueOrNull ??
                                    user;
                                return Row(
                                  children: [
                                    UserAvatar(
                                      avatarUrl: liveUser.avatarUrl,
                                      initials: _userInitials(liveUser),
                                      radius: 28,
                                      backgroundColor: AppColors.primaryGreen,
                                      textColor: Colors.white,
                                      showEditBadge: true,
                                      onTap: () =>
                                          _openAvatarPicker(context, liveUser),
                                    ),
                                    const SizedBox(width: AppSizes.p16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '${liveUser.firstName} ${liveUser.lastName}',
                                            style: const TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Role: ${liveUser.role.toUpperCase().replaceAll('_', ' ')}',
                                            style: TextStyle(
                                              fontSize: 13,
                                              color:
                                                  Theme.of(context).brightness ==
                                                      Brightness.dark
                                                  ? AppColors.darkTextSecondary
                                                  : Colors.grey,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          TextButton.icon(
                                            onPressed: () => _openAvatarPicker(
                                              context,
                                              liveUser,
                                            ),
                                            icon: const Icon(
                                              Icons.photo_camera_outlined,
                                              size: 15,
                                            ),
                                            label: const Text('Change Photo'),
                                            style: TextButton.styleFrom(
                                              foregroundColor:
                                                  AppColors.primaryGreen,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                    vertical: 2,
                                                  ),
                                              minimumSize: Size.zero,
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              textStyle: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (_isProfileLoading)
                                      const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: AppSizes.p20),
                            Form(
                              key: _profileFormKey,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AppTextField(
                                hintText: 'First Name',
                                prefixIcon: Icons.badge_outlined,
                                controller: _firstNameCtrl,
                                textCapitalization: TextCapitalization.words,
                                inputFormatters: [TitleCaseTextInputFormatter()],
                                validator: (v) =>
                                    AppValidators.validateRequired(v, 'First Name'),
                              ),
                              const SizedBox(height: AppSizes.p16),
                              AppTextField(
                                hintText: 'Middle Name (Optional)',
                                prefixIcon: Icons.badge_outlined,
                                controller: _middleNameCtrl,
                                textCapitalization: TextCapitalization.words,
                                inputFormatters: [TitleCaseTextInputFormatter()],
                              ),
                              const SizedBox(height: AppSizes.p16),
                              AppTextField(
                                hintText: 'Last Name',
                                prefixIcon: Icons.badge_outlined,
                                controller: _lastNameCtrl,
                                textCapitalization: TextCapitalization.words,
                                inputFormatters: [TitleCaseTextInputFormatter()],
                                validator: (v) =>
                                    AppValidators.validateRequired(v, 'Last Name'),
                              ),
                              const SizedBox(height: AppSizes.p16),
                              Autocomplete<String>(
                                optionsBuilder: (TextEditingValue textEditingValue) {
                                  const commonExts = ['Jr.', 'Sr.', 'II', 'III', 'IV'];
                                  if (textEditingValue.text.isEmpty) {
                                    return commonExts;
                                  }
                                  return commonExts.where(
                                    (ext) => ext
                                        .toLowerCase()
                                        .contains(textEditingValue.text.toLowerCase()),
                                  );
                                },
                                onSelected: (String selection) {
                                  _extCtrl.text = selection;
                                },
                                fieldViewBuilder: (
                                  context,
                                  controller,
                                  focusNode,
                                  onEditingComplete,
                                ) {
                                  controller.addListener(() {
                                    if (_extCtrl.text != controller.text) {
                                      _extCtrl.text = controller.text;
                                    }
                                  });
                                  if (controller.text.isEmpty &&
                                      _extCtrl.text.isNotEmpty) {
                                    controller.text = _extCtrl.text;
                                  }
                                  return AppTextField(
                                    hintText: 'Suffix (Optional)',
                                    prefixIcon: Icons.text_format,
                                    controller: controller,
                                    focusNode: focusNode,
                                    textCapitalization:
                                        TextCapitalization.characters,
                                    inputFormatters: [UpperCaseTextFormatter()],
                                  );
                                },
                              ),
                              const SizedBox(height: AppSizes.p16),
                              AppTextField(
                                hintText: 'Phone Number (Optional, starts with 09)',
                                prefixIcon: Icons.phone_outlined,
                                controller: _phoneCtrl,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(11),
                                ],
                                keyboardType: TextInputType.phone,
                                validator: AppValidators.validatePhone,
                              ),
                              const SizedBox(height: AppSizes.p16),
                              AppTextField(
                                hintText: 'Email Address',
                                prefixIcon: Icons.email_outlined,
                                controller: _emailCtrl,
                                keyboardType: TextInputType.emailAddress,
                                validator: AppValidators.validateEmail,
                              ),
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _emailCtrl,
                                builder: (context, value, child) {
                                  final text = value.text;
                                  if (!text.contains('@')) return const SizedBox.shrink();
                                  
                                  final parts = text.split('@');
                                  final domainPart = parts.length > 1 ? parts[1].toLowerCase() : '';
                                  
                                  final commonDomains = ['gmail.com', 'yahoo.com', 'outlook.com', 'hotmail.com'];
                                  final suggestions = commonDomains.where((d) => d.startsWith(domainPart) && d != domainPart).toList();
                                  
                                  if (suggestions.isEmpty) return const SizedBox.shrink();

                                  return Padding(
                                    padding: const EdgeInsets.only(top: 8.0),
                                    child: Wrap(
                                      spacing: 8.0,
                                      children: suggestions.map((domain) => ActionChip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(domain, style: const TextStyle(fontSize: 12)),
                                        onPressed: () {
                                          final newText = '${parts[0]}@$domain';
                                          _emailCtrl.text = newText;
                                          _emailCtrl.selection = TextSelection.collapsed(offset: newText.length);
                                        },
                                      )).toList(),
                                    ),
                                  );
                                }
                              ),
                              ListenableBuilder(
                                listenable: Listenable.merge([
                                  _firstNameCtrl,
                                  _middleNameCtrl,
                                  _lastNameCtrl,
                                  _extCtrl,
                                  _phoneCtrl,
                                  _emailCtrl,
                                ]),
                                builder: (context, _) {
                                  if (!_hasProfileChanges()) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(top: AppSizes.p16),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        TextButton(
                                          onPressed: () {
                                            FocusManager.instance.primaryFocus?.unfocus();
                                            setState(() {
                                              _revertProfileChanges();
                                            });
                                          },
                                          child: const Text('Cancel'),
                                        ),
                                        const SizedBox(width: 8),
                                        ElevatedButton(
                                          onPressed: _isProfileLoading ? null : _handleUpdateProfile,
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: AppColors.primaryGreen,
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 10,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                          ),
                                          child: const Text('Save Profile'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                             ],
                           ),
                         ),
                       ],
    );
  }

  Widget _buildFunctionalCard({
    required bool isDark,
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    required Widget child,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface2 : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: AppColors.primaryGreen, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _buildTeacherRemindersSection(bool isDark) {
    return Consumer(
                          builder: (context, ref, _) {
                            final sysSettingsAsync = ref.watch(systemSettingsProvider);
                            final settingsMap = sysSettingsAsync.asData?.value ?? {};
                            final isRemindEnabled =
                                (settingsMap['remind_teachers_due_date_enabled'] ?? 'false') == 'true';
                            final reminderDays =
                                int.tryParse(settingsMap['remind_teachers_due_date_days'] ?? '3') ?? 3;
                            final isDark = Theme.of(context).brightness == Brightness.dark;

            return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    children: [
                                      const Icon(
                                        Icons.mark_email_read_outlined,
                                        color: AppColors.primaryGreen,
                                        size: 24,
                                      ),
                                      const SizedBox(width: AppSizes.p12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Automated Due Date Reminders',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: Theme.of(context).colorScheme.onSurface,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'Notify teachers via email before document requirement due dates arrive',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: isRemindEnabled,
                                        activeThumbColor: AppColors.primaryGreen,
                                        onChanged: (val) {
                                          ref
                                              .read(systemSettingsProvider.notifier)
                                              .updateSetting(
                                                'remind_teachers_due_date_enabled',
                                                val ? 'true' : 'false',
                                              );
                                        },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: AppSizes.p16),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: AppColors.primaryGreen.withValues(alpha: 0.06),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppColors.primaryGreen.withValues(alpha: 0.2),
                                      ),
                                    ),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Icon(
                                          Icons.info_outline,
                                          size: 16,
                                          color: AppColors.primaryGreen,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'When enabled, advisory teachers will automatically receive an email listing the students in their assigned section(s) who currently have missing document requirements before the due date.',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: isDark ? AppColors.darkTextPrimary : AppColors.primaryGreen,
                                              height: 1.4,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: AppSizes.p16),
                                  Text(
                                    'Reminder Schedule',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context).colorScheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Number of days before the requirement due date to send reminder emails:',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                                    ),
                                  ),
                                  const SizedBox(height: AppSizes.p12),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [1, 2, 3, 5, 7].map((days) {
                                      final isSelected = reminderDays == days;
                                      return ChoiceChip(
                                        label: Text(
                                          days == 3 ? '$days Days (Default)' : '$days Day${days > 1 ? 's' : ''}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                                            color: isSelected
                                                ? Colors.white
                                                : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                                          ),
                                        ),
                                        selected: isSelected,
                                        selectedColor: AppColors.primaryGreen,
                                        backgroundColor: isDark ? AppColors.darkSurface2 : Colors.grey.shade100,
                                        showCheckmark: false,
                                        onSelected: (_) {
                                          ref
                                              .read(systemSettingsProvider.notifier)
                                              .updateSetting(
                                                'remind_teachers_due_date_days',
                                                days.toString(),
                                              );
                                        },
                                      );
                                    }).toList(),
                                  ),
                                  const SizedBox(height: AppSizes.p16),
                                  Divider(color: isDark ? AppColors.darkBorder : Colors.grey.shade200),
                                  const SizedBox(height: AppSizes.p12),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Need to remind teachers right away? You can trigger a manual reminder dispatch at any time.',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      ElevatedButton.icon(
                                        onPressed: _isSendingManualReminder ? null : _handleManualRemindTeachers,
                                        icon: _isSendingManualReminder
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                              )
                                            : const Icon(Icons.send_rounded, size: 15),
                                        label: Text(_isSendingManualReminder ? 'Sending...' : 'Send Reminders Now'),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: AppColors.primaryGreen,
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
            );
          },
        );
  }

  Widget _buildUploadQueueSection(bool isDark) {
    return Consumer(
      builder: (context, ref, _) {
        final sysSettingsAsync = ref.watch(systemSettingsProvider);
        final settingsMap = sysSettingsAsync.asData?.value ?? {};
        final queueLimit =
            int.tryParse(settingsMap['upload_queue_limit'] ?? '30') ?? 30;
        final concurrencyLimit =
            int.tryParse(settingsMap['upload_concurrency_limit'] ?? '2') ?? 2;
        final autoSaveExact =
            (settingsMap['upload_auto_save_exact'] ?? 'false') == 'true';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primaryGreen.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppColors.primaryGreen.withValues(alpha: 0.2),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.memory_rounded,
                    size: 16,
                    color: AppColors.primaryGreen,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Recommended for DepEd DCP units (4–8 GB RAM): Queue Limit 30 files and 2 Concurrent Workers to prevent OCR memory spikes and SQLite write locks.',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextPrimary : AppColors.primaryGreen,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSizes.p16),
            Text(
              'Batch Upload Queue Limit',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Maximum number of documents that can be queued in one batch upload:',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
              ),
            ),
            const SizedBox(height: AppSizes.p12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [10, 20, 30, 50, 100].map((limit) {
                final isSelected = queueLimit == limit;
                return ChoiceChip(
                  label: Text(
                    limit == 30 ? '$limit Files (Recommended)' : '$limit Files',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                      color: isSelected
                          ? Colors.white
                          : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: AppColors.primaryGreen,
                  backgroundColor: isDark ? AppColors.darkSurface2 : Colors.grey.shade100,
                  showCheckmark: false,
                  onSelected: (_) {
                    ref
                        .read(systemSettingsProvider.notifier)
                        .updateSetting('upload_queue_limit', limit.toString());
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: AppSizes.p20),
            Text(
              'Concurrent Processing Workers',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'How many files are identified/uploaded at the same time:',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
              ),
            ),
            const SizedBox(height: AppSizes.p12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                (1, '1 Worker (4GB RAM Safe)'),
                (2, '2 Workers (Recommended)'),
                (3, '3 Workers (Fast PC)'),
              ].map((item) {
                final workers = item.$1;
                final label = item.$2;
                final isSelected = concurrencyLimit == workers;
                return ChoiceChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                      color: isSelected
                          ? Colors.white
                          : (isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: AppColors.primaryGreen,
                  backgroundColor: isDark ? AppColors.darkSurface2 : Colors.grey.shade100,
                  showCheckmark: false,
                  onSelected: (_) {
                    ref
                        .read(systemSettingsProvider.notifier)
                        .updateSetting('upload_concurrency_limit', workers.toString());
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: AppSizes.p16),
            Divider(color: isDark ? AppColors.darkBorder : Colors.grey.shade200),
            const SizedBox(height: AppSizes.p12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Icon(
                  Icons.bolt_rounded,
                  color: AppColors.primaryGreen,
                  size: 22,
                ),
                const SizedBox(width: AppSizes.p12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Auto-Save Exact Student Matches',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Automatically upload & save files in Single-Type Batch mode when LRN or unique full name matches 100%',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: autoSaveExact,
                  activeThumbColor: AppColors.primaryGreen,
                  onChanged: (val) {
                    ref
                        .read(systemSettingsProvider.notifier)
                        .updateSetting('upload_auto_save_exact', val ? 'true' : 'false');
                  },
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildAppearanceSection(bool isDark) {
    return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.palette_outlined,
                                  color: AppColors.primaryGreen,
                                  size: 22,
                                ),
                                const SizedBox(width: AppSizes.p12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Theme Mode',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Choose your preferred theme mode.',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface
                                              .withValues(alpha: 0.7),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSizes.p16),
                            Consumer(
                              builder: (context, ref, child) {
                                final themeMode = ref.watch(themeModeProvider);
                                final themeNotifier = ref.read(themeModeProvider.notifier);
                                final currentKey = themeNotifier.currentKey;
                                final isSystem = themeMode == ThemeMode.system;
                                final isDark = Theme.of(context).brightness == Brightness.dark;

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // System Theme Mode Switch Toggle
                                    Row(
                                      children: [
                                        TweenAnimationBuilder<Color?>(
                                          duration: const Duration(milliseconds: 300),
                                          curve: Curves.easeInOutCubic,
                                          tween: ColorTween(
                                            end: isSystem
                                                ? AppColors.primaryGreen
                                                : (isDark ? Colors.white54 : Colors.grey.shade600),
                                          ),
                                          builder: (context, iconColor, _) => Icon(
                                            Icons.brightness_auto_rounded,
                                            color: iconColor,
                                            size: 22,
                                          ),
                                        ),
                                        const SizedBox(width: AppSizes.p12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'System Theme',
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              AnimatedDefaultTextStyle(
                                                duration: const Duration(milliseconds: 300),
                                                curve: Curves.easeInOutCubic,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: isDark
                                                      ? AppColors.darkTextSecondary
                                                      : Colors.grey.shade600,
                                                ),
                                                child: const Text('Match device system theme automatically'),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Switch(
                                          value: isSystem,
                                          activeThumbColor: AppColors.primaryGreen,
                                          onChanged: (val) {
                                            HapticService.selection();
                                            if (val) {
                                              themeNotifier.setThemeMode('system');
                                            } else {
                                              final sysDark = MediaQuery.of(context).platformBrightness == Brightness.dark;
                                              themeNotifier.setThemeMode(sysDark ? 'dark' : 'light');
                                            }
                                          },
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: AppSizes.p16),

                                    // Light / Dark Theme selector
                                    Row(
                                      children: [
                                        Expanded(
                                          child: _buildThemeOptionCard(
                                            label: 'Light',
                                            icon: Icons.light_mode_rounded,
                                            value: 'light',
                                            currentValue: isSystem ? null : currentKey,
                                            isActive: !isSystem,
                                            onSelect: () => themeNotifier.setThemeMode('light'),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: _buildThemeOptionCard(
                                            label: 'Dark',
                                            icon: Icons.dark_mode_rounded,
                                            value: 'dark',
                                            currentValue: isSystem ? null : currentKey,
                                            isActive: !isSystem,
                                            onSelect: () => themeNotifier.setThemeMode('dark'),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: AppSizes.p16),
                                    // High Contrast Mode Switch Toggle
                                    Builder(
                                      builder: (context) {
                                        final isHighContrast = ref.watch(highContrastProvider);
                                        final accentColor = Theme.of(context).colorScheme.primary;
                                        return Row(
                                          children: [
                                            Icon(
                                              Icons.contrast_rounded,
                                              color: isHighContrast
                                                  ? accentColor
                                                  : (isDark ? Colors.white54 : Colors.grey.shade600),
                                              size: 22,
                                            ),
                                            const SizedBox(width: AppSizes.p12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  const Text(
                                                    'High Contrast Mode',
                                                    style: TextStyle(
                                                      fontSize: 15,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Boost text, border, and background contrast for better readability',
                                                    style: TextStyle(
                                                      fontSize: 13,
                                                      color: isDark
                                                          ? AppColors.darkTextSecondary
                                                          : AppColors.textSecondary,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Switch(
                                              value: isHighContrast,
                                              activeThumbColor: accentColor,
                                              onChanged: (val) {
                                                HapticService.selection();
                                                ref.read(highContrastProvider.notifier).setEnabled(val);
                                              },
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                  ],
                                );
                              },
                            ),
                            const Divider(height: 32),
                            // Sound Effects Toggle
                            Consumer(
                              builder: (context, ref, _) {
                                final isSoundEnabled = ref.watch(soundEnabledProvider);
                                final isDark = Theme.of(context).brightness == Brightness.dark;
                                return Row(
                                  children: [
                                    const Icon(
                                      Icons.volume_up_outlined,
                                      color: AppColors.primaryGreen,
                                      size: 22,
                                    ),
                                    const SizedBox(width: AppSizes.p12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Sound Effects',
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Play audio feedback on user actions and alerts',
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: isDark
                                                  ? AppColors.darkTextSecondary
                                                  : Colors.grey.shade600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Switch(
                                      value: isSoundEnabled,
                                      activeThumbColor: AppColors.primaryGreen,
                                      onChanged: (val) {
                                        ref
                                            .read(soundEnabledProvider.notifier)
                                            .setSoundEnabled(val);
                                      },
                                    ),
                                  ],
                                );
                              },
                            ),
                            if (!kIsWeb && Platform.isWindows) ...[
                              const SizedBox(height: AppSizes.p16),
                              // Minimize to System Tray Toggle
                              Consumer(
                                builder: (context, ref, _) {
                                  final minimizeToTray =
                                      ref.watch(windowsMinimizeToTrayProvider);
                                  final isDark =
                                      Theme.of(context).brightness ==
                                      Brightness.dark;
                                  return Row(
                                    children: [
                                      const Icon(
                                        Icons.notifications_active_outlined,
                                        color: AppColors.primaryGreen,
                                        size: 22,
                                      ),
                                      const SizedBox(width: AppSizes.p12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'Minimize to System Tray',
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'Keep running in the tray on close to receive Windows alerts',
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: isDark
                                                    ? AppColors.darkTextSecondary
                                                    : Colors.grey.shade600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: minimizeToTray,
                                        activeThumbColor: AppColors.primaryGreen,
                                        onChanged: (val) {
                                          ref
                                              .read(
                                                windowsMinimizeToTrayProvider
                                                    .notifier,
                                              )
                                              .setEnabled(val);
                                        },
                                      ),
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: AppSizes.p16),
                              // Launch on Windows Startup Toggle
                              Consumer(
                                builder: (context, ref, _) {
                                  final autoStartup =
                                      ref.watch(windowsAutoStartupProvider);
                                  final isDark =
                                      Theme.of(context).brightness ==
                                      Brightness.dark;
                                  return Row(
                                    children: [
                                      const Icon(
                                        Icons.power_settings_new_rounded,
                                        color: AppColors.primaryGreen,
                                        size: 22,
                                      ),
                                      const SizedBox(width: AppSizes.p12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'Launch on Windows Startup',
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'Start minimized in the system tray when signing in to Windows',
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: isDark
                                                    ? AppColors.darkTextSecondary
                                                    : Colors.grey.shade600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: autoStartup,
                                        activeThumbColor: AppColors.primaryGreen,
                                        onChanged: (val) {
                                          ref
                                              .read(
                                                windowsAutoStartupProvider
                                                    .notifier,
                                              )
                                              .setEnabled(val);
                                        },
                                      ),
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: AppSizes.p12),
                              Align(
                                alignment: Alignment.centerRight,
                                child: OutlinedButton.icon(
                                  onPressed: () async {
                                    final sound = ref.read(soundEnabledProvider);
                                    await WindowsDesktopService.instance
                                        .showToast(
                                      title: 'TIS RMS Notification Test',
                                      body:
                                          'Windows desktop alerts are working!',
                                      sound: sound,
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.notifications_outlined,
                                    size: 16,
                                  ),
                                  label: const Text('Test Windows Alert'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.primaryGreen,
                                    side: const BorderSide(
                                      color: AppColors.primaryGreen,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (kIsWeb || !Platform.isWindows) ...[
                              const SizedBox(height: AppSizes.p16),
                              // Vibration & Haptics Toggle
                              Consumer(
                                builder: (context, ref, _) {
                                  final isVibrationEnabled = ref.watch(vibrationEnabledProvider);
                                  final isDark = Theme.of(context).brightness == Brightness.dark;
                                  return Row(
                                    children: [
                                      const Icon(
                                        Icons.vibration_rounded,
                                        color: AppColors.primaryGreen,
                                        size: 22,
                                      ),
                                      const SizedBox(width: AppSizes.p12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'Vibration & Haptics',
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'Enable haptic feedback on touch interactions (mobile)',
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: isDark
                                                    ? AppColors.darkTextSecondary
                                                    : Colors.grey.shade600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: isVibrationEnabled,
                                        activeThumbColor: AppColors.primaryGreen,
                                        onChanged: (val) {
                                          ref
                                              .read(vibrationEnabledProvider.notifier)
                                              .setVibrationEnabled(val);
                                        },
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
    );
  }

  Widget _buildUpdateAvailableBanner(AppUpdateInfo updateInfo, bool isDark) {
    final latestLabel = updateInfo.latestVersion.startsWith('v')
        ? updateInfo.latestVersion
        : 'v${updateInfo.latestVersion}';
    final currentLabel = updateInfo.currentVersion.startsWith('v')
        ? updateInfo.currentVersion
        : 'v${updateInfo.currentVersion}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.4 : 0.3),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 460;
          final bannerInfo = Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.system_update_rounded,
                  color: AppColors.primaryGreen,
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Update Available',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.25 : 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            latestLabel,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primaryGreen,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'New release $latestLabel is ready to install (current: $currentLabel).',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );

          final updateButton = ElevatedButton.icon(
            onPressed: () async {
              await showUpdateAvailableDialog(
                context,
                updateInfo: updateInfo,
              );
              if (mounted) {
                await _refreshInstallerCacheSize();
              }
            },
            icon: const Icon(Icons.download_rounded, size: 15),
            label: const Text('Update Now'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryGreen,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          );

          if (isCompact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                bannerInfo,
                const SizedBox(height: 10),
                updateButton,
              ],
            );
          }

          return Row(
            children: [
              Expanded(child: bannerInfo),
              const SizedBox(width: 12),
              updateButton,
            ],
          );
        },
      ),
    );
  }

  Widget _buildAboutSection(bool isDark) {
    final sizeLabel = AppUpdateService.formatBytes(_installerCacheSizeBytes);
    final hasCache = _installerCacheSizeBytes > 0;
    final hasUpdate = _updateInfo?.hasUpdate ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasUpdate && _updateInfo != null) ...[
          _buildUpdateAvailableBanner(_updateInfo!, isDark),
          const SizedBox(height: 16),
        ],
        // ── 1. Application & System Info ──
        _buildFunctionalCard(
          isDark: isDark,
          icon: Icons.school_rounded,
          title: 'Talisay Integrated School - RMS',
          subtitle: _packageInfo != null
              ? 'v${_packageInfo!.version} (Build ${_packageInfo!.buildNumber})'
              : 'Loading version...',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A centralized school records management system designed for Talisay Integrated School to efficiently manage, archive, and verify student records (SF10, permanent forms, and scholastic documents) across Junior High School and Senior High School levels with OCR and audit tracking.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade700,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildAboutInfoRow(
                      'Application',
                      'Talisay Integrated School - RMS',
                      isDark,
                    ),
                    _buildAboutInfoRow(
                      'Current Version',
                      _packageInfo != null
                          ? 'v${_packageInfo!.version} (Build ${_packageInfo!.buildNumber})'
                          : 'Loading...',
                      isDark,
                    ),
                    _buildAboutInfoRow(
                      'Platform',
                      kIsWeb
                          ? 'Web Browser'
                          : (Platform.isAndroid
                              ? 'Android'
                              : (Platform.isWindows
                                  ? 'Windows'
                                  : Platform.operatingSystem.toUpperCase())),
                      isDark,
                    ),
                    if (_architectureLabel != null)
                      _buildAboutInfoRow(
                        'Architecture',
                        _architectureLabel!,
                        isDark,
                      ),
                    _buildAboutInfoRow(
                      'Institution (Client)',
                      'Talisay Integrated School',
                      isDark,
                    ),
                    _buildAboutInfoRow(
                      'Developed By',
                      'Dalubhasaan ng Lungsod ng San Pablo (DLSP)',
                      isDark,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // ── 2. Privacy Notice & Regulatory Compliance ──
        _buildFunctionalCard(
          isDark: isDark,
          icon: Icons.verified_user_outlined,
          title: 'Privacy Notice & Regulatory Compliance',
          subtitle: 'ISO Standards & Philippine Laws (R.A. 10173, DepEd Orders)',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'TIS-RMS operates under international software, security, and records management standards alongside Philippine statutory and DepEd data governance mandates.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade700,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
                  ),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final standard in const [
                      'ISO/IEC 25010',
                      'ISO/IEC 27001',
                      'ISO 15489-1',
                      'ISO 9241-210',
                      'R.A. 10173 Data Privacy Act',
                      'DepEd Order No. 58, s. 2017 & No. 4, s. 2014',
                      'R.A. 9470',
                      'R.A. 10175',
                      'R.A. 8792',
                    ])
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.16 : 0.08),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: AppColors.primaryGreen.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Text(
                          standard,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: isDark ? Colors.white : AppColors.primaryGreen,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: () => PrivacyComplianceDialog.show(context),
                icon: const Icon(Icons.policy_outlined, size: 15),
                label: const Text('Read Full Privacy Notice'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primaryGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // ── 3. Developer & Technical Support ──
        _buildFunctionalCard(
          isDark: isDark,
          icon: Icons.support_agent_rounded,
          title: 'Developer & Technical Support',
          subtitle: 'Dalubhasaan ng Lungsod ng San Pablo — BSIT Capstone Team',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
                  ),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      Icons.alternate_email_rounded,
                      size: 16,
                      color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                    ),
                    Text(
                      'Lead Developer:',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade700,
                      ),
                    ),
                    const SelectableText(
                      'crischarlesgarcia345@gmail.com',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primaryGreen,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, btnConstraints) {
                  final isCompact = btnConstraints.maxWidth < 460;
                  final actionButtons = <Widget>[
                    ElevatedButton.icon(
                      onPressed: () => DocumentationScreen.open(context),
                      icon: const Icon(Icons.menu_book_rounded, size: 15),
                      label: const Text('User Guide & Docs'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        final nav = Navigator.of(context);
                        if (nav.canPop()) {
                          nav.popUntil((route) => route.isFirst);
                        }
                        ref.read(guidedTourTriggerProvider.notifier).state++;
                      },
                      icon: const Icon(Icons.explore_outlined, size: 15),
                      label: const Text('Guided Tour'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: isDark ? AppColors.darkTextPrimary : Colors.black87,
                        side: BorderSide(
                          color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final uri = Uri.parse(
                          'mailto:crischarlesgarcia345@gmail.com?subject=TIS%20RMS%20Support%20Request',
                        );
                        if (await canLaunchUrl(uri)) {
                          await launchUrl(uri);
                        } else {
                          await Clipboard.setData(
                            const ClipboardData(text: 'crischarlesgarcia345@gmail.com'),
                          );
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Developer email copied to clipboard: crischarlesgarcia345@gmail.com',
                              ),
                              backgroundColor: AppColors.primaryGreen,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.email_outlined, size: 15),
                      label: const Text('Contact via Email'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: isDark ? AppColors.darkTextPrimary : Colors.black87,
                        side: BorderSide(
                          color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => ReportIssueModal.show(context),
                      icon: const Icon(Icons.bug_report_outlined, size: 15),
                      label: const Text('Report an Issue'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: isDark ? AppColors.darkTextPrimary : Colors.black87,
                        side: BorderSide(
                          color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const CapstoneMembersScreen()),
                        );
                      },
                      icon: const Icon(Icons.groups_outlined, size: 15),
                      label: const Text('Meet the Team'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: isDark ? AppColors.darkTextPrimary : Colors.black87,
                        side: BorderSide(
                          color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    if (!kIsWeb && Platform.isAndroid)
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const SetupWizardScreen(isFirstTime: false),
                            ),
                          );
                        },
                        icon: const Icon(Icons.security_rounded, size: 15),
                        label: const Text('Device Permissions'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: isDark ? AppColors.darkTextPrimary : Colors.black87,
                          side: BorderSide(
                            color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                  ];

                  if (isCompact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (int i = 0; i < actionButtons.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          SizedBox(width: double.infinity, child: actionButtons[i]),
                        ],
                      ],
                    );
                  }

                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: actionButtons,
                  );
                },
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // ── 3. Software Updates & Storage Cache ──
        _buildFunctionalCard(
          isDark: isDark,
          icon: Icons.system_update_rounded,
          title: 'Software Updates & Cache',
          subtitle: 'Check for new releases and manage installer cache',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_updateStatusMessage != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: (_updateInfo != null && _updateInfo!.hasUpdate)
                        ? AppColors.primaryGreen.withValues(alpha: 0.12)
                        : (isDark
                            ? Colors.white.withValues(alpha: 0.05)
                            : Colors.grey.shade100),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: (_updateInfo != null && _updateInfo!.hasUpdate)
                          ? AppColors.primaryGreen.withValues(alpha: 0.3)
                          : (isDark ? AppColors.darkBorder : Colors.grey.shade300),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        (_updateInfo != null && _updateInfo!.hasUpdate)
                            ? Icons.new_releases_rounded
                            : (_updateInfo != null
                                ? Icons.check_circle_outline_rounded
                                : Icons.error_outline_rounded),
                        size: 18,
                        color: _updateInfo != null
                            ? AppColors.primaryGreen
                            : Colors.orange.shade700,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _updateStatusMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark ? AppColors.darkTextPrimary : Colors.grey.shade800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              LayoutBuilder(
                builder: (context, updateBtnConstraints) {
                  final isCompact = updateBtnConstraints.maxWidth < 460;
                  final updateButtons = <Widget>[
                    ElevatedButton.icon(
                      onPressed: _isCheckingUpdate ? null : _checkForUpdates,
                      icon: _isCheckingUpdate
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.sync_rounded, size: 16),
                      label: Text(_isCheckingUpdate ? 'Checking...' : 'Check for Updates'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    if (_updateInfo != null && _updateInfo!.hasUpdate)
                      OutlinedButton.icon(
                        onPressed: () => showUpdateAvailableDialog(
                          context,
                          updateInfo: _updateInfo!,
                        ),
                        icon: const Icon(Icons.download_rounded, size: 16),
                        label: const Text('Download Update'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.primaryGreen,
                          side: const BorderSide(color: AppColors.primaryGreen),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                  ];

                  if (isCompact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (int i = 0; i < updateButtons.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          SizedBox(width: double.infinity, child: updateButtons[i]),
                        ],
                      ],
                    );
                  }

                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: updateButtons,
                  );
                },
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : Colors.grey.withValues(alpha: 0.25),
                  ),
                ),
                child: LayoutBuilder(
                  builder: (context, cacheConstraints) {
                    final isNarrow = cacheConstraints.maxWidth < 460;
                    final cacheInfo = Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.2 : 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(
                            Icons.cleaning_services_rounded,
                            color: AppColors.primaryGreen,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    'Installer Cache',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context).colorScheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: hasCache
                                          ? Colors.amber.withValues(alpha: isDark ? 0.25 : 0.15)
                                          : (isDark ? Colors.white10 : Colors.grey.shade200),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      sizeLabel,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: hasCache
                                            ? (isDark
                                                ? Colors.amber.shade300
                                                : Colors.amber.shade900)
                                            : (isDark
                                                ? AppColors.darkTextMuted
                                                : Colors.grey.shade600),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Downloaded APK and Windows setup packages',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: isDark
                                      ? AppColors.darkTextSecondary
                                      : Colors.grey.shade600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );

                    final clearButton = OutlinedButton.icon(
                      onPressed: (hasCache && !_isClearingCache) ? _clearInstallerCache : null,
                      icon: _isClearingCache
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primaryGreen,
                              ),
                            )
                          : const Icon(Icons.delete_sweep_rounded, size: 16),
                      label: Text(_isClearingCache ? 'Clearing...' : 'Clear Cache'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.primaryGreen,
                        disabledForegroundColor:
                            isDark ? Colors.white24 : Colors.grey.shade400,
                        side: BorderSide(
                          color: hasCache
                              ? AppColors.primaryGreen
                              : (isDark ? Colors.white12 : Colors.grey.shade300),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        textStyle: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    );

                    if (isNarrow) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          cacheInfo,
                          const SizedBox(height: 12),
                          clearButton,
                        ],
                      );
                    }

                    return Row(
                      children: [
                        Expanded(child: cacheInfo),
                        const SizedBox(width: 12),
                        clearButton,
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _loadPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      String? archLabel;
      if (!kIsWeb && Platform.isAndroid) {
        final arch = await AppUpdateService.getAndroidArchitecture();
        if (arch == 'arm64') {
          archLabel = 'ARM64 (64-bit)';
        } else if (arch == 'arm32') {
          archLabel = 'ARM32 (32-bit)';
        } else if (arch == 'x86_64') {
          archLabel = 'x86_64 (64-bit)';
        } else if (arch != null) {
          archLabel = arch.toUpperCase();
        }
      } else if (!kIsWeb && Platform.isWindows) {
        archLabel = 'x64 (64-bit)';
      }

      int cacheSize = 0;
      try {
        cacheSize = await AppUpdateService.getInstallerCacheSizeBytes();
      } catch (_) {}

      if (mounted) {
        setState(() {
          _packageInfo = info;
          _architectureLabel = archLabel;
          _installerCacheSizeBytes = cacheSize;
        });
      }
    } catch (_) {}
  }

  Future<void> _refreshInstallerCacheSize() async {
    try {
      final size = await AppUpdateService.getInstallerCacheSizeBytes();
      if (mounted) {
        setState(() => _installerCacheSizeBytes = size);
      }
    } catch (_) {}
  }

  Future<void> _clearInstallerCache() async {
    if (_isClearingCache || _installerCacheSizeBytes <= 0) return;
    setState(() => _isClearingCache = true);

    try {
      final freed = await AppUpdateService.clearInstallerCache();
      if (!mounted) return;
      setState(() {
        _installerCacheSizeBytes = 0;
        _isClearingCache = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle_outline, color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Text('Installer cache cleared (${AppUpdateService.formatBytes(freed)} freed)'),
            ],
          ),
          backgroundColor: AppColors.primaryGreen,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isClearingCache = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to clear installer cache: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _checkForUpdatesSilently() async {
    try {
      final updateInfo = await AppUpdateService.checkForUpdate();
      if (!mounted || updateInfo == null) return;
      setState(() {
        _updateInfo = updateInfo;
        if (updateInfo.hasUpdate) {
          final assetLabel = updateInfo.assetName != null ? ' [${updateInfo.assetName}]' : '';
          _updateStatusMessage = 'New update available (${updateInfo.latestVersion})$assetLabel!';
        } else {
          _updateStatusMessage = 'Your application is up to date (v${updateInfo.currentVersion}).';
        }
      });
    } catch (_) {
      // Silent background check; ignore offline/network errors.
    }
  }

  Future<void> _checkForUpdates() async {
    if (_isCheckingUpdate) return;
    setState(() {
      _isCheckingUpdate = true;
      _updateStatusMessage = null;
    });

    try {
      final updateInfo = await AppUpdateService.checkForUpdate();
      if (!mounted) return;

      setState(() {
        _updateInfo = updateInfo;
        _isCheckingUpdate = false;
        if (updateInfo == null) {
          _updateStatusMessage = 'Could not check for updates. Please check your internet connection.';
        } else if (updateInfo.hasUpdate) {
          final assetLabel = updateInfo.assetName != null ? ' [${updateInfo.assetName}]' : '';
          _updateStatusMessage = 'New update available (${updateInfo.latestVersion})$assetLabel!';
        } else {
          _updateStatusMessage = 'Your application is up to date (v${updateInfo.currentVersion}).';
        }
      });

      if (updateInfo != null && updateInfo.hasUpdate && mounted) {
        await showUpdateAvailableDialog(context, updateInfo: updateInfo);
        if (mounted) {
          await _refreshInstallerCacheSize();
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isCheckingUpdate = false;
        _updateStatusMessage = 'Failed to check for updates: $e';
      });
    }
  }

  Widget _buildAboutInfoRow(String label, String value, bool isDark) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 460;
        if (isCompact) {
          return SizedBox(
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    value,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: isDark ? AppColors.darkTextPrimary : Colors.grey.shade900,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 150,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isDark ? AppColors.darkTextSecondary : Colors.grey.shade600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: isDark ? AppColors.darkTextPrimary : Colors.grey.shade900,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildThemeOptionCard({
    required String label,
    required IconData icon,
    required String value,
    required String? currentValue,
    required bool isActive,
    required VoidCallback onSelect,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSelected = isActive && (value == currentValue);

    return InkWell(
      onTap: () {
        HapticService.selection();
        onSelect();
      },
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.2 : 0.1)
              : (isDark ? AppColors.darkSurface2 : AppColors.pageBackground),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? AppColors.primaryGreen
                : (isDark ? Colors.white12 : Colors.grey.shade300),
            width: isSelected ? 1.8 : 1.0,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TweenAnimationBuilder<Color?>(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOutCubic,
              tween: ColorTween(
                end: isSelected
                    ? AppColors.primaryGreen
                    : (isDark ? Colors.white70 : AppColors.textSecondary),
              ),
              builder: (context, iconColor, _) {
                return AnimatedScale(
                  scale: isSelected ? 1.08 : 1.0,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutBack,
                  child: Icon(
                    icon,
                    size: 19,
                    color: iconColor,
                  ),
                );
              },
            ),
            const SizedBox(width: 8),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOutCubic,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected
                    ? AppColors.primaryGreen
                    : (isDark ? Colors.white : AppColors.textPrimary),
              ),
              child: Text(label),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              child: isSelected
                  ? const Padding(
                      padding: EdgeInsets.only(left: 6),
                      child: Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: AppColors.primaryGreen,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferProgressDialog extends StatefulWidget {
  final String title;
  final String initialStatus;
  final Future<void> Function(
    void Function(int count, int total) onProgress,
    CancelToken cancelToken,
  ) action;

  const _TransferProgressDialog({
    required this.title,
    required this.initialStatus,
    required this.action,
  });

  @override
  State<_TransferProgressDialog> createState() => _TransferProgressDialogState();
}

class _TransferProgressDialogState extends State<_TransferProgressDialog> {
  final CancelToken _cancelToken = CancelToken();
  double? _progress;
  String _statusText = '';
  String _etaText = 'Calculating ETA...';
  String _rateText = '';
  DateTime? _startTime;
  DateTime? _lastTime;

  @override
  void initState() {
    super.initState();
    _statusText = widget.initialStatus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _startAction();
      }
    });
  }

  void _onProgress(int count, int total) {
    if (!mounted) return;

    final now = DateTime.now();
    _startTime ??= now;
    _lastTime ??= now;

    double? p;
    String status;
    String eta = 'Calculating...';
    String rateStr = '';

    if (total > 0) {
      p = count / total;
      final mbCount = (count / (1024 * 1024)).toStringAsFixed(1);
      final mbTotal = (total / (1024 * 1024)).toStringAsFixed(1);
      final pct = (p * 100).toStringAsFixed(0);
      status = '$pct% ($mbCount MB / $mbTotal MB)';

      final elapsedSec = now.difference(_startTime!).inMilliseconds / 1000.0;
      if (elapsedSec > 0.5 && count > 0) {
        final rateBytesPerSec = count / elapsedSec;
        final rateMbPerSec = (rateBytesPerSec / (1024 * 1024)).toStringAsFixed(2);
        rateStr = '$rateMbPerSec MB/s';

        final remainingBytes = total - count;
        if (rateBytesPerSec > 0) {
          final remainingSec = remainingBytes / rateBytesPerSec;
          final mins = (remainingSec / 60).floor();
          final secs = (remainingSec % 60).round();
          if (mins > 0) {
            eta = '${mins}m ${secs}s remaining';
          } else {
            eta = '${secs}s remaining';
          }
        }
      }
    } else {
      final mbCount = (count / (1024 * 1024)).toStringAsFixed(1);
      status = '$mbCount MB transferred';
    }

    setState(() {
      _progress = p;
      _statusText = status;
      _etaText = eta;
      _rateText = rateStr;
    });
  }

  Future<void> _startAction() async {
    try {
      await widget.action(_onProgress, _cancelToken);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      if (_cancelToken.isCancelled) {
        Navigator.of(context).pop('cancelled');
      } else {
        Navigator.of(context).pop(e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.sync_rounded, color: AppColors.primaryGreen),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                widget.title,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _statusText,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: _progress,
                  minHeight: 10,
                  backgroundColor: AppColors.inputBackground,
                  color: AppColors.primaryGreen,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _rateText.isNotEmpty ? _rateText : 'Starting transfer...',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey[600],
                    ),
                  ),
                  Text(
                    _etaText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: Colors.grey[700],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Please do not close the window while the transfer is in progress.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () {
              _cancelToken.cancel('User cancelled transfer');
            },
            icon: const Icon(Icons.cancel_outlined, color: AppColors.error),
            label: const Text(
              'CANCEL',
              style: TextStyle(color: AppColors.error),
            ),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeactivateConfirmationDialog extends StatefulWidget {
  const _DeactivateConfirmationDialog();

  @override
  State<_DeactivateConfirmationDialog> createState() =>
      _DeactivateConfirmationDialogState();
}

class _DeactivateConfirmationDialogState
    extends State<_DeactivateConfirmationDialog> {
  late final TextEditingController _confirmController;

  @override
  void initState() {
    super.initState();
    _confirmController = TextEditingController();
  }

  @override
  void dispose() {
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isNarrow = MediaQuery.of(context).size.width < 600 ||
        Theme.of(context).platform == TargetPlatform.android;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Row(
        children: [
          Icon(Icons.lock_outline, color: AppColors.error, size: 26),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Final Confirmation',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.error,
              ),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Deactivating your account will immediately revoke your access and log you out. An email notification will be sent.\n\n'
            'To confirm, type DEACTIVATE in the field below:',
            style: TextStyle(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 12),
          AppTextField(
            controller: _confirmController,
            autofocus: true,
            hintText: 'Type DEACTIVATE',
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        if (isNarrow)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                ),
                onPressed: _confirmController.text.trim() == 'DEACTIVATE'
                    ? () => Navigator.pop(context, true)
                    : null,
                child: const Text('DEACTIVATE MY ACCOUNT'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('CANCEL'),
              ),
            ],
          )
        else
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('CANCEL', style: TextStyle(color: Colors.grey)),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                ),
                onPressed: _confirmController.text.trim() == 'DEACTIVATE'
                    ? () => Navigator.pop(context, true)
                    : null,
                child: const Text('DEACTIVATE'),
              ),
            ],
          ),
      ],
    );
  }
}
