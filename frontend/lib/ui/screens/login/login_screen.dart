import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:window_manager/window_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_sizes.dart';
import '../../shared/inputs/app_text_field.dart';
import '../../shared/buttons/primary_button.dart';
import '../../layouts/responsive_layout.dart';
import '../../providers/auth_provider.dart';
import 'package:frontend/ui/providers/navigation_provider.dart';
import 'package:dio/dio.dart';
import '../../shared/dialogs/disconnected_dialog.dart';
import '../../shared/dialogs/error_dialog.dart';
import '../../shared/dialogs/privacy_compliance_dialog.dart';
import '../../shared/dialogs/success_dialog.dart';
import '../../shared/widgets/app_logo.dart';
import '../../shared/widgets/holiday_greeting_banner.dart';
import '../../../core/utils/validators.dart';
import '../../../core/network/api_constants.dart';
import '../../../core/services/biometric_auth_service.dart';
import '../../shared/inputs/password_strength_indicator.dart';
import '../../shared/widgets/adaptive_side_sheet.dart';
import 'widgets/two_factor_verify_modal.dart';

class LoginScreen extends ConsumerStatefulWidget {
  final bool sessionExpired;
  const LoginScreen({super.key, this.sessionExpired = false});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> with SingleTickerProviderStateMixin {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _rememberMe = false;
  bool _biometricSupported = false;
  DeviceAuthType _deviceAuthType = DeviceAuthType.none;
  IconData _deviceAuthIcon = Icons.fingerprint_rounded;
  bool _hasBiometricCredentials = false;
  List<String> _enrolledBiometricUsers = [];
  String? _biometricUsername;
  bool _isBiometricAuthenticating = false;
  String? _inlineError;
  bool _capsLockOn = false;
  bool _needsAdminSetup = false;
  int _setupCheckSeq = 0;
  String? _appVersion;

  final GlobalKey<FormState> _setupFormKey = GlobalKey<FormState>();
  final TextEditingController _setupFirstNameController =
      TextEditingController();
  final TextEditingController _setupLastNameController =
      TextEditingController();
  final TextEditingController _setupUsernameController =
      TextEditingController();
  final TextEditingController _setupEmailController = TextEditingController();
  final TextEditingController _setupPasswordController =
      TextEditingController();
  final TextEditingController _setupConfirmPasswordController =
      TextEditingController();
  bool _obscureSetupPassword = true;
  bool _obscureSetupConfirmPassword = true;

  final FocusNode _usernameFocus = FocusNode();
  final FocusNode _passwordFocus = FocusNode();
  final FocusNode _setupFirstNameFocus = FocusNode();
  final FocusNode _setupLastNameFocus = FocusNode();
  final FocusNode _setupUsernameFocus = FocusNode();
  final FocusNode _setupEmailFocus = FocusNode();
  final FocusNode _setupPasswordFocus = FocusNode();
  final FocusNode _setupConfirmPasswordFocus = FocusNode();

  late AnimationController _animController;
  late Animation<double> _headerFade;
  late Animation<Offset> _headerSlide;
  late Animation<double> _cardFade;
  late Animation<Offset> _cardSlide;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _headerFade = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.0, 0.65, curve: Curves.easeOutCubic),
    );
    _headerSlide = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.0, 0.65, curve: Curves.easeOutCubic),
    ));
    _cardFade = CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.2, 1.0, curve: Curves.easeOutCubic),
    );
    _cardSlide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _animController,
      curve: const Interval(0.2, 1.0, curve: Curves.easeOutCubic),
    ));
    _animController.forward();

    _loadRememberMe(); // Load saved credentials on startup
    _loadBiometricStatus();
    _checkSetupStatus();
    _loadAppVersion();
    _usernameController.addListener(_clearInlineError);
    _passwordController.addListener(_clearInlineError);
    _setupFirstNameController.addListener(_clearInlineError);
    _setupLastNameController.addListener(_clearInlineError);
    _setupUsernameController.addListener(_clearInlineError);
    _setupEmailController.addListener(_clearInlineError);
    _setupPasswordController.addListener(_clearInlineError);
    _setupConfirmPasswordController.addListener(_clearInlineError);
    _passwordFocus.addListener(_checkCapsLock);
    if (widget.sessionExpired) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.info_outline, color: AppColors.primaryGreen),
                SizedBox(width: 8),
                Text('Session Expired'),
              ],
            ),
            content: const Text(
              'You have been logged out due to 10 minutes of inactivity.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      });
    }
  }

  void _clearInlineError() {
    if (_inlineError != null && mounted) {
      setState(() => _inlineError = null);
    }
    _checkCapsLock();
  }

  void _checkCapsLock() {
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      return;
    }
    final isOn = HardwareKeyboard.instance.lockModesEnabled
        .contains(KeyboardLockMode.capsLock);
    if (isOn != _capsLockOn && mounted) {
      setState(() => _capsLockOn = isOn);
    }
  }

  // --- Added: Load saved username for Remember Me ---
  Future<void> _loadRememberMe() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey('saved_password')) {
      await prefs.remove('saved_password');
    }
    final isRemembered = prefs.getBool('rememberMe') ?? false;

    if (isRemembered && mounted) {
      setState(() {
        _rememberMe = true;
        _usernameController.text = prefs.getString('saved_username') ?? '';
      });
    }
  }

  @override
  void dispose() {
    _usernameController.removeListener(_clearInlineError);
    _passwordController.removeListener(_clearInlineError);
    _setupFirstNameController.removeListener(_clearInlineError);
    _setupLastNameController.removeListener(_clearInlineError);
    _setupUsernameController.removeListener(_clearInlineError);
    _setupEmailController.removeListener(_clearInlineError);
    _setupPasswordController.removeListener(_clearInlineError);
    _setupConfirmPasswordController.removeListener(_clearInlineError);
    _passwordFocus.removeListener(_checkCapsLock);
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    _setupFirstNameFocus.dispose();
    _setupLastNameFocus.dispose();
    _setupUsernameFocus.dispose();
    _setupEmailFocus.dispose();
    _setupPasswordFocus.dispose();
    _setupConfirmPasswordFocus.dispose();
    _animController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _setupFirstNameController.dispose();
    _setupLastNameController.dispose();
    _setupUsernameController.dispose();
    _setupEmailController.dispose();
    _setupPasswordController.dispose();
    _setupConfirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted && info.version.isNotEmpty) {
        setState(() => _appVersion = info.version);
      }
    } catch (_) {}
  }

  Future<void> _checkSetupStatus() async {
    final seq = ++_setupCheckSeq;
    final needsSetup =
        await ref.read(authRepositoryProvider).checkNeedsAdminSetup();
    if (!mounted || seq != _setupCheckSeq) return;
    if (needsSetup != _needsAdminSetup) {
      setState(() {
        _needsAdminSetup = needsSetup;
        _inlineError = null;
      });
    }
  }

  Future<void> _handleCreateInitialAdmin() async {
    if (ref.read(authProvider).isLoading) return;
    if (!(_setupFormKey.currentState?.validate() ?? false)) return;

    if (_inlineError != null) {
      setState(() => _inlineError = null);
    }

    final firstName = _setupFirstNameController.text.trim();
    final lastName = _setupLastNameController.text.trim();
    final username = _setupUsernameController.text.trim();
    final email = _setupEmailController.text.trim();
    final password = _setupPasswordController.text;

    try {
      await ref.read(authProvider.notifier).createInitialAdmin(
            firstName: firstName,
            lastName: lastName,
            username: username,
            email: email.isEmpty ? null : email,
            password: password,
          );

      if (!mounted) return;
      TextInput.finishAutofillContext(shouldSave: true);
      FocusScope.of(context).unfocus();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('rememberMe', true);
      await prefs.setString('saved_username', username);

      ref.read(pendingBiometricPromptUsernameProvider.notifier).state =
          username;
      if (mounted) _navigateToHome();
    } catch (_) {
      if (!mounted) return;
      FocusScope.of(context).unfocus();
      _showLoginError();
    }
  }

  Future<void> _loadBiometricStatus() async {
    final authType = await BiometricAuthService.getAuthType();
    if (authType == DeviceAuthType.none || !mounted) return;
    final authIcon = await BiometricAuthService.getAuthIcon();
    final enrolled = await BiometricAuthService.getEnrolledUsernames();
    final lastUser = await BiometricAuthService.getLastUsername();
    if (!mounted) return;
    setState(() {
      _biometricSupported = true;
      _deviceAuthType = authType;
      _deviceAuthIcon = authIcon;
      _enrolledBiometricUsers = enrolled;
      _hasBiometricCredentials = enrolled.isNotEmpty;
      _biometricUsername = (lastUser != null && enrolled.contains(lastUser))
          ? lastUser
          : (enrolled.isNotEmpty ? enrolled.first : null);
    });
  }

  void _navigateToHome() {
    if (!mounted) return;
    final user = ref.read(authProvider).value;
    ref.read(activeTabProvider.notifier).setTab('Dashboard');

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ResponsiveLayout(userRole: user!.role),
      ),
    );
  }

  void _showLoginError() {
    final rawError = ref.read(authProvider).error;
    final errorStr = rawError?.toString().toLowerCase() ?? '';
    final isConnectionIssue = (rawError is DioException &&
            (rawError.type == DioExceptionType.connectionError ||
                rawError.type == DioExceptionType.connectionTimeout ||
                rawError.type == DioExceptionType.receiveTimeout)) ||
        errorStr.contains('socketexception') ||
        errorStr.contains('connection refused') ||
        errorStr.contains('network is unreachable') ||
        errorStr.contains('failed host lookup') ||
        errorStr.contains('connection closed') ||
        errorStr.contains('handshake');

    if (isConnectionIssue) {
      DisconnectedDialog.show(context);
      return;
    }
    final cleanMessage = ApiConstants.extractErrorMessage(
      rawError,
      'Failed to log in. Please check your credentials.',
    );
    if (mounted) {
      setState(() => _inlineError = cleanMessage);
    }
  }

  Future<void> _handleBiometricLogin() async {
    if (_isBiometricAuthenticating) return;

    final typedUser = _usernameController.text.trim();
    String? targetUser;

    if (typedUser.isNotEmpty) {
      final hasCreds =
          await BiometricAuthService.hasSavedCredentialsFor(typedUser);
      if (!hasCreds) {
        final isBio = _deviceAuthType == DeviceAuthType.biometric;
        setState(() {
          _inlineError = isBio
              ? '@$typedUser has not enabled biometric sign-in on this device. Please enter your password.'
              : '@$typedUser has not enabled Device Lock sign-in on this device. Please enter your password.';
        });
        return;
      }
      targetUser = typedUser;
    } else if (_enrolledBiometricUsers.length > 1) {
      targetUser = await _showAccountPickerModal(_enrolledBiometricUsers);
      if (targetUser == null || !mounted) return;
    } else if (_enrolledBiometricUsers.isNotEmpty) {
      targetUser = _enrolledBiometricUsers.first;
    } else {
      return;
    }

    setState(() => _isBiometricAuthenticating = true);

    try {
      final bioData = await BiometricAuthService.authenticateAndGetToken(
        requestedUsername: targetUser,
      );
      if (!mounted || bioData == null) {
        if (mounted) setState(() => _isBiometricAuthenticating = false);
        return;
      }

      final success = await ref
          .read(authProvider.notifier)
          .loginWithBiometrics(bioData.token);

      if (!mounted) return;
      setState(() => _isBiometricAuthenticating = false);

      if (success) {
        _navigateToHome();
      } else {
        await BiometricAuthService.clearCredentialsFor(bioData.username);
        _loadBiometricStatus();
        if (mounted) {
          final isBio = _deviceAuthType == DeviceAuthType.biometric;
          showErrorDialog(
            context,
            isBio ? 'Biometric Sign-In Expired' : 'Device Lock Sign-In Expired',
            isBio
                ? 'Your biometric session has expired or was revoked. Please log in with your password to re-enable biometrics.'
                : 'Your Device Lock session has expired or was revoked. Please log in with your password to re-enable Device Lock sign-in.',
          );
        }
      }
    } catch (_) {
      if (mounted) setState(() => _isBiometricAuthenticating = false);
    }
  }

  Future<String?> _showAccountPickerModal(List<String> users) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSideSheet = useWindowsRightSideSheet(context);
    return showAdaptiveSideSheet<String>(
      context: context,
      width: 400,
      builder: (ctx) => Container(
        decoration: isSideSheet
            ? null
            : BoxDecoration(
                color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
            child: Column(
              mainAxisSize: isSideSheet ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
              Row(
                children: [
                  Icon(_deviceAuthIcon, color: AppColors.primaryGreen),
                  const SizedBox(width: 8),
                  Text(
                    'Select Account to Unlock',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white : AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ...users.map(
                (u) => ListTile(
                  leading: CircleAvatar(
                    backgroundColor:
                        AppColors.primaryGreen.withValues(alpha: 0.12),
                    child: Text(
                      u.isNotEmpty ? u[0].toUpperCase() : '?',
                      style: const TextStyle(
                        color: AppColors.primaryGreen,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  title: Text(u,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  trailing:
                      const Icon(Icons.arrow_forward_ios_rounded, size: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  onTap: () => Navigator.of(ctx).pop(u),
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Future<void> _finalizePasswordLogin(String username) async {
    // Commit autofill context BEFORE unfocusing so Android Google Password Manager
    // receives the active field values and prompts to save the password.
    TextInput.finishAutofillContext(shouldSave: true);
    FocusScope.of(context).unfocus();

    final prefs = await SharedPreferences.getInstance();
    if (_rememberMe) {
      await prefs.setBool('rememberMe', true);
      await prefs.setString('saved_username', username);
    } else {
      await prefs.remove('rememberMe');
      await prefs.remove('saved_username');
      await prefs.remove('saved_password');
    }

    ref.read(pendingBiometricPromptUsernameProvider.notifier).state = username;
    if (mounted) _navigateToHome();
  }

  void _handleLogin() async {
    if (_usernameController.text.trim().isEmpty ||
        _passwordController.text.isEmpty) {
      setState(() {
        _inlineError = 'Please enter both your username and password.';
      });
      return;
    }
    if (_inlineError != null) {
      setState(() => _inlineError = null);
    }

    final username = _usernameController.text.trim();
    final password = _passwordController.text;

    final success = await ref
        .read(authProvider.notifier)
        .login(
          username,
          password,
          rememberMe: _rememberMe,
        );

    if (!mounted) return;

    if (success) {
      await _finalizePasswordLogin(username);
      return;
    }

    final challenge = ref.read(authProvider.notifier).pendingTwoFactorChallenge;
    if (challenge != null) {
      final verified = await TwoFactorVerifyModal.show(
        context,
        challenge: challenge,
      );
      ref.read(authProvider.notifier).clearPendingTwoFactorChallenge();
      if (verified == true && mounted) {
        await _finalizePasswordLogin(username);
      }
      return;
    }

    FocusScope.of(context).unfocus();
    _showLoginError();
  }

  void _showForgotPasswordDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ForgotPasswordDialog(
        initialUsername: _usernameController.text,
        onSuccess: (msg) {
          showSuccessDialog(
            context,
            title: 'Success',
            message: msg,
          );
        },
      ),
    );
  }

  Future<void> _handleLoginScreenBack() async {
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

    if (_isBiometricAuthenticating || ref.read(authProvider).isLoading) {
      return;
    }

    final shouldExit = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.error),
            SizedBox(width: 10),
            Text('Confirm Exit'),
          ],
        ),
        content: const Text('Are you sure you want to exit the app?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Exit'),
          ),
        ],
      ),
    );

    if (shouldExit == true && mounted) {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleLoginScreenBack();
      },
      child: GestureDetector(
        onTap: () {
          FocusScope.of(context).unfocus();
        },
        child: Scaffold(
        resizeToAvoidBottomInset: false,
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
            child: ColoredBox(
              color: isDark
                  ? AppColors.darkPageBackground
                  : const Color(0xFFF4F6F5),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isLandscape =
                      constraints.maxWidth > constraints.maxHeight;
                  final useSplitCard = constraints.maxWidth >= 700 ||
                      (isLandscape && constraints.maxWidth >= 580);
                  final isCompactHeight = constraints.maxHeight < 520;
                  final cardBg =
                      isDark ? AppColors.darkSurfaceCard : Colors.white;
                  final cardBorder = isDark
                      ? AppColors.darkBorder.withValues(alpha: 0.75)
                      : AppColors.borderLight;
                  if (useSplitCard) {
                    final brandGradient = isDark
                        ? const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF183626), Color(0xFF0E2117)],
                          )
                        : const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF1D8C58), Color(0xFF105E39)],
                          );
                    return Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      child: SafeArea(
                        child: Center(
                          child: SingleChildScrollView(
                            padding: EdgeInsets.symmetric(
                              horizontal: isCompactHeight ? 16 : 28,
                              vertical: isCompactHeight ? 12 : 24,
                            ),
                            child: FadeTransition(
                              opacity: _cardFade,
                              child: SlideTransition(
                                position: _cardSlide,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: _needsAdminSetup ? 900 : 840,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Material(
                                        color: cardBg,
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(20),
                                          side: BorderSide(
                                            color: cardBorder,
                                            width: 1,
                                          ),
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: IntrinsicHeight(
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              // Left Brand Pane
                                              Expanded(
                                                flex: 44,
                                                child: Container(
                                                  decoration: BoxDecoration(
                                                    gradient: brandGradient,
                                                  ),
                                                  padding: EdgeInsets.all(
                                                    isCompactHeight ? 20 : 32,
                                                  ),
                                                  child: FadeTransition(
                                                    opacity: _headerFade,
                                                    child: SlideTransition(
                                                      position: _headerSlide,
                                                      child: Column(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Container(
                                                            padding:
                                                                const EdgeInsets
                                                                    .all(8),
                                                            decoration:
                                                                BoxDecoration(
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                alpha: isDark
                                                                    ? 0.10
                                                                    : 0.94,
                                                              ),
                                                              shape: BoxShape
                                                                  .circle,
                                                            ),
                                                            child: AppLogo(
                                                              width:
                                                                  isCompactHeight
                                                                      ? 56
                                                                      : 76,
                                                              height:
                                                                  isCompactHeight
                                                                      ? 56
                                                                      : 76,
                                                            ),
                                                          ),
                                                          SizedBox(
                                                            height:
                                                                isCompactHeight
                                                                    ? 12
                                                                    : 20,
                                                          ),
                                                          Text(
                                                            'RECORDS MANAGEMENT SYSTEM',
                                                            style: TextStyle(
                                                              fontSize: 10.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                              letterSpacing:
                                                                  1.2,
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                alpha: 0.78,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 4,
                                                          ),
                                                          Text(
                                                            'TIS RMS',
                                                            style: TextStyle(
                                                              fontSize:
                                                                  isCompactHeight
                                                                      ? 24
                                                                      : 30,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w800,
                                                              letterSpacing:
                                                                  -0.4,
                                                              color:
                                                                  Colors.white,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 6,
                                                          ),
                                                          Text(
                                                            'Talisay Integrated School\nTiaong, Quezon',
                                                            style: TextStyle(
                                                              fontSize:
                                                                  isCompactHeight
                                                                      ? 12.5
                                                                      : 14,
                                                              height: 1.4,
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                alpha: 0.86,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 6,
                                                          ),
                                                          const HolidayGreetingPill(
                                                            compact: true,
                                                            onBrandSurface:
                                                                true,
                                                          ),
                                                          if (!isCompactHeight) ...[
                                                            const SizedBox(
                                                              height: 24,
                                                            ),
                                                            Divider(
                                                              height: 1,
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                alpha: 0.18,
                                                              ),
                                                            ),
                                                            const SizedBox(
                                                              height: 16,
                                                            ),
                                                            _buildTrustFeatureRow(
                                                              Icons
                                                                  .document_scanner_outlined,
                                                              'Smart OCR & DepEd Forms',
                                                            ),
                                                            const SizedBox(
                                                              height: 8,
                                                            ),
                                                            _buildTrustFeatureRow(
                                                              Icons
                                                                  .verified_user_outlined,
                                                              'Role-Based Secure Access',
                                                            ),
                                                            const SizedBox(
                                                              height: 8,
                                                            ),
                                                            _buildTrustFeatureRow(
                                                              Icons
                                                                  .sync_rounded,
                                                              'Real-Time Multi-Device Sync',
                                                            ),
                                                          ],
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              // Right Form Pane
                                              Expanded(
                                                flex: 56,
                                                child: Center(
                                                  child: Padding(
                                                    padding: EdgeInsets.all(
                                                      isCompactHeight ? 20 : 32,
                                                    ),
                                                    child: _needsAdminSetup
                                                        ? _buildInitialAdminSetupForm()
                                                        : _buildLoginForm(),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 14),
                                      _buildFooterMetadata(isDark),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }

                  // Mobile Portrait: Centered Minimalist Layout
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.viewInsetsOf(context).bottom,
                    ),
                    child: SafeArea(
                      child: Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 24,
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: _needsAdminSetup ? 440 : 400,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FadeTransition(
                                  opacity: _headerFade,
                                  child: SlideTransition(
                                    position: _headerSlide,
                                    child: Column(
                                      children: [
                                        const AppLogo(
                                          width: 76,
                                          height: 76,
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          'TIS RMS',
                                          style: TextStyle(
                                            fontSize: 22,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: -0.3,
                                            color: isDark
                                                ? Colors.white
                                                : AppColors.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Talisay Integrated School • Tiaong, Quezon',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: isDark
                                                ? AppColors.darkTextSecondary
                                                : AppColors.textSecondary,
                                          ),
                                        ),
                                        const HolidayGreetingPill(
                                          compact: true,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 22),
                                FadeTransition(
                                  opacity: _cardFade,
                                  child: SlideTransition(
                                    position: _cardSlide,
                                    child: Material(
                                      color: cardBg,
                                      elevation: 0,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(20),
                                        side: BorderSide(
                                          color: cardBorder,
                                          width: 1,
                                        ),
                                      ),
                                        child: Padding(
                                          padding: const EdgeInsets.all(24),
                                          child: _needsAdminSetup
                                              ? _buildInitialAdminSetupForm()
                                              : _buildLoginForm(),
                                        ),
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 16),
                                _buildFooterMetadata(isDark),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    )));
  }

  Widget _buildFooterMetadata(bool isDark) {
    final mutedColor =
        isDark ? AppColors.darkTextSecondary : AppColors.textSecondary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          onPressed: () => PrivacyComplianceDialog.show(context),
          icon: Icon(
            Icons.verified_user_outlined,
            size: 14,
            color: AppColors.primaryGreen,
          ),
          label: Text(
            'Privacy & Compliance (R.A. 10173 · ISO)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: mutedColor,
            ),
          ),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: const Size(0, 30),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: AppColors.primaryGreen,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _appVersion != null
                  ? 'Server Connected · v$_appVersion'
                  : 'Server Connected',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: mutedColor.withValues(alpha: 0.78),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTrustFeatureRow(IconData icon, String label) {
    return Row(
      children: [
        Icon(icon, size: 15, color: Colors.white.withValues(alpha: 0.85)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.white.withValues(alpha: 0.88),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInitialAdminSetupForm() {
    final authState = ref.watch(authProvider);
    final isLoading = authState.isLoading;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter):
            _handleCreateInitialAdmin,
        const SingleActivator(LogicalKeyboardKey.numpadEnter):
            _handleCreateInitialAdmin,
      },
      child: AutofillGroup(
        child: Form(
          key: _setupFormKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primaryGreen.withValues(
                      alpha: isDark ? 0.18 : 0.10,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.admin_panel_settings_outlined,
                        size: 14,
                        color: AppColors.primaryGreen,
                      ),
                      SizedBox(width: 6),
                      Text(
                        'First-Run Setup',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryGreen,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Create Administrator Account',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Set up the initial administrator to start using TIS RMS.',
                style: TextStyle(
                  fontSize: 13,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSizes.p20),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: AppTextField(
                      label: 'First Name',
                      isRequired: true,
                      hintText: 'e.g. Juan',
                      controller: _setupFirstNameController,
                      focusNode: _setupFirstNameFocus,
                      textCapitalization: TextCapitalization.words,
                      autofillHints: const [AutofillHints.givenName],
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(context)
                          .requestFocus(_setupLastNameFocus),
                      validator: (v) =>
                          AppValidators.validateRequired(v, 'First Name'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTextField(
                      label: 'Last Name',
                      isRequired: true,
                      hintText: 'e.g. Dela Cruz',
                      controller: _setupLastNameController,
                      focusNode: _setupLastNameFocus,
                      textCapitalization: TextCapitalization.words,
                      autofillHints: const [AutofillHints.familyName],
                      textInputAction: TextInputAction.next,
                      onFieldSubmitted: (_) => FocusScope.of(context)
                          .requestFocus(_setupUsernameFocus),
                      validator: (v) =>
                          AppValidators.validateRequired(v, 'Last Name'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              AppTextField(
                label: 'Username',
                isRequired: true,
                hintText: 'e.g. admin',
                prefixIcon: Icons.person_outline,
                controller: _setupUsernameController,
                focusNode: _setupUsernameFocus,
                autofillHints: const [AutofillHints.newUsername],
                textInputAction: TextInputAction.next,
                onFieldSubmitted: (_) =>
                    FocusScope.of(context).requestFocus(_setupEmailFocus),
                validator: (v) => AppValidators.validateRequired(v, 'Username'),
              ),
              const SizedBox(height: 14),
              AppTextField(
                label: 'Email Address',
                hintText: 'Optional (for account recovery)',
                prefixIcon: Icons.email_outlined,
                controller: _setupEmailController,
                focusNode: _setupEmailFocus,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                textInputAction: TextInputAction.next,
                onFieldSubmitted: (_) =>
                    FocusScope.of(context).requestFocus(_setupPasswordFocus),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return null;
                  return AppValidators.validateEmail(v.trim());
                },
              ),
              const SizedBox(height: 14),
              AppTextField(
                label: 'Password',
                isRequired: true,
                hintText: 'Create a strong password',
                prefixIcon: Icons.lock_outline,
                controller: _setupPasswordController,
                focusNode: _setupPasswordFocus,
                autofillHints: const [AutofillHints.newPassword],
                isPassword: true,
                obscureText: _obscureSetupPassword,
                onToggleVisibility: () => setState(
                  () => _obscureSetupPassword = !_obscureSetupPassword,
                ),
                textInputAction: TextInputAction.next,
                onFieldSubmitted: (_) => FocusScope.of(context)
                    .requestFocus(_setupConfirmPasswordFocus),
                validator: AppValidators.validatePasswordComplexity,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                onChanged: (_) => setState(() {}),
              ),
              if (_setupPasswordController.text.isNotEmpty) ...[
                const SizedBox(height: 6),
                PasswordStrengthIndicator(
                  password: _setupPasswordController.text,
                ),
              ],
              const SizedBox(height: 14),
              AppTextField(
                label: 'Confirm Password',
                isRequired: true,
                hintText: 'Re-enter your password',
                prefixIcon: Icons.lock_outline,
                controller: _setupConfirmPasswordController,
                focusNode: _setupConfirmPasswordFocus,
                autofillHints: const [AutofillHints.newPassword],
                isPassword: true,
                obscureText: _obscureSetupConfirmPassword,
                onToggleVisibility: () => setState(
                  () => _obscureSetupConfirmPassword =
                      !_obscureSetupConfirmPassword,
                ),
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _handleCreateInitialAdmin(),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                validator: (v) {
                  if (v == null || v.isEmpty) {
                    return 'Confirm Password is required';
                  }
                  if (v != _setupPasswordController.text) {
                    return 'Passwords do not match';
                  }
                  return null;
                },
              ),
              const SizedBox(height: AppSizes.p20),
              if (_inlineError != null) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: isDark ? 0.16 : 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.red.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 17,
                        color: Colors.red,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _inlineError!,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Colors.red,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      InkWell(
                        onTap: () => setState(() => _inlineError = null),
                        child: const Icon(
                          Icons.close,
                          size: 16,
                          color: Colors.red,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              SizedBox(
                height: 48,
                child: PrimaryButton(
                  label: 'Create Admin & Sign In',
                  isLoading: isLoading,
                  onPressed: _handleCreateInitialAdmin,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLoginForm() {
    final authState = ref.watch(authProvider);
    final isLoading = authState.isLoading;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _handleLogin,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _handleLogin,
      },
      child: AutofillGroup(
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Sign In',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Access your school records account',
            style: TextStyle(
              fontSize: 13,
              color: isDark
                  ? AppColors.darkTextSecondary
                  : AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSizes.p20),
          AppTextField(
            label: 'Username',
            hintText: 'Enter your username',
            prefixIcon: Icons.person_outline,
            controller: _usernameController,
            focusNode: _usernameFocus,
            autofillHints: const [AutofillHints.username, AutofillHints.email],
            textInputAction: TextInputAction.next,
            onFieldSubmitted: (_) => FocusScope.of(context).requestFocus(_passwordFocus),
          ),
          const SizedBox(height: 14),
          AppTextField(
            label: 'Password',
            hintText: 'Enter your password',
            prefixIcon: Icons.lock_outline,
            controller: _passwordController,
            focusNode: _passwordFocus,
            autofillHints: const [AutofillHints.password],
            isPassword: true,
            obscureText: _obscurePassword,
            onToggleVisibility: () =>
                setState(() => _obscurePassword = !_obscurePassword),
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _handleLogin(),
          ),
          const SizedBox(height: AppSizes.p8),

          // Remember Me + Forgot Password row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => _rememberMe = !_rememberMe),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: Checkbox(
                          value: _rememberMe,
                          activeColor: AppColors.primaryGreen,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          onChanged: (val) =>
                              setState(() => _rememberMe = val ?? false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Remember me',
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
              ),
              TextButton(
                onPressed: _showForgotPasswordDialog,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  'Forgot password?',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.primaryGreen,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: AppSizes.p20),
          if (_capsLockOn) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Icon(Icons.keyboard_capslock_rounded,
                      size: 15, color: Colors.amber.shade700),
                  const SizedBox(width: 6),
                  Text(
                    'Caps Lock is on',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber.shade700,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_inlineError != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: isDark ? 0.16 : 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline_rounded,
                      size: 17, color: Colors.red),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _inlineError!,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Colors.red,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () => setState(() => _inlineError = null),
                    child: const Icon(Icons.close, size: 16, color: Colors.red),
                  ),
                ],
              ),
            ),
          ],
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: PrimaryButton(
                    label: 'Sign In',
                    isLoading: isLoading,
                    onPressed: _handleLogin,
                  ),
                ),
              ),
              if (_biometricSupported && _hasBiometricCredentials) ...[
                const SizedBox(width: 10),
                Tooltip(
                  message: _biometricUsername != null &&
                          _biometricUsername!.isNotEmpty
                      ? 'Sign in with ${BiometricAuthService.shortLabelFor(_deviceAuthType)} ($_biometricUsername)'
                      : 'Sign in with ${BiometricAuthService.shortLabelFor(_deviceAuthType)}',
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: OutlinedButton(
                      onPressed: (isLoading || _isBiometricAuthenticating)
                          ? null
                          : _handleBiometricLogin,
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: AppColors.primaryGreen
                            .withValues(alpha: isDark ? 0.14 : 0.08),
                        side: BorderSide(
                          color: AppColors.primaryGreen.withValues(alpha: 0.45),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        child: _isBiometricAuthenticating
                            ? const SizedBox(
                                key: ValueKey('bio-loading'),
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.primaryGreen,
                                ),
                              )
                            : Icon(
                                _deviceAuthIcon,
                                key: const ValueKey('bio-icon'),
                                color: AppColors.primaryGreen,
                                size: 24,
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_biometricSupported && _hasBiometricCredentials) ...[
            const SizedBox(height: 10),
            Center(
              child: Builder(builder: (context) {
                final typed = _usernameController.text.trim();
                final isBio = _deviceAuthType == DeviceAuthType.biometric;
                final authShort =
                    BiometricAuthService.shortLabelFor(_deviceAuthType);
                final String caption;
                final bool isWarning;

                if (typed.isNotEmpty) {
                  final hasCreds = _enrolledBiometricUsers
                      .any((u) => u.toLowerCase() == typed.toLowerCase());
                  if (hasCreds) {
                    caption = '$authShort unlock ready for @$typed';
                    isWarning = false;
                  } else {
                    caption = isBio
                        ? '@$typed has not enabled biometrics'
                        : '@$typed has not enabled Device Lock';
                    isWarning = true;
                  }
                } else if (_enrolledBiometricUsers.length > 1) {
                  caption = isBio
                      ? 'Tap fingerprint to select account to unlock'
                      : 'Tap Device Lock to select account to unlock';
                  isWarning = false;
                } else if (_enrolledBiometricUsers.isNotEmpty) {
                  caption =
                      '$authShort unlock ready for @${_enrolledBiometricUsers.first}';
                  isWarning = false;
                } else {
                  caption = '';
                  isWarning = false;
                }

                if (caption.isEmpty) return const SizedBox.shrink();
                final canQuickTap =
                    !isWarning && !isLoading && !_isBiometricAuthenticating;
                return InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: canQuickTap ? _handleBiometricLogin : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: isWarning
                                ? Colors.orange.shade700
                                : AppColors.primaryGreen,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            caption,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: isWarning
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: isWarning
                                  ? Colors.orange.shade700
                                  : (isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.textSecondary),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ],
        ],
      ),
      ),
    );
  }
}

// ================================================================
// FORGOT PASSWORD OTP DIALOG (EMAIL & PHONE SMS MULTI-STEP)
// ================================================================
// ================================================================
// FORGOT PASSWORD DIALOG (EMAIL OTP VERIFICATION)
// ================================================================
class _ForgotPasswordDialog extends ConsumerStatefulWidget {
  final void Function(String message) onSuccess;
  final String? initialUsername;
  const _ForgotPasswordDialog({required this.onSuccess, this.initialUsername});

  @override
  ConsumerState<_ForgotPasswordDialog> createState() =>
      _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends ConsumerState<_ForgotPasswordDialog> {
  final _usernameFormKey = GlobalKey<FormState>();
  final _resetFormKey = GlobalKey<FormState>();

  final _usernameCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  final _newPassCtrl = TextEditingController();
  final _confirmPassCtrl = TextEditingController();

  int _currentStep = 0; // 0: Enter Username, 1: Enter OTP & Set New Password
  bool _isLoading = false;
  bool _obscurePasswords = true;
  String? _maskedEmail;

  Timer? _cooldownTimer;
  int _cooldownSeconds = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialUsername != null &&
        widget.initialUsername!.trim().isNotEmpty) {
      _usernameCtrl.text = widget.initialUsername!.trim();
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _usernameCtrl.dispose();
    _otpCtrl.dispose();
    _newPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  void _startCooldown([int seconds = 60]) {
    _cooldownTimer?.cancel();
    setState(() => _cooldownSeconds = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _cooldownSeconds = 0);
      } else {
        setState(() => _cooldownSeconds--);
      }
    });
  }

  // ── Step 0: Find Account & Send Email OTP ─────────────────────────────────
  Future<void> _handleSendEmailOtp() async {
    if (!_usernameFormKey.currentState!.validate()) return;
    final username = _usernameCtrl.text.trim();

    setState(() => _isLoading = true);
    try {
      final repo = ref.read(authRepositoryProvider);
      
      // 1. Lookup account to verify email exists & get masked email
      final lookup = await repo.lookupResetOptions(username);
      _maskedEmail = lookup['maskedEmail'] as String?;

      // 2. Dispatch OTP to email
      await repo.sendEmailOtp(username);

      if (!mounted) return;
      _startCooldown(60);
      setState(() {
        _otpCtrl.clear();
        _currentStep = 1;
      });
    } catch (e) {
      if (mounted) {
        showErrorDialog(
          context,
          'Error',
          e.toString().replaceAll('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Step 1: Verify OTP & Reset Password ───────────────────────────────────
  Future<void> _handleResetPassword() async {
    if (!_resetFormKey.currentState!.validate()) return;

    final username = _usernameCtrl.text.trim();
    final otp = _otpCtrl.text.trim();
    final newPass = _newPassCtrl.text;
    final confirmPass = _confirmPassCtrl.text;

    if (newPass != confirmPass) {
      showErrorDialog(context, 'Error', 'Passwords do not match.');
      return;
    }

    setState(() => _isLoading = true);

    try {
      final repo = ref.read(authRepositoryProvider);
      final message = await repo.resetPasswordEmailOtp(
        username: username,
        otp: otp,
        newPassword: newPass,
        confirmPassword: confirmPass,
      );

      if (mounted) {
        Navigator.pop(context);
        widget.onSuccess(message);
      }
    } catch (e) {
      if (mounted) {
        showErrorDialog(
          context,
          'Error',
          e.toString().replaceAll('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool get _hasResetProgress =>
      _otpCtrl.text.trim().isNotEmpty ||
      _newPassCtrl.text.isNotEmpty ||
      _confirmPassCtrl.text.isNotEmpty;

  Future<bool> _confirmDiscard({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
        ),
        title: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        content: Text(message, style: const TextStyle(fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _handleBackStep() async {
    if (_isLoading) return;
    final ok = await _confirmDiscard(
      title: 'Go Back?',
      message: _hasResetProgress
          ? 'Your entered verification code and password fields will be cleared.'
          : 'You already requested a verification code. Go back to the username step?',
      confirmLabel: 'Go Back',
    );
    if (!ok || !mounted) return;
    setState(() {
      _otpCtrl.clear();
      _newPassCtrl.clear();
      _confirmPassCtrl.clear();
      _currentStep = 0;
    });
  }

  Future<void> _handleClose() async {
    if (_isLoading) return;
    final ok = await _confirmDiscard(
      title: 'Cancel Recovery?',
      message: _currentStep == 1
          ? 'Exit password recovery? You will need to request a new code if you leave.'
          : 'Are you sure you want to exit account recovery?',
      confirmLabel: 'Exit',
    );
    if (!ok || !mounted) return;
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderColor = isDark ? AppColors.darkBorder : Colors.grey.shade300;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _isLoading) return;
        if (_currentStep == 1) {
          _handleBackStep();
        } else {
          _handleClose();
        }
      },
      child: Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusLarge),
        ),
        insetPadding: EdgeInsets.symmetric(
          horizontal: isMobile ? 16 : 24,
          vertical: 24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isMobile ? 20 : 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (_currentStep > 0) ...[
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        tooltip: 'Back',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        onPressed: _isLoading ? null : _handleBackStep,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.primaryGreen.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        _currentStep == 0
                            ? Icons.mark_email_unread_outlined
                            : Icons.lock_reset_rounded,
                        color: AppColors.primaryGreen,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _currentStep == 0
                                ? 'Account Recovery'
                                : 'Reset Password',
                            style: TextStyle(
                              fontSize: isMobile ? 17 : 19,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _currentStep == 0
                                ? 'Verify via registered email'
                                : 'Enter code & choose new password',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      tooltip: 'Close',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      onPressed: _isLoading ? null : _handleClose,
                    ),
                  ],
                ),

                const SizedBox(height: 16),
                Divider(height: 1, color: borderColor.withValues(alpha: 0.6)),
                const SizedBox(height: 18),

                // ── STEP 0: Enter Username & Send Email OTP ─────────────────
                if (_currentStep == 0) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.darkSurface2
                          : Colors.grey.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: borderColor.withValues(alpha: 0.8),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 18,
                          color: AppColors.primaryGreen,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Enter your username to receive a 6-digit verification code on your registered email address.',
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Form(
                    key: _usernameFormKey,
                    child: AppTextField(
                      hintText: 'Username',
                      prefixIcon: Icons.person_outline,
                      controller: _usernameCtrl,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _handleSendEmailOtp(),
                      validator: (v) =>
                          AppValidators.validateRequired(v, 'Username'),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 46,
                          child: OutlinedButton(
                            onPressed: _isLoading ? null : _handleClose,
                            style: OutlinedButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              side: BorderSide(color: borderColor),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: SizedBox(
                          height: 46,
                          child: PrimaryButton(
                            label: 'Send Code',
                            isLoading: _isLoading,
                            onPressed: _handleSendEmailOtp,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                // ── STEP 1: Enter OTP & Set New Password ────────────────────
                if (_currentStep == 1) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryGreen.withValues(
                        alpha: isDark ? 0.14 : 0.08,
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppColors.primaryGreen.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.mark_email_read_outlined,
                          color: AppColors.primaryGreen,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Code sent to ${_maskedEmail ?? "your registered email"}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  Form(
                    key: _resetFormKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Verification Code',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            TextButton(
                              onPressed: (_cooldownSeconds == 0 && !_isLoading)
                                  ? _handleSendEmailOtp
                                  : null,
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(
                                _cooldownSeconds > 0
                                    ? 'Resend (${_cooldownSeconds}s)'
                                    : 'Resend Code',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        AppTextField(
                          hintText: '6-digit code',
                          prefixIcon: Icons.pin_outlined,
                          controller: _otpCtrl,
                          keyboardType: TextInputType.number,
                          textInputAction: TextInputAction.next,
                          maxLength: 6,
                          counterText: '',
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          validator: (v) {
                            if (v == null || v.trim().length != 6) {
                              return 'Enter full 6-digit code';
                            }
                            return null;
                          },
                        ),

                        const SizedBox(height: 14),

                        AppTextField(
                          hintText: 'New Password',
                          prefixIcon: Icons.lock_outline,
                          controller: _newPassCtrl,
                          isPassword: true,
                          obscureText: _obscurePasswords,
                          textInputAction: TextInputAction.next,
                          onToggleVisibility: () => setState(
                              () => _obscurePasswords = !_obscurePasswords),
                          validator: AppValidators.validatePasswordComplexity,
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          onChanged: (_) => setState(() {}),
                        ),

                        if (_newPassCtrl.text.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          PasswordStrengthIndicator(
                            password: _newPassCtrl.text,
                          ),
                        ],

                        const SizedBox(height: 14),

                        AppTextField(
                          hintText: 'Confirm New Password',
                          prefixIcon: Icons.lock_outline,
                          controller: _confirmPassCtrl,
                          isPassword: true,
                          obscureText: _obscurePasswords,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _handleResetPassword(),
                          onToggleVisibility: () => setState(
                              () => _obscurePasswords = !_obscurePasswords),
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Confirm Password is required';
                            }
                            if (v != _newPassCtrl.text) {
                              return 'Passwords do not match';
                            }
                            return null;
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 22),

                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 46,
                          child: OutlinedButton(
                            onPressed: _isLoading ? null : _handleBackStep,
                            style: OutlinedButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              side: BorderSide(color: borderColor),
                            ),
                            child: const Text('Back'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: SizedBox(
                          height: 46,
                          child: PrimaryButton(
                            label: 'Reset Password',
                            isLoading: _isLoading,
                            onPressed: _handleResetPassword,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
