import 'dart:async';
import 'dart:io';
import 'dart:ui' show PathMetric;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:desktop_drop/desktop_drop.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_sizes.dart';
import '../../../../domain/entities/setup_models.dart';
import '../../../../domain/entities/document_requirement_model.dart';
import '../../../providers/setup_provider.dart';
import '../../../providers/ocr_provider.dart';
import '../../../providers/student_provider.dart';
import '../../../providers/document_provider.dart';
import '../../documents/widgets/document_preview_modal.dart';
import 'student_form_helpers.dart';
import 'bulk_ocr_import_dialog.dart';
import '../../../shared/widgets/app_button_loader.dart';
import '../../../shared/widgets/ocr_scanning_animation.dart';
import '../../../shared/widgets/adaptive_side_sheet.dart';
import '../../../shared/inputs/app_text_field.dart';

class AddStudentModal extends ConsumerStatefulWidget {
  final bool isDialog;
  const AddStudentModal({super.key, this.isDialog = false});

  static Future<bool?> show(BuildContext context) {
    if (useWindowsRightSideSheet(context)) {
      return showAdaptiveSideSheet<bool>(
        context: context,
        width: 480,
        isDismissible: false,
        fallbackAsDialog: true,
        barrierColor: Colors.black.withValues(alpha: 0.45),
        builder: (_) => const AddStudentModal(isDialog: true),
      );
    }
    return Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AddStudentModal()),
    );
  }

  @override
  ConsumerState<AddStudentModal> createState() => _AddStudentModalState();
}

class _AddStudentModalState extends ConsumerState<AddStudentModal> {
  final _studentFormKey = GlobalKey<FormState>();
  final _enrollmentFormKey = GlobalKey<FormState>();

  late TextEditingController _lrnController;
  late TextEditingController _firstNameController;
  late TextEditingController _middleNameController;
  late TextEditingController _lastNameController;
  late TextEditingController _extController;
  late TextEditingController _trackStrandController;

  int _currentStep = 0;
  String _selectedSex = 'Male';
  DateTime? _selectedDob;
  bool _is4ps = false;
  bool _isLoading = false;
  String? _errorMessage;

  int? _selectedAcademicYearId;
  int? _selectedGradeLevel;
  int? _selectedSectionId;
  String? _trackStrand;

  File? _ocrScannedFile;
  String? _ocrScannedDocType;
  String? _ocrDetectedLevel; // 'JHS' or 'SHS'
  int? _selectedOcrRequirementId;
  bool _ocrRequirementUserOverridden = false;
  bool _saveOcrDocumentToRecords = true;
  bool _showOcrPreview = true;
  double? _lastRequestedSheetWidth;

  String get _scannedFileName {
    final path = _ocrScannedFile?.path;
    if (path == null || path.isEmpty) return 'Scanned Document';
    return path.split(RegExp(r'[/\\]')).last;
  }

  void _syncSideSheetWidth(double? targetWidth) {
    if (_lastRequestedSheetWidth == targetWidth) return;
    _lastRequestedSheetWidth = targetWidth;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setAdaptiveSideSheetWidth(context, targetWidth);
    });
  }

  static const _extSuggestions = [
    'JR.',
    'SR.',
    'II',
    'III',
    'IV',
    'V',
    'VI',
  ];

  @override
  void initState() {
    super.initState();
    _selectedGradeLevel = 7;
    _lrnController = TextEditingController();
    _firstNameController = TextEditingController();
    _middleNameController = TextEditingController();
    _lastNameController = TextEditingController();
    _extController = TextEditingController();
    _trackStrandController = TextEditingController();
    HardwareKeyboard.instance.addHandler(_handleEscapeKey);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.invalidate(academicYearsListProvider);
        ref.invalidate(gradeLevelsListProvider);
        ref.invalidate(sectionsListProvider);
      }
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleEscapeKey);
    _lrnController.dispose();
    _firstNameController.dispose();
    _middleNameController.dispose();
    _lastNameController.dispose();
    _extController.dispose();
    _trackStrandController.dispose();
    super.dispose();
  }

  void _handleBackPress() {
    if (_isLoading) return;
    if (_currentStep > 0) {
      setState(() {
        _errorMessage = null;
        _currentStep--;
      });
    } else {
      _confirmClose();
    }
  }

  bool _handleEscapeKey(KeyEvent event) {
    if (!mounted) return false;
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) {
      return false;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    _handleBackPress();
    return true;
  }

  bool get _hasAnyData {
    return _lrnController.text.isNotEmpty ||
        _firstNameController.text.isNotEmpty ||
        _middleNameController.text.isNotEmpty ||
        _lastNameController.text.isNotEmpty ||
        _extController.text.isNotEmpty ||
        _selectedDob != null ||
        _ocrScannedFile != null;
  }

  void _confirmClose() {
    if (_isLoading) return;
    if (!_hasAnyData) {
      Navigator.of(context).pop();
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard Changes?'),
        content: const Text(
          'You have unsaved information. Are you sure you want to close this window?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('CANCEL'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).pop();
            },
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('DISCARD'),
          ),
        ],
      ),
    );
  }

  String? _detectDocType(String fileName) {
    final lower = fileName.toLowerCase();
    // Check SF10 BEFORE SF9 so "sf10" / "form 137" never false-matches SF9/SF1
    if (lower.contains('sf10') ||
        lower.contains('sf-10') ||
        lower.contains('sf 10') ||
        lower.contains('permanent record') ||
        lower.contains('permanentrecord') ||
        lower.contains('student permanent record') ||
        lower.contains('school form 10') ||
        lower.contains('school-form-10') ||
        lower.contains('form 137') ||
        lower.contains('form-137') ||
        lower.contains('form137') ||
        lower.contains('form 137-a') ||
        lower.contains('form 137a') ||
        lower.contains('form 10') ||
        lower.contains('form-10')) {
      return 'SF10';
    }
    if (lower.contains('sf9') ||
        lower.contains('sf-9') ||
        lower.contains('sf 9') ||
        lower.contains('report card') ||
        lower.contains('reportcard') ||
        lower.contains('student report card') ||
        lower.contains('form 138') ||
        lower.contains('form-138') ||
        lower.contains('form138') ||
        lower.contains('school form 9') ||
        lower.contains('school-form-9') ||
        lower.contains('form 9') ||
        lower.contains('form-9')) {
      return 'SF9';
    }
    return null;
  }

  /// Detects whether a scanned document belongs to `'JHS'` or `'SHS'` from
  /// its filename, OCR-extracted grade level, or SHS track/strand.
  String? _detectSchoolLevel({
    String? fileName,
    String? ocrGradeLevel,
    String? ocrTrackStrand,
  }) {
    final lower = (fileName ?? '').toLowerCase();
    if (lower.contains('sshs') ||
        lower.contains('shs') ||
        lower.contains('senior high') ||
        lower.contains('senior-high') ||
        lower.contains('senior_high') ||
        RegExp(r'\b(grade|gr\.?|g)[\s_-]*(11|12)\b').hasMatch(lower)) {
      return 'SHS';
    }
    if (lower.contains('jhs') ||
        lower.contains('junior high') ||
        lower.contains('junior-high') ||
        lower.contains('junior_high') ||
        RegExp(r'\b(grade|gr\.?|g)[\s_-]*(7|8|9|10)\b').hasMatch(lower)) {
      return 'JHS';
    }
    final gradeNum = int.tryParse(
      (ocrGradeLevel ?? '').replaceAll(RegExp(r'\D'), ''),
    );
    if (gradeNum != null) {
      if (gradeNum >= 11 && gradeNum <= 12) return 'SHS';
      if (gradeNum >= 7 && gradeNum <= 10) return 'JHS';
    }
    if ((ocrTrackStrand ?? '').trim().isNotEmpty) {
      return 'SHS';
    }
    return null;
  }

  /// Auto-matches a database [DocumentRequirementModel] for the scanned OCR
  /// document type (`SF10`, `SF9`, etc.) and student level (`JHS` / `SHS`).
  DocumentRequirementModel? _autoMatchOcrRequirement(
    List<DocumentRequirementModel> reqs, {
    String? docType,
    int? gradeLevel,
    String? detectedLevel,
  }) {
    final enabled = reqs.where((r) => r.isEnabled).toList();
    if (enabled.isEmpty) return null;

    final dType = (docType ?? '').trim().toLowerCase();
    // Prefer the level detected directly from the scanned document (e.g. SSHS/SHS/JHS)
    // over the Enrollment step's default gradeLevel (which initializes to Grade 7).
    final targetLevel = (detectedLevel != null && detectedLevel.isNotEmpty)
        ? detectedLevel.toUpperCase()
        : (gradeLevel != null ? (gradeLevel >= 11 ? 'SHS' : 'JHS') : null);

    bool matchesType(DocumentRequirementModel r) {
      if (dType.isEmpty) return false;
      final rName = r.name.toLowerCase();
      if (dType == 'sf10') {
        return rName.contains('sf10') ||
            rName.contains('sf-10') ||
            rName.contains('sf 10') ||
            rName.contains('137') ||
            rName.contains('permanent record') ||
            rName.contains('school form 10') ||
            rName.contains('form 10');
      }
      if (dType == 'sf9') {
        return rName.contains('sf9') ||
            rName.contains('sf-9') ||
            rName.contains('sf 9') ||
            rName.contains('138') ||
            rName.contains('report card') ||
            rName.contains('school form 9') ||
            rName.contains('form 9');
      }
      return rName.contains(dType);
    }

    bool isExplicitLevelMatch(DocumentRequirementModel r) {
      if (targetLevel == null) return false;
      final otherLevel = targetLevel == 'SHS' ? 'JHS' : 'SHS';
      final nameUp = r.name.toUpperCase();
      final catUp = r.category.toUpperCase();
      final levelsUp = r.schoolLevels.toUpperCase();
      final nameHasTarget = nameUp.contains(targetLevel) ||
          (targetLevel == 'SHS' && nameUp.contains('SENIOR HIGH')) ||
          (targetLevel == 'JHS' && nameUp.contains('JUNIOR HIGH'));
      final nameHasOther = nameUp.contains(otherLevel) ||
          (otherLevel == 'SHS' && nameUp.contains('SENIOR HIGH')) ||
          (otherLevel == 'JHS' && nameUp.contains('JUNIOR HIGH'));
      if (nameHasTarget && !nameHasOther) return true;
      if (catUp == targetLevel && !nameHasOther) return true;
      if (levelsUp == targetLevel && !nameHasOther) return true;
      return false;
    }

    bool supportsLevel(DocumentRequirementModel r) {
      if (targetLevel == null) return true;
      final otherLevel = targetLevel == 'SHS' ? 'JHS' : 'SHS';
      final nameUp = r.name.toUpperCase();
      final catUp = r.category.toUpperCase();
      final levelsUp = r.schoolLevels.toUpperCase();
      if (nameUp.contains(otherLevel) && !nameUp.contains(targetLevel)) {
        return false;
      }
      return catUp == targetLevel || levelsUp.contains(targetLevel);
    }

    // 1. Prefer exact type + explicit JHS/SHS requirement (e.g. "SF10 (SHS)")
    for (final r in enabled) {
      if (matchesType(r) && isExplicitLevelMatch(r)) return r;
    }
    // 2. Next prefer exact type + requirement supporting that level (e.g. JHS,SHS)
    for (final r in enabled) {
      if (matchesType(r) && supportsLevel(r)) return r;
    }
    // 3. Fallback to any enabled requirement matching the doc type
    for (final r in enabled) {
      if (matchesType(r)) return r;
    }
    return null;
  }

  Future<String?> _askDocType() async {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusLarge),
        ),
        icon: const Icon(
          Icons.help_outline_rounded,
          color: AppColors.primaryGreen,
          size: 36,
        ),
        title: const Text(
          'Select Document Type',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        content: const Text(
          "Couldn't auto-detect the document type from the filename.\n"
          'Please select the correct type:',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
        ),
        actionsPadding: const EdgeInsets.only(
          left: 16,
          right: 16,
          bottom: 20,
          top: 8,
        ),
        actions: [
          SizedBox(
            width: double.infinity,
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop('SF9'),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: AppColors.primaryGreen),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          AppSizes.radiusMedium,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    child: const Text(
                      'SF9\nReport Card',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primaryGreen,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(ctx).pop('SF10'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primaryGreen,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          AppSizes.radiusMedium,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    child: const Text(
                      'SF10\nPermanent Record',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  DateTime? _parseFlexibleDob(String? input) {
    if (input == null || input.trim().isEmpty) return null;
    final str = input.trim();
    try {
      return DateTime.parse(str);
    } catch (_) {}
    final slash = RegExp(r'^(\d{1,2})[\/\-\.](\d{1,2})[\/\-\.](\d{2,4})$').firstMatch(str);
    if (slash != null) {
      int m = int.parse(slash.group(1)!);
      int d = int.parse(slash.group(2)!);
      int y = int.parse(slash.group(3)!);
      if (y < 100) y += (y <= 30 ? 2000 : 1900);
      if (m > 12 && d <= 12) {
        final tmp = m;
        m = d;
        d = tmp;
      }
      return DateTime(y, m, d);
    }
    return null;
  }

  Future<void> _handleOcrScan(
    File file,
    String fileName,
    String fileSize,
  ) async {
    if (_isLoading) return;
    setState(() {
      _errorMessage = null;
      _ocrScannedFile = file;
    });

    String? docType = _detectDocType(fileName);
    if (docType == null) {
      if (!mounted) return;
      docType = await _askDocType();
    }

    if (docType == null || !mounted) return;
    _ocrScannedDocType = docType;
    _ocrDetectedLevel = _detectSchoolLevel(fileName: fileName);
    _ocrRequirementUserOverridden = false;
    final loadedReqs =
        ref.read(documentRequirementsProvider).asData?.value ?? [];
    _selectedOcrRequirementId = _autoMatchOcrRequirement(
      loadedReqs,
      docType: docType,
      gradeLevel: _selectedGradeLevel,
      detectedLevel: _ocrDetectedLevel,
    )?.id;
    _saveOcrDocumentToRecords = true;
    setState(() {
      _isLoading = true;
    });

    try {
      final ocrResult = await ref
          .read(ocrProvider.notifier)
          .processDocument(file: file, fileName: fileName, docType: docType);
      if (!mounted || ocrResult == null) return;
      setState(() {
        if (ocrResult.lrn.isNotEmpty) _lrnController.text = ocrResult.lrn;
        if (ocrResult.firstName.isNotEmpty) {
          _firstNameController.text = ocrResult.firstName.trim().toUpperCase();
        }
        if (ocrResult.lastName.isNotEmpty) {
          _lastNameController.text = ocrResult.lastName.trim().toUpperCase();
        }
        _middleNameController.text = ocrResult.middleName.trim().toUpperCase();
        _extController.text = ocrResult.extension.trim().toUpperCase();
        if (ocrResult.sex == 'Male' || ocrResult.sex == 'Female') {
          _selectedSex = ocrResult.sex;
        }
        if (ocrResult.dob != null && ocrResult.dob!.isNotEmpty) {
          _selectedDob = _parseFlexibleDob(ocrResult.dob);
        }
        _ocrDetectedLevel = _detectSchoolLevel(
          fileName: fileName,
          ocrGradeLevel: ocrResult.gradeLevel,
          ocrTrackStrand: ocrResult.trackStrand,
        );
        if (!_ocrRequirementUserOverridden) {
          final currentReqs =
              ref.read(documentRequirementsProvider).asData?.value ?? [];
          _selectedOcrRequirementId = _autoMatchOcrRequirement(
            currentReqs,
            docType: _ocrScannedDocType,
            gradeLevel: _selectedGradeLevel,
            detectedLevel: _ocrDetectedLevel,
          )?.id;
        }
        _ocrScannedFile = file;
        _showOcrPreview = true;
        _currentStep = 1;
      });
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      final msg = raw.startsWith('Exception: ') ? raw.substring(11) : raw;
      setState(() => _errorMessage = msg);
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  String? _validateLRN(String? value) {
    if (value == null || value.trim().isEmpty) return 'LRN is required.';
    if (!RegExp(r'^\d{12}$').hasMatch(value.trim())) {
      return 'LRN must be exactly 12 digits (numbers only).';
    }
    return null;
  }

  String? _validateRequired(String? value, String fieldName) {
    if (value == null || value.trim().isEmpty) {
      return '$fieldName is required.';
    }
    return null;
  }

  Future<void> _handleSave() async {
    setState(() => _errorMessage = null);
    if (!(_enrollmentFormKey.currentState?.validate() ?? false)) {
      return;
    }
    if (_selectedAcademicYearId == null) {
      setState(() => _errorMessage = 'Please select an Academic Year.');
      return;
    }
    if (_selectedGradeLevel == null) {
      setState(() => _errorMessage = 'Please select a Grade Level.');
      return;
    }
    if (_selectedSectionId == null) {
      setState(() => _errorMessage = 'Please select a Section.');
      return;
    }

    setState(() => _isLoading = true);
    try {
      final notifier = ref.read(studentMutationProvider.notifier);
      final studentId = await notifier.createStudent(
        lrn: _lrnController.text.trim(),
        firstName: _firstNameController.text.trim().toUpperCase(),
        middleName: _middleNameController.text.trim().isEmpty
            ? null
            : _middleNameController.text.trim().toUpperCase(),
        lastName: _lastNameController.text.trim().toUpperCase(),
        extension: _extController.text.trim().isEmpty
            ? null
            : _extController.text.trim().toUpperCase(),
        sex: _selectedSex,
        birthDate: _selectedDob,
        academicYearId: _selectedAcademicYearId!,
        gradeLevel: _selectedGradeLevel!,
        sectionId: _selectedSectionId!,
        trackStrand: _trackStrand,
        is4ps: _is4ps,
      );

      // If user kept the toggle enabled, upload scanned OCR document to new student's folder
      if (_saveOcrDocumentToRecords && _ocrScannedFile != null && mounted) {
        try {
          final docRepo = ref.read(documentRepositoryProvider);
          final reqs = ref.read(documentRequirementsProvider).asData?.value ?? [];
          DocumentRequirementModel? selectedReq;
          if (_selectedOcrRequirementId != null) {
            selectedReq = reqs
                .cast<DocumentRequirementModel?>()
                .firstWhere(
                  (r) => r?.id == _selectedOcrRequirementId,
                  orElse: () => null,
                );
          }
          selectedReq ??= _autoMatchOcrRequirement(
            reqs,
            docType: _ocrScannedDocType,
            gradeLevel: _selectedGradeLevel,
            detectedLevel: _ocrDetectedLevel,
          );

          final docType = selectedReq?.name ?? _ocrScannedDocType ?? 'SF10';
          final reqId = selectedReq?.id;

          await docRepo.uploadDocumentFile(
            studentId: studentId,
            documentType: docType,
            requirementId: reqId,
            filePath: _ocrScannedFile!.path,
          );

          ref.invalidate(documentPageProvider);
          ref.invalidate(studentFoldersProvider);
        } catch (uploadErr) {
          debugPrint('[AddStudentModal] Failed to upload OCR document: $uploadErr');
        }
      }

      if (!mounted) return;
      ref.invalidate(studentPageProvider);
      if (mounted) setState(() => _isLoading = false);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      final msg = raw.startsWith('Exception: ') ? raw.substring(11) : raw;
      setState(() {
        _isLoading = false;
        _errorMessage = msg;
      });
    }
  }

  // ----------------------------------------------------------------
  // STEPS UI
  // ----------------------------------------------------------------
  Widget _buildOcrStep() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Widget content = _isLoading
        ? Padding(
            key: const ValueKey('ocr-scanning'),
            padding: const EdgeInsets.symmetric(vertical: AppSizes.p12),
            child: OcrScanningAnimation(
              title: 'Scanning Student Document',
              subtitle:
                  'Automatically extracting student profile information',
              fileName: _ocrScannedFile != null ? _scannedFileName : null,
            ),
          )
        : Column(
            key: const ValueKey('ocr-dropzone'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
        if (_errorMessage != null) ...[
          ErrorBanner(message: _errorMessage!),
          const SizedBox(height: AppSizes.p12),
        ],
        _OcrDropzone(
          allowedExtensions: const ['pdf', 'jpg', 'png', 'jpeg', 'xlsx', 'xls', 'csv'],
          onFileSelected: _handleOcrScan,
          onError: (err) => setState(() => _errorMessage = err),
        ),
        const SizedBox(height: 14),

        // Divider with "OR"
        Row(
          children: [
            Expanded(
              child: Divider(
                color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                thickness: 1,
                height: 1,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'OR',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  color: isDark ? AppColors.darkTextMuted : Colors.grey.shade500,
                ),
              ),
            ),
            Expanded(
              child: Divider(
                color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
                thickness: 1,
                height: 1,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Compact Bulk Add Students card
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkSurfaceCard : Colors.white,
            borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
            border: Border.all(
              color: isDark
                  ? AppColors.darkBorder
                  : AppColors.primaryGreen.withValues(alpha: 0.25),
              width: 1,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.primaryGreen.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.group_add_outlined,
                      size: 20,
                      color: AppColors.primaryGreen,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Bulk Add Students',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: isDark
                                ? AppColors.darkTextPrimary
                                : AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Import multiple students via CSV or DepEd masterlist',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: ElevatedButton.icon(
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => const BulkOcrImportDialog(
                                initialInputTab: 1, // Open directly on CSV tab
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.paste_rounded, size: 15),
                        label: const Text(
                          'Paste CSV',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primaryGreen,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppSizes.radiusMedium),
                          ),
                          elevation: 0,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => const BulkOcrImportDialog(
                                initialInputTab: 0, // Open file batch import
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.file_upload_outlined, size: 15),
                        label: const Text(
                          'Bulk Files',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor:
                              isDark ? Colors.white : AppColors.primaryGreen,
                          side: BorderSide(
                            color: AppColors.primaryGreen.withValues(alpha: 0.55),
                            width: 1,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppSizes.radiusMedium),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      switchInCurve: Curves.easeInOut,
      switchOutCurve: Curves.easeInOut,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.98, end: 1.0).animate(animation),
          child: child,
        ),
      ),
      child: content,
    );
  }

  Widget _buildStudentDetailsStep() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (ctx, c) {
        final wide = c.maxWidth > 480;
        return Form(
          key: _studentFormKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_ocrScannedFile != null) ...[
                Builder(
                  builder: (bannerCtx) {
                    final canSplit = isInsideAdaptiveSideSheet(bannerCtx) &&
                        MediaQuery.sizeOf(bannerCtx).width >= 960;
                    final isSplitPreviewVisible = canSplit && _showOcrPreview;

                    void resetScan() => setState(() {
                          _errorMessage = null;
                          _ocrScannedFile = null;
                          _ocrScannedDocType = null;
                          _ocrDetectedLevel = null;
                          _selectedOcrRequirementId = null;
                          _ocrRequirementUserOverridden = false;
                          _saveOcrDocumentToRecords = true;
                          _lrnController.clear();
                          _firstNameController.clear();
                          _middleNameController.clear();
                          _lastNameController.clear();
                          _extController.clear();
                          _trackStrand = null;
                          _trackStrandController.clear();
                          _currentStep = 0;
                        });

                    if (isSplitPreviewVisible) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.primaryGreen
                              .withValues(alpha: isDark ? 0.14 : 0.07),
                          border: Border.all(
                            color: AppColors.primaryGreen
                                .withValues(alpha: isDark ? 0.35 : 0.25),
                          ),
                          borderRadius:
                              BorderRadius.circular(AppSizes.radiusMedium),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.check_circle_rounded,
                              color: AppColors.primaryGreen,
                              size: 16,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'OCR auto-filled — verify fields against scan',
                                style: TextStyle(
                                  color: isDark
                                      ? AppColors.darkTextPrimary
                                      : AppColors.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: resetScan,
                              icon: const Icon(
                                Icons.refresh_rounded,
                                size: 14,
                                color: AppColors.primaryGreen,
                              ),
                              label: const Text(
                                'Scan Another',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.primaryGreen,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return Container(
                      padding: const EdgeInsets.all(AppSizes.p12),
                      decoration: BoxDecoration(
                        color: AppColors.info.withValues(alpha: 0.08),
                        border: Border.all(
                            color: AppColors.info.withValues(alpha: 0.3)),
                        borderRadius:
                            BorderRadius.circular(AppSizes.radiusMedium),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.check_circle_outline,
                              color: AppColors.info, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'OCR auto-filled from your document. Review and verify fields before proceeding.',
                                  style: TextStyle(
                                    color: isDark
                                        ? AppColors.darkTextPrimary
                                        : AppColors.textPrimary,
                                    fontSize: 12.5,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 4),
                                      ),
                                      onPressed: () {
                                        if (canSplit) {
                                          setState(
                                              () => _showOcrPreview = true);
                                        } else if (_ocrScannedFile != null) {
                                          showDocumentPreview(
                                            context: context,
                                            localFile: _ocrScannedFile!,
                                            localFileName: _scannedFileName,
                                          );
                                        }
                                      },
                                      icon: const Icon(
                                          Icons.visibility_outlined,
                                          size: 14),
                                      label: Text(
                                        canSplit
                                            ? 'Show Scan'
                                            : 'Preview Document',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 4),
                                      ),
                                      onPressed: resetScan,
                                      icon: const Icon(Icons.refresh,
                                          size: 14,
                                          color: AppColors.primaryGreen),
                                      label: const Text('Scan Another',
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: AppColors.primaryGreen)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: AppSizes.p12),
              ],
              const SectionLabel(label: 'LEARNER REFERENCE INFORMATION'),
              const SizedBox(height: AppSizes.p8),
              AppTextField(
                controller: _lrnController,
                label: 'LRN (Learner Reference Number)',
                isRequired: true,
                hintText: '12-digit number',
                prefixIcon: Icons.pin_outlined,
                keyboardType: TextInputType.number,
                maxLength: 12,
                counterText: '',
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                validator: _validateLRN,
              ),
              const SizedBox(height: AppSizes.p16),
              const SectionLabel(label: 'NAME'),
              const SizedBox(height: AppSizes.p8),
              Builder(
                builder: (_) {
                  final firstNameField = AppTextField(
                    controller: _firstNameController,
                    label: 'First Name',
                    isRequired: true,
                    hintText: 'Enter first name',
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [
                      UpperCaseWordsFormatter(),
                      FilteringTextInputFormatter.deny(RegExp(r'[0-9]')),
                    ],
                    validator: (v) => _validateRequired(v, 'First name'),
                  );
                  final middleNameField = AppTextField(
                    controller: _middleNameController,
                    label: 'Middle Name (Optional)',
                    hintText: 'Enter middle name',
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [
                      UpperCaseWordsFormatter(),
                      FilteringTextInputFormatter.deny(RegExp(r'[0-9]')),
                    ],
                  );
                  final lastNameField = AppTextField(
                    controller: _lastNameController,
                    label: 'Last Name',
                    isRequired: true,
                    hintText: 'Enter last name',
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [
                      UpperCaseWordsFormatter(),
                      FilteringTextInputFormatter.deny(RegExp(r'[0-9]')),
                    ],
                    validator: (v) => _validateRequired(v, 'Last name'),
                  );
                  final suffixField = _AppExtensionNameField(
                    controller: _extController,
                    suggestions: _extSuggestions,
                  );

                  if (wide) {
                    return Column(
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: firstNameField),
                            const SizedBox(width: AppSizes.p12),
                            Expanded(child: middleNameField),
                          ],
                        ),
                        const SizedBox(height: AppSizes.p12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: lastNameField),
                            const SizedBox(width: AppSizes.p12),
                            Expanded(child: suffixField),
                          ],
                        ),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      firstNameField,
                      const SizedBox(height: AppSizes.p12),
                      middleNameField,
                      const SizedBox(height: AppSizes.p12),
                      lastNameField,
                      const SizedBox(height: AppSizes.p12),
                      suffixField,
                    ],
                  );
                },
              ),
              const SizedBox(height: AppSizes.p16),
              const SectionLabel(label: 'PERSONAL INFORMATION'),
              const SizedBox(height: AppSizes.p8),
              _buildLabeledField(
                context,
                label: 'Sex',
                isRequired: true,
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('sex_dropdown'),
                  initialValue: _selectedSex,
                  validator: (v) => v == null ? 'Please select sex.' : null,
                  isExpanded: true,
                  dropdownColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: isDark
                        ? AppColors.darkTextPrimary
                        : AppColors.textPrimary,
                  ),
                  decoration: buildAppInputDecoration(
                    context,
                    hintText: 'Select sex',
                    prefixIcon: Icon(
                      Icons.wc,
                      size: 18,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.textSecondary,
                    ),
                  ),
                  items: ['Male', 'Female']
                      .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _selectedSex = v);
                    }
                  },
                ),
              ),
              const SizedBox(height: AppSizes.p12),
              _AppDobPicker(
                initialDate: _selectedDob,
                onChanged: (val) {
                  setState(() => _selectedDob = val);
                },
              ),
              const SizedBox(height: AppSizes.p16),
              const SectionLabel(label: 'GOVERNMENT AID STATUS'),
              const SizedBox(height: AppSizes.p8),
              Container(
                decoration: BoxDecoration(
                  color: _is4ps
                      ? AppColors.fourPs.withValues(alpha: 0.06)
                      : (isDark ? AppColors.darkSurfaceCard : Colors.grey.shade50),
                  borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
                  border: Border.all(
                    color: _is4ps
                        ? AppColors.fourPs.withValues(alpha: 0.3)
                        : (isDark ? AppColors.darkBorder : Colors.grey.shade200),
                  ),
                ),
                child: SwitchListTile(
                  value: _is4ps,
                  onChanged: (val) {
                    setState(() => _is4ps = val);
                  },
                  activeThumbColor: AppColors.fourPs,
                  title: const Text('4Ps Beneficiary',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  subtitle: Text(
                    _is4ps
                        ? 'Student is a 4Ps (Pantawid Pamilyang Pilipino Program) beneficiary'
                        : 'Student is NOT a 4Ps beneficiary',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSizes.p16),
              if (_errorMessage != null) ...[
                ErrorBanner(message: _errorMessage!),
                const SizedBox(height: AppSizes.p16),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildEnrollmentStep(
    AsyncValue<List<AcademicYearModel>> yearsAsync,
    AsyncValue<List<GradeLevelModel>> gradeLevelsAsync,
    AsyncValue<List<SectionModel>> sectionsAsync,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (yearsAsync.isLoading ||
        gradeLevelsAsync.isLoading ||
        sectionsAsync.isLoading) {
      return const Padding(
        padding: EdgeInsets.all(AppSizes.p32),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (yearsAsync.hasError) {
      return ErrorBanner(
        message: 'Error loading academic years: ${yearsAsync.error}',
      );
    }
    if (gradeLevelsAsync.hasError) {
      return ErrorBanner(
        message: 'Error loading grade levels: ${gradeLevelsAsync.error}',
      );
    }
    if (sectionsAsync.hasError) {
      return ErrorBanner(
        message: 'Error loading sections: ${sectionsAsync.error}',
      );
    }

    final seenYearIds = <int>{};
    final years = (yearsAsync.value ?? [])
        .where((y) => seenYearIds.add(y.id))
        .toList();
    final seenGradeLevels = <int>{};
    final allGrades = List<GradeLevelModel>.from(gradeLevelsAsync.value ?? [])
        .where((g) => seenGradeLevels.add(g.level))
        .toList()
      ..sort((a, b) => a.level.compareTo(b.level));
    final seenSectionIds = <int>{};
    final allSections = (sectionsAsync.value ?? [])
        .where((s) => seenSectionIds.add(s.id))
        .toList();

    // 1. Determine active/effective Academic Year
    final activeYears =
        years.where((y) => y.status.toLowerCase() == 'active').toList();
    final defaultYearId = (activeYears.isNotEmpty
        ? activeYears.last
        : (years.isNotEmpty ? years.last : null))?.id;

    final effectiveYearId = _selectedAcademicYearId != null &&
            years.any((y) => y.id == _selectedAcademicYearId)
        ? _selectedAcademicYearId
        : defaultYearId;

    if (_selectedAcademicYearId != effectiveYearId && effectiveYearId != null) {
      _selectedAcademicYearId = effectiveYearId;
    }

    // 2. Determine available Grade Levels for the selected Academic Year based on sections in DB
    final sectionsInYear = effectiveYearId != null
        ? allSections.where((s) => s.academicYearId == effectiveYearId).toList()
        : <SectionModel>[];

    List<GradeLevelModel> availableGrades;
    if (sectionsInYear.isNotEmpty) {
      final gradesInYear = sectionsInYear.map((s) => s.gradeLevel).toSet();
      availableGrades =
          allGrades.where((g) => gradesInYear.contains(g.level)).toList();
      if (availableGrades.isEmpty) {
        availableGrades = allGrades;
      }
    } else {
      availableGrades = allGrades;
    }

    // 3. Determine effective Grade Level
    int? effectiveGradeLevel;
    if (_selectedGradeLevel != null &&
        availableGrades.any((g) => g.level == _selectedGradeLevel)) {
      effectiveGradeLevel = _selectedGradeLevel;
    } else {
      effectiveGradeLevel = availableGrades.any((g) => g.level == 7)
          ? 7
          : (availableGrades.isNotEmpty ? availableGrades.first.level : null);
      _selectedGradeLevel = effectiveGradeLevel;
    }

    // 4. Determine available Sections for (effectiveYearId, effectiveGradeLevel)
    final filteredSections =
        (effectiveYearId != null && effectiveGradeLevel != null)
            ? allSections
                .where((sec) =>
                    sec.academicYearId == effectiveYearId &&
                    sec.gradeLevel == effectiveGradeLevel)
                .toList()
            : <SectionModel>[];
    filteredSections.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );

    // 5. Determine effective Section
    int? effectiveSectionId;
    if (_selectedSectionId != null &&
        filteredSections.any((s) => s.id == _selectedSectionId)) {
      effectiveSectionId = _selectedSectionId;
    } else {
      effectiveSectionId = null;
      _selectedSectionId = null;
    }

    return Form(
      key: _enrollmentFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionLabel(label: 'ENROLLMENT DETAILS'),
          const SizedBox(height: AppSizes.p12),

          // Academic Year
          _buildLabeledField(
            context,
            label: 'Academic Year',
            isRequired: true,
            child: DropdownButtonFormField<int>(
              key: ValueKey('academic_year_dropdown_$effectiveYearId'),
              initialValue: effectiveYearId,
              isExpanded: true,
              dropdownColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? AppColors.darkTextPrimary
                    : AppColors.textPrimary,
              ),
              decoration: buildAppInputDecoration(
                context,
                hintText: 'Select academic year',
                prefixIcon: Icon(
                  Icons.calendar_today,
                  size: 18,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
              ),
              items: years
                  .map((y) => DropdownMenuItem<int>(
                      value: y.id, child: Text(y.yearRange)))
                  .toList(),
              onChanged: (val) {
                ref.invalidate(academicYearsListProvider);
                ref.invalidate(sectionsListProvider);
                ref.invalidate(gradeLevelsListProvider);
                setState(() {
                  _selectedAcademicYearId = val;
                  // Realtime refresh available grade levels for the new academic year
                  final yearSecs = val != null
                      ? allSections.where((s) => s.academicYearId == val).toList()
                      : <SectionModel>[];
                  final validGrades = yearSecs.isNotEmpty
                      ? allGrades
                          .where((g) => yearSecs.any((s) => s.gradeLevel == g.level))
                          .toList()
                      : allGrades;
                  if (!validGrades.any((g) => g.level == _selectedGradeLevel)) {
                    _selectedGradeLevel = validGrades.any((g) => g.level == 7)
                        ? 7
                        : (validGrades.isNotEmpty ? validGrades.first.level : null);
                  }
                  _selectedSectionId = null;
                  if (_selectedGradeLevel != null && _selectedGradeLevel! < 11) {
                    _trackStrand = null;
                    _trackStrandController.clear();
                  }
                  _errorMessage = null;
                });
              },
              validator: (v) => (v == null && effectiveYearId == null)
                  ? 'Academic year is required.'
                  : null,
            ),
          ),
          const SizedBox(height: AppSizes.p12),

          // Grade Level
          _buildLabeledField(
            context,
            label: 'Grade Level',
            isRequired: true,
            child: DropdownButtonFormField<int>(
              key: ValueKey('grade_level_dropdown_${effectiveYearId}_$effectiveGradeLevel'),
              initialValue: effectiveGradeLevel,
              isExpanded: true,
              dropdownColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? AppColors.darkTextPrimary
                    : AppColors.textPrimary,
              ),
              decoration: buildAppInputDecoration(
                context,
                hintText: 'Select grade level',
                prefixIcon: Icon(
                  Icons.grade,
                  size: 18,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
              ),
              items: availableGrades
                  .map((g) => DropdownMenuItem<int>(
                      value: g.level, child: Text(g.name)))
                  .toList(),
              onChanged: (val) => setState(() {
                _selectedGradeLevel = val;
                _selectedSectionId = null;
                if (val != null && val < 11) {
                  _trackStrand = null;
                  _trackStrandController.clear();
                }
                _errorMessage = null;
              }),
              validator: (v) => (v == null && effectiveGradeLevel == null)
                  ? 'Grade level is required.'
                  : null,
            ),
          ),
          const SizedBox(height: AppSizes.p12),

          // Section
          _buildLabeledField(
            context,
            label: 'Section',
            isRequired: true,
            child: DropdownButtonFormField<int>(
              key: ValueKey(
                  'section_dropdown_${effectiveYearId}_$effectiveGradeLevel'),
              initialValue: effectiveSectionId,
              isExpanded: true,
              dropdownColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? AppColors.darkTextPrimary
                    : AppColors.textPrimary,
              ),
              decoration: buildAppInputDecoration(
                context,
                hintText: filteredSections.isEmpty
                    ? 'No sections available'
                    : 'Select section',
                enabled: filteredSections.isNotEmpty,
                prefixIcon: Icon(
                  Icons.segment,
                  size: 18,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
              ),
              items: filteredSections
                  .map((s) => DropdownMenuItem<int>(
                      value: s.id, child: Text(s.name)))
                  .toList(),
              onChanged: filteredSections.isEmpty
                  ? null
                  : (val) => setState(() {
                      _selectedSectionId = val;
                      _errorMessage = null;
                    }),
              validator: (v) {
                if (v == null && effectiveSectionId == null) {
                  return 'Please select a valid section.';
                }
                return null;
              },
            ),
          ),

          if (effectiveGradeLevel != null && effectiveGradeLevel >= 11) ...[
            const SizedBox(height: AppSizes.p12),
            AppTextField(
              key: ValueKey('track_strand_input_$effectiveGradeLevel'),
              controller: _trackStrandController,
              label: 'Track & Strand (for SHS)',
              hintText: 'e.g. Academic - STEM',
              prefixIcon: Icons.school_outlined,
              showClearButton: true,
              onChanged: (val) =>
                  _trackStrand = val.trim().isEmpty ? null : val.trim(),
            ),
          ],
          if (_ocrScannedFile != null) ...[
            const SizedBox(height: AppSizes.p20),
            Builder(
              builder: (ctx) {
                final reqsAsync = ref.watch(documentRequirementsProvider);
                final allReqs = (reqsAsync.asData?.value ?? [])
                    .where((r) => r.isEnabled)
                    .toList();

                // Auto-pick matching database requirement if not manually overridden
                final autoMatch = _autoMatchOcrRequirement(
                  allReqs,
                  docType: _ocrScannedDocType,
                  gradeLevel: _selectedGradeLevel,
                  detectedLevel: _ocrDetectedLevel,
                );
                int? effectiveReqId = _ocrRequirementUserOverridden
                    ? _selectedOcrRequirementId
                    : (autoMatch?.id ?? _selectedOcrRequirementId);
                if (effectiveReqId != null &&
                    !allReqs.any((r) => r.id == effectiveReqId)) {
                  effectiveReqId = autoMatch?.id;
                }
                if (!_ocrRequirementUserOverridden &&
                    effectiveReqId != _selectedOcrRequirementId) {
                  _selectedOcrRequirementId = effectiveReqId;
                }

                final selectedReq = effectiveReqId == null
                    ? null
                    : allReqs
                        .cast<DocumentRequirementModel?>()
                        .firstWhere(
                          (r) => r?.id == effectiveReqId,
                          orElse: () => null,
                        );
                final displayType =
                    selectedReq?.name ?? _ocrScannedDocType ?? 'Document';

                return Container(
                  decoration: BoxDecoration(
                    color: _saveOcrDocumentToRecords
                        ? AppColors.primaryGreen
                            .withValues(alpha: isDark ? 0.12 : 0.06)
                        : (isDark
                            ? AppColors.darkSurfaceCard
                            : Colors.grey.shade50),
                    borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
                    border: Border.all(
                      color: _saveOcrDocumentToRecords
                          ? AppColors.primaryGreen.withValues(alpha: 0.35)
                          : (isDark
                              ? AppColors.darkBorder
                              : Colors.grey.shade300),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        value: _saveOcrDocumentToRecords,
                        activeThumbColor: AppColors.primaryGreen,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 4,
                        ),
                        title: Row(
                          children: [
                            Icon(
                              Icons.cloud_upload_outlined,
                              size: 20,
                              color: _saveOcrDocumentToRecords
                                  ? AppColors.primaryGreen
                                  : (isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.textSecondary),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Save scanned file as student document',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: isDark
                                      ? AppColors.darkTextPrimary
                                      : AppColors.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4, left: 28),
                          child: Text(
                            'Archives "${_ocrScannedFile!.path.split(RegExp(r'[/\\]')).last}" as $displayType in the student\'s folder.',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark
                                  ? AppColors.darkTextSecondary
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                        onChanged: (val) =>
                            setState(() => _saveOcrDocumentToRecords = val),
                      ),
                      if (_saveOcrDocumentToRecords && allReqs.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                          child: _buildLabeledField(
                            context,
                            label: 'Document Requirement Type',
                            child: DropdownButtonFormField<int>(
                              key: ValueKey('ocr_req_dropdown_$effectiveReqId'),
                              initialValue: effectiveReqId,
                              isExpanded: true,
                              decoration: buildAppInputDecoration(
                                context,
                                hintText: 'Select document requirement',
                                prefixIcon: const Icon(
                                  Icons.description_outlined,
                                  size: 18,
                                ),
                              ),
                              items: allReqs.map((r) {
                                final label = r.category.isNotEmpty
                                    ? '${r.name} (${r.category})'
                                    : r.name;
                                return DropdownMenuItem<int>(
                                  value: r.id,
                                  child: Text(
                                    label,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                );
                              }).toList(),
                              onChanged: (val) {
                                setState(() {
                                  _selectedOcrRequirementId = val;
                                  _ocrRequirementUserOverridden = true;
                                });
                              },
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
          if (_errorMessage != null) ...[
            const SizedBox(height: AppSizes.p16),
            ErrorBanner(message: _errorMessage!),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final yearsAsync = ref.watch(academicYearsListProvider);
    final gradeLevelsAsync = ref.watch(gradeLevelsListProvider);
    final sectionsAsync = ref.watch(sectionsListProvider);

    final isLastStep = _currentStep == 2;
    final isOcrStep = _currentStep == 0;

    final screenWidth = MediaQuery.sizeOf(context).width;
    final insideSideSheet = isInsideAdaptiveSideSheet(context);
    final canShowSideBySide =
        insideSideSheet &&
        screenWidth >= 960 &&
        _ocrScannedFile != null &&
        _currentStep > 0;
    final isShowingSplitPreview = canShowSideBySide && _showOcrPreview;

    if (insideSideSheet) {
      final double? targetSheetWidth = isShowingSplitPreview
          ? (screenWidth - 72.0).clamp(920.0, 1220.0)
          : null;
      _syncSideSheetWidth(targetSheetWidth);
    }

    final isWindows = Platform.isWindows;
    final double horizontalPadding = (!widget.isDialog && isWindows && screenWidth > 600)
        ? (screenWidth > 1500
            ? 320.0
            : (screenWidth > 1200
                ? 240.0
                : (screenWidth > 900
                    ? 160.0
                    : 80.0)))
        : 20.0;

    Widget stepContent;
    switch (_currentStep) {
      case 0:
        stepContent = _buildOcrStep();
      case 1:
        stepContent = _buildStudentDetailsStep();
      case 2:
        stepContent = _buildEnrollmentStep(yearsAsync, gradeLevelsAsync, sectionsAsync);
      default:
        stepContent = _buildOcrStep();
    }

    void handlePrimaryNextOrSave() {
      if (_currentStep == 1) {
        final isValid = _studentFormKey.currentState?.validate() ?? false;
        if (!isValid) {
          setState(() {
            _errorMessage =
                'Please complete all required fields in red before proceeding to Enrollment.';
          });
          return;
        }
        ref.invalidate(academicYearsListProvider);
        ref.invalidate(gradeLevelsListProvider);
        ref.invalidate(sectionsListProvider);
      }
      if (isLastStep) {
        _handleSave();
      } else {
        setState(() {
          _errorMessage = null;
          _currentStep += 1;
        });
      }
    }

    final Widget formScaffold = Scaffold(
      backgroundColor: isDark ? AppColors.darkPageBackground : const Color(0xFFF8F9FA),
      appBar: AppBar(
        backgroundColor: AppColors.primaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        automaticallyImplyLeading: false,
        title: const Text(
          'Add New Student',
          style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        actions: [
          if (canShowSideBySide && !_showOcrPreview)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: TextButton.icon(
                onPressed: () => setState(() => _showOcrPreview = true),
                icon: const Icon(
                  Icons.chrome_reader_mode_outlined,
                  size: 16,
                  color: Colors.white,
                ),
                label: const Text(
                  'Show Scan',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: TextButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.16),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
          IconButton(
            onPressed: _confirmClose,
            icon: const Icon(Icons.close),
            tooltip: 'Close',
          ),
        ],
      ),
      body: GestureDetector(
        onTap: () {
          FocusManager.instance.primaryFocus?.unfocus();
        },
        behavior: HitTestBehavior.translucent,
        child: SafeArea(
          child: Column(
            children: [
              _LabeledStepper(currentStep: _currentStep),
              if (_isLoading && _currentStep != 0)
                const LinearProgressIndicator(
                  color: AppColors.primaryGreen,
                  backgroundColor: Color(0xFFE0E0E0),
                  minHeight: 3,
                ),
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPadding,
                    vertical: isOcrStep ? 16 : 20,
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 280),
                    switchInCurve: Curves.easeInOut,
                    switchOutCurve: Curves.easeInOut,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0.03, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                    child: KeyedSubtree(
                      key: ValueKey('add-student-step-$_currentStep'),
                      child: stepContent,
                    ),
                  ),
                ),
              ),
              Builder(
                builder: (ctx) {
                  final isKeyboardOpen = MediaQuery.of(ctx).viewInsets.bottom > 50;
                  if (isKeyboardOpen) return const SizedBox.shrink();
                  if (isOcrStep && _isLoading) return const SizedBox.shrink();
                  final isDark = Theme.of(ctx).brightness == Brightness.dark;
                  final subtleBorder = isDark
                      ? AppColors.darkBorder
                      : Colors.grey.shade300;
                  final backFg = isDark
                      ? AppColors.darkTextPrimary
                      : AppColors.textPrimary;

                  return Container(
                    width: double.infinity,
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPadding,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkSurfaceCard : Colors.white,
                      border: Border(
                        top: BorderSide(
                          color: isDark
                              ? AppColors.darkBorder
                              : Colors.grey.shade200,
                          width: 1,
                        ),
                      ),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isSmallScreen = constraints.maxWidth < 400;

                        if (isOcrStep) {
                          final manualAccent = isDark
                              ? const Color(0xFF4ADE80)
                              : AppColors.primaryGreen;
                          return Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              TextButton(
                                onPressed: _confirmClose,
                                style: TextButton.styleFrom(
                                  foregroundColor: isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.textSecondary,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppSizes.radiusMedium,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  'Cancel',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              OutlinedButton(
                                onPressed: () => setState(() {
                                  _errorMessage = null;
                                  _currentStep = 1;
                                }),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: manualAccent,
                                  backgroundColor: AppColors.primaryGreen
                                      .withValues(alpha: isDark ? 0.14 : 0.06),
                                  side: BorderSide(
                                    color: AppColors.primaryGreen
                                        .withValues(alpha: isDark ? 0.45 : 0.35),
                                    width: 1,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppSizes.radiusMedium,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Enter Manually',
                                      style: TextStyle(
                                        color: manualAccent,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(
                                      Icons.arrow_forward_rounded,
                                      size: 16,
                                      color: manualAccent,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        }

                        if (isSmallScreen) {
                          return Row(
                            children: [
                              Expanded(
                                child: SizedBox(
                                  height: 44,
                                  child: OutlinedButton.icon(
                                    onPressed: () => setState(() {
                                      _errorMessage = null;
                                      _currentStep -= 1;
                                    }),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: backFg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                      ),
                                      side: BorderSide(color: subtleBorder),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppSizes.radiusMedium,
                                        ),
                                      ),
                                    ),
                                    icon: Icon(
                                      Icons.arrow_back_rounded,
                                      size: 16,
                                      color: backFg,
                                    ),
                                    label: Text(
                                      'Back',
                                      style: TextStyle(
                                        color: backFg,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: SizedBox(
                                  height: 44,
                                  child: ElevatedButton(
                                    onPressed: handlePrimaryNextOrSave,
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.primaryGreen,
                                      foregroundColor: Colors.white,
                                      padding: EdgeInsets.zero,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppSizes.radiusMedium,
                                        ),
                                      ),
                                      elevation: 0,
                                    ),
                                    child: _isLoading && isLastStep
                                        ? const AppButtonLoader(
                                            color: Colors.white,
                                            size: 18,
                                            strokeWidth: 2,
                                          )
                                        : Text(
                                            isLastStep ? 'Add Student' : 'Next',
                                            style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        }

                        return Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => setState(() {
                                _errorMessage = null;
                                _currentStep -= 1;
                              }),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: backFg,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                minimumSize: const Size(96, 42),
                                side: BorderSide(color: subtleBorder),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppSizes.radiusMedium,
                                  ),
                                ),
                              ),
                              icon: Icon(
                                Icons.arrow_back_rounded,
                                size: 16,
                                color: backFg,
                              ),
                              label: Text(
                                'Back',
                                style: TextStyle(
                                  color: backFg,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            ElevatedButton(
                              onPressed: handlePrimaryNextOrSave,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.primaryGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 10,
                                ),
                                minimumSize: const Size(116, 42),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppSizes.radiusMedium,
                                  ),
                                ),
                                elevation: 0,
                              ),
                              child: _isLoading && isLastStep
                                  ? const AppButtonLoader(
                                      color: Colors.white,
                                      size: 18,
                                      strokeWidth: 2,
                                    )
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          isLastStep ? 'Add Student' : 'Next',
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        if (!isLastStep) ...[
                                          const SizedBox(width: 6),
                                          const Icon(
                                            Icons.arrow_forward_rounded,
                                            size: 16,
                                          ),
                                        ],
                                      ],
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );

    final Widget content = isShowingSplitPreview
        ? Row(
            children: [
              Expanded(
                child: DocumentPreviewPane(
                  localFile: _ocrScannedFile!,
                  localFileName: _scannedFileName,
                  subtitle: _ocrScannedDocType != null
                      ? 'Scanned $_ocrScannedDocType Document'
                      : 'Scanned Document',
                  onClose: () => setState(() => _showOcrPreview = false),
                  onExpandFullscreen: () => showDocumentPreview(
                    context: context,
                    localFile: _ocrScannedFile!,
                    localFileName: _scannedFileName,
                  ),
                ),
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
              ),
              SizedBox(
                width: 480,
                child: formScaffold,
              ),
            ],
          )
        : formScaffold;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        _handleBackPress();
      },
      child: content,
    );
  }
}

// ================================================================
// LABELED FIELD HELPER (Matches AppTextField above-field label)
// ================================================================
Widget _buildLabeledField(
  BuildContext context, {
  required String label,
  bool isRequired = false,
  required Widget child,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final labelColor = isDark
      ? AppColors.darkTextSecondary
      : AppColors.textSecondary;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: labelColor,
              ),
            ),
            if (isRequired)
              const Text(
                ' *',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.error,
                ),
              ),
          ],
        ),
      ),
      child,
    ],
  );
}

// ================================================================
// EXTENSION / SUFFIX FIELD (AppTextField-styled Autocomplete)
// ================================================================
class _AppExtensionNameField extends StatefulWidget {
  final TextEditingController controller;
  final List<String> suggestions;

  const _AppExtensionNameField({
    required this.controller,
    required this.suggestions,
  });

  @override
  State<_AppExtensionNameField> createState() => _AppExtensionNameFieldState();
}

class _AppExtensionNameFieldState extends State<_AppExtensionNameField> {
  TextEditingController? _fieldController;

  void _onFieldControllerChanged() {
    if (_fieldController == null) return;
    final upper = _fieldController!.text.toUpperCase();
    if (widget.controller.text != upper) {
      widget.controller.text = upper;
      widget.controller.selection = TextSelection.fromPosition(
        TextPosition(offset: upper.length),
      );
    }
  }

  @override
  void dispose() {
    _fieldController?.removeListener(_onFieldControllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textPrimary = isDark
        ? AppColors.darkTextPrimary
        : AppColors.textPrimary;

    return _buildLabeledField(
      context,
      label: 'Suffix (Optional)',
      child: Autocomplete<String>(
        initialValue: TextEditingValue(text: widget.controller.text),
        optionsBuilder: (textEditingValue) {
          final query = textEditingValue.text.trim().toUpperCase();
          if (query.isEmpty) return widget.suggestions;
          return widget.suggestions
              .where((s) => s.toUpperCase().startsWith(query));
        },
        fieldViewBuilder: (ctx, fieldController, focusNode, onSubmit) {
          if (_fieldController != fieldController) {
            _fieldController?.removeListener(_onFieldControllerChanged);
            _fieldController = fieldController;
            _fieldController?.addListener(_onFieldControllerChanged);
          }
          return AppTextField(
            controller: fieldController,
            focusNode: focusNode,
            hintText: 'Jr. / III',
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              UpperCaseWordsFormatter(),
              FilteringTextInputFormatter.deny(RegExp(r'[0-9]')),
            ],
            onFieldSubmitted: (_) => onSubmit(),
          );
        },
        onSelected: (selection) {
          if (selection == 'N/A') {
            widget.controller.clear();
            _fieldController?.clear();
          } else {
            final upper = selection.toUpperCase();
            widget.controller.text = upper;
            _fieldController?.text = upper;
          }
        },
        optionsViewBuilder: (ctx, onSelected, options) {
          return Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 4,
              color: isDark ? AppColors.darkSurfaceCard : Colors.white,
              borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200, maxHeight: 200),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: options.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (ctx, index) {
                    final opt = options.elementAt(index);
                    final isNa = opt == 'N/A';
                    return InkWell(
                      onTap: () => onSelected(opt),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: Text(
                          opt,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13.5,
                            color: isNa
                                ? AppColors.textSecondary
                                : textPrimary,
                            fontStyle:
                                isNa ? FontStyle.italic : FontStyle.normal,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ================================================================
// DOB PICKER (AppTextField-styled)
// ================================================================
class _AppDobPicker extends StatefulWidget {
  final DateTime? initialDate;
  final ValueChanged<DateTime?> onChanged;

  const _AppDobPicker({this.initialDate, required this.onChanged});

  @override
  State<_AppDobPicker> createState() => _AppDobPickerState();
}

class _AppDobPickerState extends State<_AppDobPicker> {
  late final TextEditingController _ctrl;
  DateTime? _lastParsedDate;

  static String _fmt(DateTime d) =>
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}-'
      '${d.year}';

  @override
  void initState() {
    super.initState();
    _lastParsedDate = widget.initialDate;
    _ctrl = TextEditingController(
      text: widget.initialDate != null ? _fmt(widget.initialDate!) : '',
    );
    _ctrl.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant _AppDobPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialDate != _lastParsedDate) {
      _lastParsedDate = widget.initialDate;
      final newText = widget.initialDate != null ? _fmt(widget.initialDate!) : '';
      if (_ctrl.text != newText) {
        _ctrl.removeListener(_onTextChanged);
        _ctrl.text = newText;
        _ctrl.addListener(_onTextChanged);
      }
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTextChanged);
    _ctrl.dispose();
    super.dispose();
  }

  void _onTextChanged() => _parseAndNotify();

  String get _rawDigits => _ctrl.text.replaceAll('-', '');

  int _maxDayForMonth(int month, int? year) {
    if (month == 2) {
      if (year != null &&
          (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0))) {
        return 29;
      }
      return 28;
    }
    if ([4, 6, 9, 11].contains(month)) return 30;
    return 31;
  }

  void _parseAndNotify() {
    final raw = _rawDigits;
    DateTime? parsed;
    if (raw.length == 8) {
      final mm = int.tryParse(raw.substring(0, 2));
      final dd = int.tryParse(raw.substring(2, 4));
      final yyyy = int.tryParse(raw.substring(4, 8));
      final now = DateTime.now().year;
      if (mm != null &&
          dd != null &&
          yyyy != null &&
          mm >= 1 &&
          mm <= 12 &&
          dd >= 1 &&
          dd <= _maxDayForMonth(mm, yyyy) &&
          yyyy >= 1900 &&
          yyyy <= now) {
        parsed = DateTime(yyyy, mm, dd);
      }
    }
    _lastParsedDate = parsed;
    widget.onChanged(parsed);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final defaultYear = now.year - 14;
    final initial = _lastParsedDate ?? DateTime(defaultYear, 1, 1);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(1900),
      lastDate: now,
      helpText: 'SELECT BIRTHDATE',
    );
    if (picked != null) {
      final formatted = _fmt(picked);
      _ctrl.text = formatted;
      _lastParsedDate = picked;
      widget.onChanged(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppTextField(
      controller: _ctrl,
      label: 'Date of Birth (Optional)',
      hintText: 'MM-DD-YYYY',
      keyboardType: TextInputType.number,
      inputFormatters: [DobInputFormatter()],
      prefixIcon: Icons.cake_outlined,
      showClearButton: true,
      suffixIcon: IconButton(
        icon: const Icon(
          Icons.calendar_month_rounded,
          size: 18,
          color: AppColors.primaryGreen,
        ),
        tooltip: 'Choose date',
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        onPressed: _pickDate,
      ),
    );
  }
}

// ================================================================
// LABELED 3-STEP STEPPER
// ================================================================
class _LabeledStepper extends StatelessWidget {
  final int currentStep;

  const _LabeledStepper({required this.currentStep});

  static const _labels = [
    'Scan / Import',
    'Student Details',
    'Enrollment',
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedBorder = isDark ? AppColors.darkBorder : Colors.grey.shade300;
    final mutedText = isDark ? AppColors.darkTextMuted : Colors.grey.shade500;
    final activeText =
        isDark ? AppColors.darkTextPrimary : AppColors.textPrimary;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurfaceCard : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: List.generate(_labels.length * 2 - 1, (index) {
          if (index.isOdd) {
            final lineStepIndex = index ~/ 2;
            final isDone = currentStep > lineStepIndex;
            return Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeInOut,
                height: 2,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: isDone ? AppColors.primaryGreen : mutedBorder,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            );
          }

          final stepIdx = index ~/ 2;
          final isCompleted = currentStep > stepIdx;
          final isActive = currentStep == stepIdx;

          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeInOut,
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (isCompleted || isActive)
                      ? AppColors.primaryGreen
                      : Colors.transparent,
                  border: Border.all(
                    color: (isCompleted || isActive)
                        ? AppColors.primaryGreen
                        : mutedBorder,
                    width: 1.5,
                  ),
                ),
                alignment: Alignment.center,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeInOut,
                  switchOutCurve: Curves.easeInOut,
                  transitionBuilder: (child, anim) => ScaleTransition(
                    scale: anim,
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: isCompleted
                      ? const Icon(
                          Icons.check_rounded,
                          key: ValueKey('step-check'),
                          size: 13,
                          color: Colors.white,
                        )
                      : Text(
                          '${stepIdx + 1}',
                          key: ValueKey('step-num-$stepIdx'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: isActive ? Colors.white : mutedText,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 6),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeInOut,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: isActive
                      ? FontWeight.w700
                      : (isCompleted ? FontWeight.w600 : FontWeight.w500),
                  color: isActive
                      ? activeText
                      : (isCompleted ? AppColors.primaryGreen : mutedText),
                ),
                child: Text(_labels[stepIdx]),
              ),
            ],
          );
        }),
      ),
    );
  }
}

// ================================================================
// POLISHED OCR DROPZONE WITH DASHED BORDER & FORMAT CHIPS
// ================================================================
class _OcrDropzone extends StatefulWidget {
  final Function(File file, String fileName, String fileSize) onFileSelected;
  final Function(String error)? onError;
  final List<String> allowedExtensions;

  const _OcrDropzone({
    required this.onFileSelected,
    this.onError,
    required this.allowedExtensions,
  });

  @override
  State<_OcrDropzone> createState() => _OcrDropzoneState();
}

class _OcrDropzoneState extends State<_OcrDropzone> {
  bool _isDragOver = false;
  bool _isHovered = false;
  Timer? _dragResetTimer;

  @override
  void dispose() {
    _dragResetTimer?.cancel();
    super.dispose();
  }

  int _safeFileSize(File file) {
    try {
      if (file.existsSync()) return file.lengthSync();
    } catch (_) {}
    return 0;
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: widget.allowedExtensions,
      );

      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final bytes = _safeFileSize(file);
        final size = (bytes / (1024 * 1024)).toStringAsFixed(2);
        widget.onFileSelected(file, result.files.single.name, '$size MB');
      }
    } catch (e) {
      widget.onError?.call('Failed to pick file: $e');
    }
  }

  Future<void> _takePhoto() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      final scanner = DocumentScanner(
        options: DocumentScannerOptions(
          documentFormats: const {DocumentFormat.jpeg},
          mode: ScannerMode.full,
          isGalleryImport: false,
          pageLimit: 1,
        ),
      );

      final result = await scanner.scanDocument();
      scanner.close();

      final images = result.images;
      if (images != null && images.isNotEmpty) {
        final file = File(images.first);
        final bytes = _safeFileSize(file);
        final size = (bytes / (1024 * 1024)).toStringAsFixed(2);
        final name =
            'Scanned_Doc_${DateTime.now().millisecondsSinceEpoch}.jpg';
        widget.onFileSelected(file, name, '$size MB');
      }
    } catch (e) {
      if (e is PlatformException) {
        final msg = e.message?.toLowerCase() ?? '';
        final code = e.code.toLowerCase();
        final details = e.details?.toString().toLowerCase() ?? '';
        if (msg.contains('cancel') ||
            code.contains('cancel') ||
            details.contains('cancel') ||
            msg.contains('operation cancelled')) {
          return;
        }
      }
      final str = e.toString().toLowerCase();
      if (str.contains('operation cancelled') ||
          str.contains('cancelled') ||
          str.contains('canceled')) {
        return;
      }
      widget.onError?.call('Failed to scan document: $e');
    }
  }

  Widget _formatChip(String label, bool isDark, {bool isMuted = false}) {
    final bg = isMuted
        ? (isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.grey.shade100)
        : AppColors.primaryGreen.withValues(alpha: isDark ? 0.14 : 0.08);
    final border = isMuted
        ? (isDark ? AppColors.darkBorder : Colors.grey.shade300)
        : AppColors.primaryGreen.withValues(alpha: isDark ? 0.35 : 0.25);
    final fg = isMuted
        ? (isDark ? AppColors.darkTextMuted : AppColors.textSecondary)
        : (isDark ? const Color(0xFF6EE7B7) : AppColors.primaryGreen);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          color: fg,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Platform.isAndroid || Platform.isIOS;
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final borderColor = _isDragOver
        ? AppColors.primaryGreen
        : (_isHovered
            ? AppColors.primaryGreen.withValues(alpha: 0.75)
            : AppColors.primaryGreen.withValues(alpha: isDark ? 0.42 : 0.35));

    final bgColor = _isDragOver
        ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.18 : 0.12)
        : (_isHovered
            ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.10 : 0.06)
            : (isDark
                ? AppColors.darkSurfaceCard
                : AppColors.primaryGreen.withValues(alpha: 0.03)));

    Widget dropzoneBody = MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: CustomPaint(
        painter: _DashedBorderPainter(
          color: borderColor,
          strokeWidth: _isDragOver ? 2.2 : (_isHovered ? 1.8 : 1.5),
          radius: AppSizes.radiusLarge,
          dashLength: 6,
          gapLength: 4,
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: double.infinity,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(AppSizes.radiusLarge),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(
                    alpha: _isDragOver ? 0.2 : 0.11,
                  ),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _isDragOver
                      ? Icons.file_download_outlined
                      : Icons.document_scanner_outlined,
                  size: 32,
                  color: AppColors.primaryGreen,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _isDragOver
                    ? 'Drop File Here'
                    : (isWindows
                        ? 'Select Document or Drag & Drop'
                        : 'Select Document Source'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: isDark
                      ? AppColors.darkTextPrimary
                      : AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.auto_awesome,
                    size: 13,
                    color: AppColors.primaryGreen,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'Auto-detects SF9 / SF10 from filename',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: [
                  _formatChip('PDF', isDark),
                  _formatChip('JPG / PNG', isDark),
                  _formatChip('XLSX / CSV', isDark),
                  _formatChip('Max 10MB', isDark, isMuted: true),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (isMobile)
                    SizedBox(
                      width: 144,
                      height: 38,
                      child: ElevatedButton.icon(
                        onPressed: _takePhoto,
                        icon: const Icon(Icons.camera_alt_outlined, size: 17),
                        label: const Text(
                          'Use Camera',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primaryGreen,
                          foregroundColor: Colors.white,
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppSizes.radiusMedium),
                          ),
                          elevation: 0,
                        ),
                      ),
                    ),
                  SizedBox(
                    width: 148,
                    height: 38,
                    child: ElevatedButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.folder_open_rounded, size: 17),
                      label: const Text(
                        'Browse Files',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isMobile
                            ? (isDark ? AppColors.darkSurfaceCard : Colors.white)
                            : AppColors.primaryGreen,
                        foregroundColor: isMobile
                            ? AppColors.primaryGreen
                            : Colors.white,
                        side: isMobile
                            ? const BorderSide(color: AppColors.primaryGreen)
                            : BorderSide.none,
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppSizes.radiusMedium),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (isWindows) {
      dropzoneBody = DropTarget(
        onDragEntered: (details) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = true);
          _dragResetTimer = Timer(const Duration(seconds: 3), () {
            if (mounted && _isDragOver) {
              setState(() => _isDragOver = false);
            }
          });
        },
        onDragExited: (details) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = false);
        },
        onDragDone: (details) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = false);
          try {
            if (details.files.isNotEmpty) {
              final xfile = details.files.first;
              final ext = xfile.path.split('.').last.toLowerCase();
              if (widget.allowedExtensions.contains(ext)) {
                final file = File(xfile.path);
                final bytes = _safeFileSize(file);
                final size = (bytes / (1024 * 1024)).toStringAsFixed(2);
                widget.onFileSelected(file, xfile.name, '$size MB');
              } else {
                widget.onError?.call(
                  'Unsupported file format: .$ext. Allowed: ${widget.allowedExtensions.join(', ')}',
                );
              }
            }
          } catch (e) {
            widget.onError?.call('Failed to read dropped file: $e');
          }
        },
        child: dropzoneBody,
      );
    }

    return dropzoneBody;
  }
}

class _DashedBorderPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double radius;
  final double dashLength;
  final double gapLength;

  const _DashedBorderPainter({
    required this.color,
    required this.strokeWidth,
    required this.radius,
    required this.dashLength,
    required this.gapLength,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);

    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double next = (distance + dashLength).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLength + gapLength;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.radius != radius ||
        oldDelegate.dashLength != dashLength ||
        oldDelegate.gapLength != gapLength;
  }
}
