import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_sizes.dart';
import '../../../../core/network/api_constants.dart';
import '../../../providers/document_provider.dart';
import '../../../providers/student_provider.dart';
import '../../../providers/system_settings_provider.dart';
import '../../../shared/inputs/app_text_field.dart';
import '../../../shared/buttons/primary_button.dart';
import '../../../shared/dialogs/error_dialog.dart';
import '../../../../domain/entities/student_model.dart';
import '../../../../domain/entities/document_requirement_model.dart';
import '../../../../domain/entities/template_model.dart';
import '../../../../core/utils/download_service.dart';
import '../../../shared/dialogs/success_dialog.dart';
import '../../../providers/template_provider.dart';
import '../../templates/templates_screen.dart';
// Native dialog implementation replacing wolt_modal_sheet
import '../../../shared/widgets/adaptive_side_sheet.dart';
import 'upload_modal_header.dart';

// ────────────────────────────────────────────────────────────
// Upload status enum
// ────────────────────────────────────────────────────────────
enum UploadStatus { pending, uploading, done, error }

enum ScannedSaveFormat { pdf, image }

// ────────────────────────────────────────────────────────────
// Per-file upload entry model
// ────────────────────────────────────────────────────────────
class _UploadEntry {
  final File file;
  final String fileName;
  final String fileSize;
  int? selectedRequirementId;
  String? selectedDocumentType;
  double progress = 0.0; // 0.0 – 1.0
  UploadStatus status = UploadStatus.pending;
  String? errorMessage;

  // Hybrid document identification state
  bool isIdentifying = false;
  bool hasIdentified = false;
  bool userOverridden = false;
  String? detectionMethod; // 'filename', 'pdf_text', 'ocr'
  int confidence = 0;
  String confidenceLevel = 'low'; // 'high', 'medium', 'low'
  int? detectedRequirementId;
  String? detectedRequirementName;
  String identityStatus = 'not_checked'; // 'verified', 'mismatch', 'unknown', 'not_checked', 'matched_unselected'
  String? identityMessage;
  String? detectedLrn;
  String? detectedStudentName;
  int? suggestedStudentId;
  String? suggestedStudentLrn;
  String? suggestedStudentName;

  // Single-Type Batch Mode (per-file student match)
  String studentMatchStatus = 'unmatched'; // 'matched', 'ambiguous', 'unmatched'
  String? studentMatchSource; // 'filename_lrn', 'filename_name', 'ocr_lrn', 'ocr_name', 'manual'
  List<Map<String, dynamic>> studentCandidates = [];
  int? matchedStudentId;
  String? matchedStudentLrn;
  String? matchedStudentName;

  _UploadEntry({
    required this.file,
    required this.fileName,
    required this.fileSize,
  });
}

// ────────────────────────────────────────────────────────────
// Widget
// ────────────────────────────────────────────────────────────
class UploadOcrModal extends ConsumerStatefulWidget {
  /// If provided, the modal will automatically fetch and fill this student's LRN
  final int? prefilledStudentId;
  final String? prefilledLrn;

  /// If provided, the modal will automatically pre-select this requirement/document type in review step
  final int? prefilledRequirementId;
  final String? prefilledDocumentType;

  /// Files pre-populated from drag-and-drop (Windows)
  final List<File>? preloadedFiles;

  final ValueNotifier<int>? stepNotifier;
  final VoidCallback? onUploadSuccess;

  const UploadOcrModal({
    super.key,
    this.prefilledStudentId,
    this.prefilledLrn,
    this.prefilledRequirementId,
    this.prefilledDocumentType,
    this.preloadedFiles,
    this.stepNotifier,
    this.onUploadSuccess,
  });

  static Future<void> show(
    BuildContext context, {
    int? prefilledStudentId,
    String? prefilledLrn,
    int? prefilledRequirementId,
    String? prefilledDocumentType,
    List<File>? preloadedFiles,
    VoidCallback? onUploadSuccess,
  }) {
    final stepNotifier = ValueNotifier<int>(0);
    return showAdaptiveSideSheet<void>(
      context: context,
      width: 560,
      fallbackAsDialog: true,
      builder: (modalContext) {
        final isDark = Theme.of(modalContext).brightness == Brightness.dark;
        final size = MediaQuery.of(modalContext).size;
        final isSmall = size.width < 600;
        final isSideSheet = isInsideAdaptiveSideSheet(modalContext);

        final header = Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          child: ValueListenableBuilder<int>(
            valueListenable: stepNotifier,
            builder: (ctx, step, _) => UploadModalHeaderWidget(step: step),
          ),
        );
        final divider = Divider(
          height: 1,
          color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
        );
        final body = SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: UploadOcrModal(
            prefilledStudentId: prefilledStudentId,
            prefilledLrn: prefilledLrn,
            prefilledRequirementId: prefilledRequirementId,
            prefilledDocumentType: prefilledDocumentType,
            preloadedFiles: preloadedFiles,
            stepNotifier: stepNotifier,
            onUploadSuccess: onUploadSuccess,
          ),
        );

        if (isSideSheet) {
          return Column(
            children: [
              header,
              divider,
              Expanded(child: body),
            ],
          );
        }

        return Dialog(
          backgroundColor: isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          insetPadding: EdgeInsets.symmetric(
            horizontal: isSmall ? 12 : 32,
            vertical: isSmall ? 16 : 24,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 720,
              maxHeight: size.height * 0.9,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                header,
                divider,
                Flexible(child: body),
              ],
            ),
          ),
        );
      },
    );
  }


  @override
  ConsumerState<UploadOcrModal> createState() => _UploadOcrModalState();
}

class _UploadOcrModalState extends ConsumerState<UploadOcrModal> {
  // Step: 0 = pick files, 1 = review & upload
  int _currentStep = 0;

  final TextEditingController _lrnController = TextEditingController();
  StudentModel? _matchedStudent;
  int? _matchedStudentId;
  bool _isSearchingStudent = false;

  List<_UploadEntry> _entries = [];
  bool _isUploading = false;
  bool _isDragOver = false;
  Timer? _dragResetTimer;

  // Single-Type Batch Mode (1 document type -> auto-match students)
  bool _isBatchByTypeMode = false;
  int? _batchRequirementId;
  String? _batchDocumentType;

  // Requirements strip expand/collapse state
  bool _requirementsExpanded = false;

  int get _queueLimit {
    final map = ref.read(systemSettingsProvider).asData?.value ?? {};
    return (int.tryParse(map['upload_queue_limit'] ?? '30') ?? 30).clamp(5, 200);
  }

  int get _concurrencyLimit {
    final map = ref.read(systemSettingsProvider).asData?.value ?? {};
    return (int.tryParse(map['upload_concurrency_limit'] ?? '2') ?? 2).clamp(1, 4);
  }

  bool get _autoSaveExact {
    final map = ref.read(systemSettingsProvider).asData?.value ?? {};
    return (map['upload_auto_save_exact'] ?? 'false') == 'true';
  }

  int _safeFileSize(File file) {
    try {
      if (file.existsSync()) {
        return file.lengthSync();
      }
    } catch (_) {}
    return 0;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.invalidate(documentRequirementsProvider);
      ref.read(documentRequirementsProvider.future);
    });
    if (widget.prefilledStudentId != null) {
      _matchedStudentId = widget.prefilledStudentId;
      if (widget.prefilledLrn != null && widget.prefilledLrn!.isNotEmpty) {
        _lrnController.text = widget.prefilledLrn!;
      }
      _fetchPrefilledStudentLrn();
    } else if (widget.prefilledLrn != null && widget.prefilledLrn!.isNotEmpty) {
      _lrnController.text = widget.prefilledLrn!;
      _searchStudentByLrn(widget.prefilledLrn!);
    }
    // Pre-populate entries from drag-and-drop files
    if (widget.preloadedFiles != null && widget.preloadedFiles!.isNotEmpty) {
      final reqs = ref.read(documentRequirementsProvider).value ?? [];
      _entries = widget.preloadedFiles!.map((f) {
        final bytes = _safeFileSize(f);
        final kb = bytes / 1024;
        final size = kb >= 1024
            ? '${(kb / 1024).toStringAsFixed(1)} MB'
            : '${kb.toStringAsFixed(0)} KB';
        final entry = _UploadEntry(
          file: f,
          fileName: f.path.split(Platform.pathSeparator).last,
          fileSize: size,
        );
        _applyAutoDetect(entry, reqs);
        return entry;
      }).toList();
      _currentStep = 1;
      widget.stepNotifier?.value = _currentStep; // Jump to review step
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _identifyAllPending();
      });
    }
    _lrnController.addListener(_onLrnChanged);
  }

  @override
  void dispose() {
    _dragResetTimer?.cancel();
    _lrnController.removeListener(_onLrnChanged);
    _lrnController.dispose();
    super.dispose();
  }

  // ── Student search ──────────────────────────────────────────
  void _onLrnChanged() {
    final text = _lrnController.text.trim();
    if (text.length == 12) {
      if (_matchedStudent == null || _matchedStudent!.lrn != text) {
        _searchStudentByLrn(text);
      }
    } else {
      if (_matchedStudent != null) {
        setState(() {
          _matchedStudent = null;
          _matchedStudentId = null;
        });
      }
    }
  }

  Future<void> _fetchPrefilledStudentLrn() async {
    setState(() => _isSearchingStudent = true);
    try {
      final student = await ref.read(
        studentDetailProvider(widget.prefilledStudentId!).future,
      );
      if (mounted) {
        setState(() {
          _lrnController.text = student.lrn;
          _matchedStudent = student;
          _matchedStudentId = student.id;
          _isSearchingStudent = false;
        });
        _identifyAllPending();
      }
    } catch (_) {
      if (mounted) setState(() => _isSearchingStudent = false);
    }
  }

  Future<void> _searchStudentByLrn(String lrn) async {
    setState(() => _isSearchingStudent = true);
    try {
      final storage = const FlutterSecureStorage();
      final token = await storage.read(key: 'jwt_token');
      final dio = ApiConstants.createDio(BaseOptions(
        headers: {'Authorization': 'Bearer $token'},
      ));

      final res = await dio.get('/students', queryParameters: {'search': lrn});
      final list = res.data['students'] as List;

      if (list.isNotEmpty && mounted && _lrnController.text.trim() == lrn) {
        final sid = list[0]['id'] as int;
        final student = await ref.read(studentDetailProvider(sid).future);
        if (mounted && _lrnController.text.trim() == lrn) {
          setState(() {
            _matchedStudent = student;
            _matchedStudentId = sid;
            _isSearchingStudent = false;
            // Re-run auto-detect whenever student changes
            _autoDetectAll();
          });
          _identifyAllPending();
        }
      } else if (mounted) {
        setState(() {
          _matchedStudent = null;
          _matchedStudentId = null;
          _isSearchingStudent = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isSearchingStudent = false);
    }
  }

  // ── File picking ─────────────────────────────────────────────
  Future<void> _pickFiles() async {
    final result = await FilePicker.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'xlsx', 'xls', 'csv'],
    );

    if (result == null || result.files.isEmpty) return;

    final requirements = ref.read(documentRequirementsProvider).value ?? [];

    final newEntries = result.files
        .where((f) => f.path != null)
        .map((f) {
          final file = File(f.path!);
          final sizeKb = (f.size / 1024).toStringAsFixed(1);
          final sizeLabel = f.size > 1048576
              ? '${(f.size / 1048576).toStringAsFixed(1)} MB'
              : '$sizeKb KB';
          final entry = _UploadEntry(
            file: file,
            fileName: f.name,
            fileSize: sizeLabel,
          );
          _applyAutoDetect(entry, requirements);
          return entry;
        })
        .toList();

    if (_isBatchByTypeMode && _batchRequirementId == null) {
      if (!mounted) return;
      showErrorDialog(
        context,
        'Select Document Type',
        'Please select the document type first before adding files.',
      );
      return;
    }

    _enqueueEntries(newEntries);
  }

  void _enqueueEntries(List<_UploadEntry> incoming) {
    if (incoming.isEmpty) return;

    final limit = _queueLimit;
    final available = limit - _entries.length;
    if (available <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Queue limit reached ($limit files max). You can adjust this in Settings > Upload & Queue.',
          ),
          backgroundColor: Colors.orange.shade700,
        ),
      );
      return;
    }

    final accepted = incoming.take(available).toList();
    if (incoming.length > available) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Added $available of ${incoming.length} files (Queue limit: $limit files).',
          ),
          backgroundColor: Colors.orange.shade700,
        ),
      );
    }

    if (_isBatchByTypeMode && _batchRequirementId != null) {
      for (final entry in accepted) {
        entry.selectedRequirementId = _batchRequirementId;
        entry.selectedDocumentType = _batchDocumentType;
      }
    }

    setState(() {
      _entries.addAll(accepted);
      if (_entries.isNotEmpty) {
        _currentStep = 1;
        widget.stepNotifier?.value = _currentStep;
      }
    });
    _identifyEntriesBounded(accepted);
  }

  void _handleDroppedFiles(List<dynamic> xFiles) {
    if (xFiles.isEmpty) return;
    final allowed = [
      'pdf',
      'jpg',
      'jpeg',
      'png',
      'xlsx',
      'xls',
      'csv',
    ];
    final requirements = ref.read(documentRequirementsProvider).value ?? [];
    final newEntries = <_UploadEntry>[];
    for (final xf in xFiles) {
      final path = xf.path as String?;
      if (path == null) continue;
      final ext = path.split('.').last.toLowerCase();
      if (!allowed.contains(ext)) continue;
      final file = File(path);
      final len = _safeFileSize(file);
      final sizeKb = (len / 1024).toStringAsFixed(1);
      final sizeLabel = len > 1048576
          ? '${(len / 1048576).toStringAsFixed(1)} MB'
          : '$sizeKb KB';
      final entry = _UploadEntry(
        file: file,
        fileName: xf.name as String,
        fileSize: sizeLabel,
      );
      _applyAutoDetect(entry, requirements);
      newEntries.add(entry);
    }

    if (newEntries.isNotEmpty) {
      if (_isBatchByTypeMode && _batchRequirementId == null) {
        showErrorDialog(
          context,
          'Select Document Type',
          'Please select the document type first before dropping files.',
        );
        return;
      }
      _enqueueEntries(newEntries);
    }
  }

  Future<ScannedSaveFormat?> _showSaveFormatDialog({
    required int pageCount,
  }) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return showDialog<ScannedSaveFormat>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          backgroundColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          actionsPadding: const EdgeInsets.all(16),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.document_scanner,
                  color: AppColors.primaryGreen,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Save Scanned Document',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: isDark
                        ? AppColors.darkTextPrimary
                        : AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Scanned $pageCount page${pageCount > 1 ? 's' : ''}. Select format to save:',
                style: TextStyle(
                  fontSize: 13,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              // Option 1: PDF
              InkWell(
                onTap: () => Navigator.of(ctx).pop(ScannedSaveFormat.pdf),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: isDark
                          ? AppColors.darkBorder
                          : Colors.grey.shade300,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.picture_as_pdf,
                          color: Colors.red,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'PDF Document (.pdf)',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? AppColors.darkTextPrimary
                                    : AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              pageCount > 1
                                  ? 'Combines all $pageCount pages into one PDF'
                                  : 'Standard PDF document',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : Colors.grey.shade400,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Option 2: Image
              InkWell(
                onTap: () => Navigator.of(ctx).pop(ScannedSaveFormat.image),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: isDark
                          ? AppColors.darkBorder
                          : Colors.grey.shade300,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.image_outlined,
                          color: Colors.blue,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Image Format (.jpg)',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? AppColors.darkTextPrimary
                                    : AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              pageCount > 1
                                  ? 'Saves $pageCount separate JPG image files'
                                  : 'High-quality JPG image',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : Colors.grey.shade400,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(null),
              child: Text(
                'CANCEL',
                style: TextStyle(
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _scanDocument() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      final scanner = DocumentScanner(
        options: DocumentScannerOptions(
          documentFormats: const {
            DocumentFormat.pdf,
            DocumentFormat.jpeg,
          },
          mode: ScannerMode.full,
          isGalleryImport: true,
          pageLimit: 20,
        ),
      );

      final result = await scanner.scanDocument();
      scanner.close();

      final hasPdf = result.pdf != null;
      final hasImages = result.images != null && result.images!.isNotEmpty;

      if (!hasPdf && !hasImages) return;

      final pageCount = result.images?.length ??
          (result.pdf != null ? result.pdf!.pageCount : 1);

      if (!mounted) return;

      final format = await _showSaveFormatDialog(pageCount: pageCount);
      if (format == null) return;

      final requirements =
          ref.read(documentRequirementsProvider).value ?? [];
      final timestamp = DateTime.now().millisecondsSinceEpoch;

      if (format == ScannedSaveFormat.pdf && hasPdf) {
        final file = File(result.pdf!.uri);
        final len = _safeFileSize(file);
        final sizeKb = (len / 1024).toStringAsFixed(1);
        final sizeLabel = len > 1048576
            ? '${(len / 1048576).toStringAsFixed(1)} MB'
            : '$sizeKb KB';
        final name = 'Scanned_Doc_$timestamp.pdf';

        final entry = _UploadEntry(
          file: file,
          fileName: name,
          fileSize: sizeLabel,
        );
        _applyAutoDetect(entry, requirements);
        _enqueueEntries([entry]);
      } else if (hasImages) {
        final newEntries = <_UploadEntry>[];
        for (int i = 0; i < result.images!.length; i++) {
          final imagePath = result.images![i];
          final file = File(imagePath);
          if (!file.existsSync()) continue;
          final len = _safeFileSize(file);
          final sizeKb = (len / 1024).toStringAsFixed(1);
          final sizeLabel = len > 1048576
              ? '${(len / 1048576).toStringAsFixed(1)} MB'
              : '$sizeKb KB';
          final pageSuffix =
              result.images!.length > 1 ? '_page${i + 1}' : '';
          final name = 'Scanned_Doc_$timestamp$pageSuffix.jpg';

          final entry = _UploadEntry(
            file: file,
            fileName: name,
            fileSize: sizeLabel,
          );
          _applyAutoDetect(entry, requirements);
          newEntries.add(entry);
        }

        if (newEntries.isNotEmpty) {
          _enqueueEntries(newEntries);
        }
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
      if (mounted) {
        showErrorDialog(
          context,
          'Scanner Error',
          'Failed to scan document: $e',
        );
      }
    }
  }

  // ── Hybrid backend identification (Filename -> PDF Text -> OCR) ──
  Future<void> _identifyAllPending() async {
    final pending = _entries.where((e) => e.status == UploadStatus.pending).toList();
    await _identifyEntriesBounded(pending);
  }

  Future<void> _identifyEntriesBounded(List<_UploadEntry> entries) async {
    if (entries.isEmpty) return;
    final concurrency = _concurrencyLimit;
    int nextIndex = 0;

    Future<void> worker() async {
      while (mounted && nextIndex < entries.length) {
        final idx = nextIndex++;
        final entry = entries[idx];
        if (entry.status == UploadStatus.pending) {
          await _identifyEntry(entry);
        }
      }
    }

    final workerCount = entries.length < concurrency ? entries.length : concurrency;
    await Future.wait(List.generate(workerCount, (_) => worker()));

    // Auto-save 100% LRN / unique exact-name matches if enabled in Settings
    if (mounted && _isBatchByTypeMode && _autoSaveExact && !_isUploading) {
      final exactMatched = entries
          .where((e) =>
              e.status == UploadStatus.pending &&
              e.studentMatchStatus == 'matched' &&
              e.matchedStudentId != null)
          .toList();
      if (exactMatched.isNotEmpty) {
        await _uploadEntriesBatch(exactMatched);
      }
    }
  }

  Future<void> _identifyEntry(_UploadEntry entry) async {
    if (!mounted || !entry.file.existsSync()) return;

    setState(() => entry.isIdentifying = true);

    try {
      final storage = const FlutterSecureStorage();
      final token = await storage.read(key: 'jwt_token');
      final dio = ApiConstants.createDio(BaseOptions(
        headers: {'Authorization': 'Bearer $token'},
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 45),
      ));

      final map = <String, dynamic>{
        'document': await MultipartFile.fromFile(
          entry.file.path,
          filename: entry.fileName,
        ),
      };
      if (_isBatchByTypeMode) {
        map['skipTypeDetection'] = 'true';
      } else {
        if (_matchedStudentId != null) {
          map['studentId'] = _matchedStudentId;
        }
        final lrnText = _lrnController.text.trim();
        if (lrnText.length == 12) {
          map['lrn'] = lrnText;
        }
      }

      final res = await dio.post('/documents/identify', data: FormData.fromMap(map));
      if (!mounted) return;

      final data = res.data as Map<String, dynamic>;
      final reqId = data['requirementId'] as int?;
      final conf = (data['confidence'] as num?)?.toInt() ?? 0;
      final confLevel = (data['confidenceLevel'] as String?) ?? 'low';
      final method = (data['detectionMethod'] as String?) ?? 'filename';
      final identity = (data['identity'] as Map<String, dynamic>?) ?? {};
      final studentMatch = data['studentMatch'] as Map<String, dynamic>?;

      final requirements = ref.read(documentRequirementsProvider).value ?? [];
      dynamic matchedReq;
      if (reqId != null) {
        matchedReq = requirements.cast<dynamic>().firstWhere(
          (r) => r.id == reqId,
          orElse: () => null,
        );
      }

      setState(() {
        entry.isIdentifying = false;
        entry.hasIdentified = true;
        entry.detectionMethod = method;
        entry.confidence = conf;
        entry.confidenceLevel = confLevel;
        entry.detectedRequirementId = reqId;
        entry.detectedRequirementName =
            (matchedReq?.name as String?) ?? (data['requirementRawName'] as String?);

        entry.identityStatus = (identity['status'] as String?) ?? 'not_checked';
        entry.identityMessage = identity['message'] as String?;
        entry.detectedLrn = identity['detectedLrn'] as String?;
        entry.detectedStudentName = identity['detectedStudentName'] as String?;
        entry.suggestedStudentId = identity['suggestedStudentId'] as int?;
        entry.suggestedStudentLrn = identity['suggestedStudentLrn'] as String?;
        entry.suggestedStudentName = identity['suggestedStudentName'] as String?;

        if (_isBatchByTypeMode && studentMatch != null) {
          entry.studentMatchStatus =
              (studentMatch['matchStatus'] as String?) ?? 'unmatched';
          entry.studentMatchSource = studentMatch['matchSource'] as String?;
          final matched = studentMatch['matchedStudent'] as Map<String, dynamic>?;
          if (matched != null) {
            entry.matchedStudentId = matched['id'] as int?;
            entry.matchedStudentLrn = matched['lrn'] as String?;
            entry.matchedStudentName = matched['fullName'] as String?;
          }
          final rawCandidates = studentMatch['candidates'] as List<dynamic>? ?? [];
          entry.studentCandidates = rawCandidates
              .whereType<Map<String, dynamic>>()
              .toList();
          entry.selectedRequirementId = _batchRequirementId;
          entry.selectedDocumentType = _batchDocumentType;
        } else if (widget.prefilledRequirementId == null && !entry.userOverridden) {
          // Respect prefilled requirement or manual admin override
          if (confLevel == 'high' && matchedReq != null) {
            entry.selectedRequirementId = matchedReq.id as int;
            entry.selectedDocumentType = matchedReq.name as String;
          } else if (confLevel == 'medium' || confLevel == 'low') {
            // Medium: leave for admin confirmation; Low: leave unselected
            entry.selectedRequirementId = null;
            entry.selectedDocumentType = null;
          }
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          entry.isIdentifying = false;
          entry.hasIdentified = true;
        });
      }
    }
  }

  // ── Auto-detect document type from filename ──────────────────
  void _autoDetectAll() {
    final requirements = ref.read(documentRequirementsProvider).value ?? [];
    for (final e in _entries) {
      if (e.status == UploadStatus.pending) {
        _applyAutoDetect(e, requirements);
      }
    }
  }

  String _withCategoryPrefix(String docType, int? requirementId) {
    final trimmed = docType.trim();
    if (trimmed.isEmpty || requirementId == null) return trimmed;
    if (RegExp(r'^(JHS|SHS)\s*-\s*', caseSensitive: false).hasMatch(trimmed)) {
      return trimmed;
    }
    final reqs = ref.read(documentRequirementsProvider).valueOrNull ?? [];
    for (final r in reqs) {
      if (r.id == requirementId && r.category.isNotEmpty) {
        return '${r.category} - $trimmed';
      }
    }
    return trimmed;
  }

  void _applyAutoDetect(_UploadEntry entry, List<dynamic> requirements) {
    if (widget.prefilledRequirementId != null) {
      entry.selectedRequirementId = widget.prefilledRequirementId;
      if (widget.prefilledDocumentType != null &&
          widget.prefilledDocumentType!.trim().isNotEmpty) {
        entry.selectedDocumentType = widget.prefilledDocumentType;
      } else {
        final match = requirements.cast<dynamic>().firstWhere(
          (r) => r.id == widget.prefilledRequirementId,
          orElse: () => null,
        );
        if (match != null) {
          entry.selectedDocumentType = match.name as String;
        }
      }
      return;
    }

    if (widget.prefilledDocumentType != null &&
        widget.prefilledDocumentType!.trim().isNotEmpty) {
      final prefilledTarget =
          widget.prefilledDocumentType!.toLowerCase().trim();
      final match = requirements.cast<dynamic>().firstWhere(
        (r) {
          final name = (r.name as String?)?.toLowerCase().trim();
          return name == prefilledTarget ||
              (name != null && (name.contains(prefilledTarget) || prefilledTarget.contains(name))) ||
              r.id.toString() == widget.prefilledDocumentType;
        },
        orElse: () => null,
      );
      if (match != null) {
        entry.selectedRequirementId = match.id as int;
        entry.selectedDocumentType = match.name as String;
        return;
      } else {
        entry.selectedDocumentType = widget.prefilledDocumentType;
      }
    }

    final fileNameLower = entry.fileName.toLowerCase();
    final cleanFileName = fileNameLower.replaceAll(RegExp(r'[^a-z0-9]'), '');
    
    // Extract alphanumeric words from filename
    final fileWords = RegExp(r'[a-zA-Z0-9]+')
        .allMatches(fileNameLower)
        .map((m) => m.group(0)!)
        .toSet();

    dynamic best;
    int bestScore = 0;

    for (final req in requirements) {
      final reqNameLower = (req.name as String).toLowerCase();
      final cleanReqName = reqNameLower.replaceAll(RegExp(r'[^a-z0-9]'), '');

      int matches = 0;
      
      // If the clean filename contains the clean requirement name, it's a very strong match
      if (cleanReqName.isNotEmpty && cleanFileName.contains(cleanReqName)) {
        matches += 100;
      }
      
      // Special logic for SF forms
      if (reqNameLower.contains('sf9') && cleanFileName.contains('sf9')) {
         matches += 50;
      }
      if (reqNameLower.contains('sf10') && cleanFileName.contains('sf10')) {
         matches += 50;
      }

      final reqWords = RegExp(r'[a-zA-Z0-9]+')
          .allMatches(reqNameLower)
          .map((m) => m.group(0)!)
          .toList();

      for (final rw in reqWords) {
        if (rw.length < 2) continue; // Ignore single characters
        
        if (fileWords.contains(rw)) {
          matches += 2; // Exact word match is stronger
        } else if (rw.length >= 3 && fileNameLower.contains(rw)) {
          matches += 1; // Substring match is weaker but helpful for concat strings like "108297100170SF9"
        }
      }

      if (matches > bestScore) {
        bestScore = matches;
        best = req;
      }
    }

    if (best != null && bestScore > 0) {
      entry.selectedRequirementId = best.id as int;
      entry.selectedDocumentType = best.name as String;
    }
  }

  // ── Batch / Sequential upload ─────────────────────────────────
  Future<void> _uploadEntriesBatch(List<_UploadEntry> entriesToUpload) async {
    if (entriesToUpload.isEmpty || _batchRequirementId == null) return;
    setState(() => _isUploading = true);

    try {
      final storage = const FlutterSecureStorage();
      final token = await storage.read(key: 'jwt_token');
      final dio = ApiConstants.createDio(BaseOptions(
        headers: {'Authorization': 'Bearer $token'},
      ));

      final concurrency = _concurrencyLimit;
      int nextIndex = 0;
      final uploadedStudentIds = <int>{};

      Future<void> worker() async {
        while (mounted && nextIndex < entriesToUpload.length) {
          final idx = nextIndex++;
          final entry = entriesToUpload[idx];
          final targetStudentId = entry.matchedStudentId;
          if (targetStudentId == null) continue;

          if (mounted) setState(() => entry.status = UploadStatus.uploading);

          try {
            final ext = entry.fileName.split('.').last;
            final rawDocType = _batchDocumentType ?? entry.selectedDocumentType ?? 'Document';
            final reqId = _batchRequirementId ?? entry.selectedRequirementId;
            final docType = _withCategoryPrefix(rawDocType, reqId);
            final newFileName = '$docType.$ext';

            final formData = FormData.fromMap({
              'studentId': targetStudentId,
              'documentType': docType,
              'requirementId': reqId,
              'originalFileName': entry.fileName,
              if (entry.studentMatchSource != null) 'detectionMethod': entry.studentMatchSource,
              'detectedConfidence': entry.confidence,
              'document': await MultipartFile.fromFile(
                entry.file.path,
                filename: newFileName,
              ),
            });

            await dio.post(
              '/documents/upload',
              data: formData,
              onSendProgress: (sent, total) {
                if (total > 0 && mounted) {
                  setState(() => entry.progress = sent / total);
                }
              },
            );

            uploadedStudentIds.add(targetStudentId);
            if (mounted) setState(() => entry.status = UploadStatus.done);
          } on DioException catch (e) {
            if (mounted) {
              setState(() {
                entry.status = UploadStatus.error;
                entry.errorMessage =
                    e.response?.data?['message'] ?? 'Upload failed';
              });
            }
          } catch (_) {
            if (mounted) {
              setState(() {
                entry.status = UploadStatus.error;
                entry.errorMessage = 'Unexpected error';
              });
            }
          }
        }
      }

      final workerCount = entriesToUpload.length < concurrency ? entriesToUpload.length : concurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));

      if (mounted) {
        if (uploadedStudentIds.isNotEmpty) {
          ref.invalidate(documentPageProvider);
          ref.invalidate(foldersProvider);
          ref.invalidate(studentFoldersProvider);
          for (final sid in uploadedStudentIds) {
            ref.invalidate(missingRequirementsProvider(sid));
            ref.invalidate(studentDocumentsProvider(sid));
            ref.invalidate(studentDetailProvider(sid));
            ref.invalidate(studentActivitiesProvider(sid));
          }
          widget.onUploadSuccess?.call();
        }
        setState(() => _isUploading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _startUpload() async {
    if (_isBatchByTypeMode) {
      if (_batchRequirementId == null) {
        showErrorDialog(context, 'Missing Document Type', 'Please select a document type for this batch.');
        return;
      }
      final ready = _entries
          .where((e) => e.status == UploadStatus.pending && e.matchedStudentId != null)
          .toList();
      if (ready.isEmpty) {
        showErrorDialog(
          context,
          'No Matched Students',
          'Please match at least one file to a student before uploading.',
        );
        return;
      }
      await _uploadEntriesBatch(ready);
      return;
    }

    final lrn = _lrnController.text.trim();
    if (lrn.isEmpty || lrn.length != 12) {
      showErrorDialog(context, 'Invalid LRN', 'A valid 12-digit LRN is required.');
      return;
    }

    final pending = _entries.where((e) => e.status == UploadStatus.pending).toList();
    if (pending.isEmpty) return;

    final unassigned = pending.where((e) => e.selectedRequirementId == null).toList();
    if (unassigned.isNotEmpty) {
      showErrorDialog(
        context,
        'Missing Document Type',
        '${unassigned.length} file(s) have no document type selected.\nPlease assign a type to each file.',
      );
      return;
    }

    // Check against max allowed files per requirement within the same upload batch
    final requirements = ref.read(documentRequirementsProvider).value ?? [];
    final reqMap = <int, dynamic>{for (final r in requirements) r.id: r};

    final reqCounts = <int, int>{};
    for (final e in pending) {
      if (e.selectedRequirementId != null) {
        reqCounts[e.selectedRequirementId!] = (reqCounts[e.selectedRequirementId!] ?? 0) + 1;
      }
    }

    final exceededInBatch = <String>[];
    for (final entry in reqCounts.entries) {
      final req = reqMap[entry.key];
      final maxAllowed = (req is DocumentRequirementModel) ? req.maxFiles : 1;
      if (entry.value > maxAllowed) {
        final reqName = req != null ? req.name : 'Selected Requirement';
        exceededInBatch.add('• $reqName (${entry.value} files selected, max allowed: $maxAllowed)');
      }
    }

    if (exceededInBatch.isNotEmpty) {
      showErrorDialog(
        context,
        'Upload Limit Exceeded',
        'The following document requirement(s) exceed their allowed file limit:\n\n${exceededInBatch.join('\n')}\n\nPlease adjust your selected files or document types.',
      );
      return;
    }

    // Warn administrator if any file has a student identity mismatch
    final mismatched = pending.where((e) => e.identityStatus == 'mismatch').toList();
    if (mismatched.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('Student Identity Mismatch')),
            ],
          ),
          content: Text(
            '${mismatched.length} file(s) appear to belong to a different student:\n\n'
            '${mismatched.map((e) => '• ${e.fileName}: ${e.identityMessage ?? "LRN mismatch"}').join('\n')}\n\n'
            'Are you sure you want to upload these files to the selected student?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('CANCEL'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
              child: const Text('UPLOAD ANYWAY'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    setState(() => _isUploading = true);

    try {
      final storage = const FlutterSecureStorage();
      final token = await storage.read(key: 'jwt_token');
      final dio = ApiConstants.createDio(BaseOptions(
        headers: {'Authorization': 'Bearer $token'},
      ));

      // Resolve student ID
      int finalStudentId;
      if (_matchedStudentId != null) {
        finalStudentId = _matchedStudentId!;
      } else {
        final res = await dio.get('/students', queryParameters: {'search': lrn});
        final students = res.data['students'] as List;
        if (students.isEmpty) {
          setState(() => _isUploading = false);
          if (!mounted) return;
          showErrorDialog(context, 'Student Not Found',
              'No student found with LRN $lrn. Please check and try again.');
          return;
        }
        finalStudentId = students[0]['id'] as int;
      }

      // Upload sequentially
      for (final entry in pending) {
        if (!mounted) break;

        setState(() => entry.status = UploadStatus.uploading);

        try {
          final ext = entry.fileName.split('.').last;
          final rawDocType = entry.selectedDocumentType ?? 'Document';
          final docType = _withCategoryPrefix(rawDocType, entry.selectedRequirementId);
          final newFileName = '$docType.$ext';

          final formData = FormData.fromMap({
            'studentId': finalStudentId,
            'documentType': docType,
            'requirementId': entry.selectedRequirementId,
            'originalFileName': entry.fileName,
            if (entry.detectionMethod != null) 'detectionMethod': entry.detectionMethod,
            if (entry.detectedRequirementId != null) 'detectedRequirementId': entry.detectedRequirementId,
            'detectedConfidence': entry.confidence,
            'document': await MultipartFile.fromFile(
              entry.file.path,
              filename: newFileName,
            ),
          });

          await dio.post(
            '/documents/upload',
            data: formData,
            onSendProgress: (sent, total) {
              if (total > 0 && mounted) {
                setState(() => entry.progress = sent / total);
              }
            },
          );

          if (mounted) setState(() => entry.status = UploadStatus.done);
        } on DioException catch (e) {
          if (mounted) {
            setState(() {
              entry.status = UploadStatus.error;
              entry.errorMessage =
                  e.response?.data?['message'] ?? 'Upload failed';
            });
          }
        } catch (_) {
          if (mounted) {
            setState(() {
              entry.status = UploadStatus.error;
              entry.errorMessage = 'Unexpected error';
            });
          }
        }
      }

      if (mounted) {
        final hasSuccessfulUpload =
            _entries.any((e) => e.status == UploadStatus.done);

        if (hasSuccessfulUpload) {
          ref.invalidate(documentPageProvider);
          ref.invalidate(foldersProvider);
          ref.invalidate(studentFoldersProvider);
          ref.invalidate(missingRequirementsProvider(finalStudentId));
          ref.invalidate(studentDocumentsProvider(finalStudentId));
          ref.invalidate(studentDetailProvider(finalStudentId));
          ref.invalidate(studentActivitiesProvider(finalStudentId));

          widget.onUploadSuccess?.call();
        }

        setState(() => _isUploading = false);
      }
    } catch (e) {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  bool get _allDone =>
      _entries.isNotEmpty &&
      _entries.every((e) => e.status == UploadStatus.done);

  bool get _isAnalyzing => _entries.any((e) => e.isIdentifying);

  Future<void> _handleBackOrClose() async {
    if (_isUploading ||
        _isAnalyzing ||
        _entries.any((e) => e.status == UploadStatus.uploading)) {
      return;
    }
    final pendingCount =
        _entries.where((e) => e.status != UploadStatus.done).length;
    if (_entries.isNotEmpty && pendingCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Discard Selected Files?'),
          content: Text(
            'You have $pendingCount file(s) not yet uploaded. Are you sure you want to close?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: TextButton.styleFrom(foregroundColor: AppColors.error),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        Navigator.of(context).pop();
      }
    } else {
      if (mounted) Navigator.of(context).pop();
    }
  }

  // ── BUILD ─────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final isSmall = screenSize.width < 600 || screenSize.height < 600;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _handleBackOrClose();
      },
      child: Padding(
        padding: EdgeInsets.all(isSmall ? AppSizes.p16 : AppSizes.p24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // No-student notice
            if (widget.prefilledStudentId == null && widget.prefilledLrn == null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border:
                      Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, color: AppColors.warning, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'You are not inside a student folder. Make sure you provide the correct LRN.',
                        style:
                            TextStyle(fontSize: 12, color: Theme.of(context).brightness == Brightness.dark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],

            // ── Content ──
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: _currentStep == 0 ? _buildStep0() : _buildStep1(),
            ),
          ],
        ),
      ),
    );
  }

  // ── Step 0: Pick files ────────────────────────────────────────
  // ── Student Selector & Requirements Strip ────────────────────────
  Widget _buildStudentSelectorSection(List<dynamic> requirements, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: AppTextField(
                hintText: 'Student LRN (12 Digits)',
                prefixIcon: Icons.pin_outlined,
                controller: _lrnController,
                keyboardType: TextInputType.number,
                maxLength: 12,
                counterText: '',
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
            ),
            if (_isSearchingStudent)
              const Padding(
                padding: EdgeInsets.only(left: 12),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.primaryGreen),
                ),
              ),
            if (_matchedStudent != null && !_isSearchingStudent)
              const Padding(
                padding: EdgeInsets.only(left: 12),
                child: Icon(Icons.check_circle,
                    color: AppColors.primaryGreen, size: 22),
              ),
          ],
        ),
        if (_matchedStudent != null) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '✓ ${_matchedStudent!.fullName}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.primaryGreen,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_matchedStudent!.gradeSection.isNotEmpty)
                        TextSpan(
                          text: ' • ${_matchedStudent!.gradeSection}',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildStudentRequirementsStrip(requirements, isDark),
        ] else ...[
          const SizedBox(height: 14),
        ],
      ],
    );
  }

  // ── Step 0: Pick files ────────────────────────────────────────
  Widget _buildStep0() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isMobile = Platform.isAndroid || Platform.isIOS;
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final requirementsAsync = ref.watch(documentRequirementsProvider);

    Widget dropArea = Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      decoration: BoxDecoration(
        color: _isDragOver
            ? AppColors.primaryGreen.withValues(alpha: isDark ? 0.25 : 0.15)
            : (isDark ? AppColors.darkSurface2 : AppColors.primaryGreen.withValues(alpha: 0.04)),
        borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
        border: Border.all(
          color: _isDragOver
              ? AppColors.primaryGreen
              : (isDark ? AppColors.darkBorder : AppColors.primaryGreen.withValues(alpha: 0.3)),
          width: _isDragOver ? 3 : 1,
          style: BorderStyle.solid,
        ),
      ),
      child: Column(
        children: [
          Icon(
            Icons.upload_file_rounded,
            size: 50,
            color: AppColors.primaryGreen.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 14),
          const Text(
            'Select Document Source',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: AppColors.primaryGreen,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            isWindows
                ? 'Supports PDF, Excel (.xlsx, .xls, .csv), JPG, JPEG, PNG\nDrag & drop files here or click Browse Files'
                : 'Supports PDF, JPG, JPEG, PNG\nYou can select multiple files at once',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary.withValues(alpha: 0.8),
            ),
          ),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: AppSizes.p12,
            runSpacing: AppSizes.p12,
            children: [
              if (isMobile)
                SizedBox(
                  width: 175,
                  height: 44,
                  child: ElevatedButton.icon(
                    onPressed: _scanDocument,
                    icon: const Icon(Icons.document_scanner_outlined, size: 18),
                    label: const Text('Scan Document'),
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
                width: 175,
                height: 44,
                child: ElevatedButton.icon(
                  onPressed: _pickFiles,
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('Browse Files'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isMobile
                        ? (isDark ? AppColors.darkSurfaceCard : Colors.white)
                        : AppColors.primaryGreen,
                    foregroundColor:
                        isMobile ? AppColors.primaryGreen : Colors.white,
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
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () => TemplatesModal.open(context),
            icon: const Icon(Icons.file_present_rounded, size: 16, color: AppColors.primaryGreen),
            label: const Text(
              'Need official blank form? Browse Templates',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primaryGreen,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );

    if (isWindows) {
      dropArea = DropTarget(
        onDragEntered: (_) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = true);
          _dragResetTimer = Timer(const Duration(seconds: 3), () {
            if (mounted && _isDragOver) {
              setState(() => _isDragOver = false);
            }
          });
        },
        onDragExited: (_) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = false);
        },
        onDragDone: (details) {
          _dragResetTimer?.cancel();
          if (mounted) setState(() => _isDragOver = false);
          _handleDroppedFiles(details.files);
        },
        child: dropArea,
      );
    }

    return Column(
      key: const ValueKey('step0'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.prefilledStudentId == null) _buildUploadModeToggle(isDark),
        requirementsAsync.when(
          loading: () => _isBatchByTypeMode
              ? _buildBatchTypeSelectorSection([], isDark)
              : _buildStudentSelectorSection([], isDark),
          error: (_, _) => _isBatchByTypeMode
              ? _buildBatchTypeSelectorSection([], isDark)
              : _buildStudentSelectorSection([], isDark),
          data: (reqs) => _isBatchByTypeMode
              ? _buildBatchTypeSelectorSection(reqs, isDark)
              : _buildStudentSelectorSection(reqs, isDark),
        ),
        dropArea,
      ],
    );
  }

  Widget _buildUploadModeToggle(bool isDark) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface2 : Colors.grey.shade100,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : Colors.grey.shade300,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: () {
                if (_isBatchByTypeMode) {
                  setState(() => _isBatchByTypeMode = false);
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                decoration: BoxDecoration(
                  color: !_isBatchByTypeMode
                      ? AppColors.primaryGreen
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.person_outline_rounded,
                      size: 16,
                      color: !_isBatchByTypeMode
                          ? Colors.white
                          : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Single Student',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: !_isBatchByTypeMode
                              ? Colors.white
                              : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () {
                if (!_isBatchByTypeMode) {
                  setState(() => _isBatchByTypeMode = true);
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                decoration: BoxDecoration(
                  color: _isBatchByTypeMode
                      ? AppColors.primaryGreen
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.auto_awesome_motion_rounded,
                      size: 16,
                      color: _isBatchByTypeMode
                          ? Colors.white
                          : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '1 Type → Auto-Match',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _isBatchByTypeMode
                              ? Colors.white
                              : (isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBatchTypeSelectorSection(List<dynamic> requirements, bool isDark) {
    final seenReqIds = <int>{};
    final enabledReqs = requirements
        .where((r) => r is DocumentRequirementModel ? r.isEnabled : true)
        .where((r) => seenReqIds.add(r.id as int))
        .toList();
    final effectiveBatchReqId = _batchRequirementId != null &&
            enabledReqs.any((r) => (r.id as int) == _batchRequirementId)
        ? _batchRequirementId
        : null;
    final labelColor = isDark
        ? AppColors.darkTextSecondary
        : AppColors.textSecondary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Document Type for Entire Batch',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: labelColor,
                ),
              ),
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
        DropdownButtonFormField<int>(
          key: ValueKey('batch_doc_type_dropdown_${enabledReqs.length}'),
          initialValue: effectiveBatchReqId,
          isExpanded: true,
          dropdownColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
          ),
          decoration: buildAppInputDecoration(
            context,
            hintText: 'Select document type for entire batch',
            prefixIcon: Icon(
              Icons.description_outlined,
              size: 18,
              color: labelColor,
            ),
          ),
          items: enabledReqs.map((r) {
            final id = r.id as int;
            final name = r.name as String;
            final cat = (r is DocumentRequirementModel && r.category.isNotEmpty)
                ? '${r.category} · '
                : '';
            return DropdownMenuItem<int>(
              value: id,
              child: Text(
                '$cat$name',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            );
          }).toList(),
          onChanged: (val) {
            if (val == null) return;
            final req = enabledReqs.cast<dynamic>().firstWhere(
                  (r) => r.id == val,
                  orElse: () => null,
                );
            setState(() {
              _batchRequirementId = val;
              _batchDocumentType = req?.name as String?;
            });
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 14,
              color: AppColors.primaryGreen,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Name files with LRN or Student Name (e.g. 109283746512.pdf or Dela_Cruz_Juan.pdf). Queue limit: $_queueLimit files · $_concurrencyLimit workers.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildBatchSummaryHeader(bool isDark) {
    final matchedCount = _entries.where((e) => e.studentMatchStatus == 'matched').length;
    final ambiguousCount = _entries.where((e) => e.studentMatchStatus == 'ambiguous').length;
    final unmatchedCount = _entries.where((e) => e.studentMatchStatus == 'unmatched' && !e.isIdentifying).length;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: AppColors.primaryGreen.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome_motion_rounded, size: 18, color: AppColors.primaryGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Batch Type: ${_batchDocumentType ?? "Not selected"}',
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primaryGreen,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${_entries.length}/$_queueLimit queued',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text('✓ $matchedCount matched', style: const TextStyle(fontSize: 11.5, color: Colors.green, fontWeight: FontWeight.w600)),
              if (ambiguousCount > 0)
                Text('? $ambiguousCount ambiguous', style: const TextStyle(fontSize: 11.5, color: Colors.orange, fontWeight: FontWeight.w600)),
              if (unmatchedCount > 0)
                Text('! $unmatchedCount unmatched', style: const TextStyle(fontSize: 11.5, color: Colors.red, fontWeight: FontWeight.w600)),
            ],
          ),
        ],
      ),
    );
  }

  // ── Step 1: Review & Upload ───────────────────────────────────
  Widget _buildStep1() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final requirementsAsync = ref.watch(documentRequirementsProvider);

    return Column(
      key: const ValueKey('step1'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // File list
        requirementsAsync.when(
            loading: () => const Center(
                child: CircularProgressIndicator(color: AppColors.primaryGreen)),
            error: (e, _) => Text('Failed to load types: $e',
                style: const TextStyle(color: AppColors.error)),
            data: (requirements) {
              for (final entry in _entries) {
                if (entry.selectedRequirementId == null && !entry.hasIdentified && !entry.isIdentifying) {
                  _applyAutoDetect(entry, requirements);
                }
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_isBatchByTypeMode)
                    _buildBatchSummaryHeader(isDark)
                  else
                    _buildStudentSelectorSection(requirements, isDark),
                  ..._entries.asMap().entries.map((entry) {
                    final idx = entry.key;
                    final item = entry.value;
                    return _buildFileCard(idx, item, requirements);
                  }),
                  const SizedBox(height: 12),
                  // Add more files & learned rules
                  if (!_isUploading && !_allDone)
                    Column(
                      children: [
                        Row(
                          children: [
                            if (Platform.isAndroid || Platform.isIOS) ...[
                              Expanded(
                                child: SizedBox(
                                  height: 40,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(
                                        Icons.document_scanner_outlined,
                                        size: 17),
                                    label: const Text('Scan More',
                                        overflow: TextOverflow.ellipsis),
                                    onPressed: _scanDocument,
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: AppColors.primaryGreen,
                                      side: const BorderSide(
                                          color: AppColors.primaryGreen),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: SizedBox(
                                height: 40,
                                child: OutlinedButton.icon(
                                  icon: const Icon(Icons.folder_open, size: 17),
                                  label: const Text('Add Files',
                                      overflow: TextOverflow.ellipsis),
                                  onPressed: _pickFiles,
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.primaryGreen,
                                    side: const BorderSide(
                                        color: AppColors.primaryGreen),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          height: 38,
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.auto_awesome_outlined,
                                size: 16),
                            label: const Text('Learned Rules'),
                            onPressed: _showLearnedAliasesDialog,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: isDark
                                  ? AppColors.darkTextPrimary
                                  : AppColors.textPrimary,
                              side: BorderSide(
                                  color: isDark
                                      ? AppColors.darkBorder
                                      : Colors.grey.shade300),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 24),

          // Summary / action row
          if (_allDone)
            _buildDoneBanner()
          else
            _buildActionRow(),
      ],
    );
  }

  Future<void> _downloadTemplate(DocumentTemplateModel template) async {
    try {
      final dirPath = await DownloadService.getDownloadDirectoryPath();
      final fileName = template.currentFileName ?? '${template.name}.docx';
      final savePath = '$dirPath${Platform.pathSeparator}$fileName';

      await ref
          .read(templateMutationProvider.notifier)
          .downloadTemplate(template.id, savePath);

      if (!mounted) return;
      showSuccessDialog(
        context,
        message: 'Template "${template.name}" downloaded.',
        filePath: savePath,
      );
    } catch (e) {
      if (!mounted) return;
      showErrorDialog(
        context,
        'Download Failed',
        e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Widget _buildTemplateBanner(DocumentTemplateModel template, bool isDark) {
    final ext = template.currentFileName != null && template.currentFileName!.contains('.')
        ? template.currentFileName!.split('.').last.toUpperCase()
        : 'DOC';
    final ver = template.currentVersionNumber != null
        ? 'v${template.currentVersionNumber}'
        : 'v1.0';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.2 : 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: AppColors.primaryGreen.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.file_present_rounded, size: 18, color: AppColors.primaryGreen),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Blank Form: ${template.name}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primaryGreen,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$ver • $ext',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: () => _downloadTemplate(template),
            icon: const Icon(Icons.download_rounded, size: 14),
            label: const Text('Download Blank', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primaryGreen,
              side: const BorderSide(color: AppColors.primaryGreen),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: const Size(0, 30),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFileCard(int idx, _UploadEntry item, List<dynamic> requirements) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final templates = ref.watch(templatesListProvider).asData?.value ?? [];
    DocumentTemplateModel? linkedTemplate;
    if (item.selectedRequirementId != null) {
      linkedTemplate = templates
          .where((t) => t.isActive && t.requirementId == item.selectedRequirementId)
          .firstOrNull;
    }
    if (linkedTemplate == null && item.selectedDocumentType != null && item.selectedDocumentType!.isNotEmpty) {
      final docName = item.selectedDocumentType!.toLowerCase().trim();
      linkedTemplate = templates
          .where((t) => t.isActive && (t.name.toLowerCase().contains(docName) || docName.contains(t.name.toLowerCase())))
          .firstOrNull;
    }
    final isDone = item.status == UploadStatus.done;
    final isError = item.status == UploadStatus.error;
    final isUploading = item.status == UploadStatus.uploading;

    Color borderColor = isDark ? AppColors.darkBorder : Colors.grey.shade200;
    if (isDone) borderColor = Colors.green.shade300;
    if (isError) borderColor = Colors.red.shade300;
    if (isUploading) borderColor = AppColors.primaryGreen;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDone
            ? Colors.green.withValues(alpha: isDark ? 0.15 : 0.04)
            : isError
                ? Colors.red.withValues(alpha: isDark ? 0.15 : 0.04)
                : (isDark ? AppColors.darkSurfaceCard : AppColors.surfaceWhite),
        borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // File icon
              Icon(
                _fileIcon(item.fileName),
                color: isDone
                    ? Colors.green
                    : isError
                        ? Colors.red
                        : AppColors.primaryGreen,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.fileName,
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          item.fileSize,
                          style: TextStyle(
                              fontSize: 11, color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary),
                        ),
                        if (!item.isIdentifying &&
                            item.selectedRequirementId != null &&
                            !isDone &&
                            !isError) ...[
                          Text(' · ',
                              style: TextStyle(color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary)),
                          const Icon(Icons.check_circle_outline,
                              size: 12, color: AppColors.primaryGreen),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              item.userOverridden ? 'Selected' : 'Auto-detected',
                              style: const TextStyle(
                                  fontSize: 11, color: AppColors.primaryGreen),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                        if (!item.isIdentifying && item.selectedRequirementId == null) ...[
                          Text(' · ',
                              style: TextStyle(color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary)),
                          Icon(
                            item.confidenceLevel == 'medium'
                                ? Icons.help_outline_rounded
                                : Icons.warning_amber_rounded,
                            size: 12,
                            color: Colors.orange,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              item.confidenceLevel == 'medium'
                                  ? 'Confirm suggestion below'
                                  : 'Not detected — select manually',
                              style: const TextStyle(fontSize: 11, color: Colors.orange),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              // Status icon / remove button
              if (isDone)
                const Icon(Icons.check_circle,
                    color: Colors.green, size: 22)
              else if (isError)
                const Icon(Icons.error_outline, color: Colors.red, size: 22)
              else if (!_isUploading)
                IconButton(
                  icon: Icon(Icons.close,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary, size: 20),
                  onPressed: () => setState(() => _entries.removeAt(idx)),
                  tooltip: 'Remove',
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
            ],
          ),

          // Progress bar (uploading)
          if (isUploading || isDone) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: item.status == UploadStatus.done ? 1.0 : item.progress,
                backgroundColor: isDark ? AppColors.darkSurface2 : Colors.grey.shade200,
                color: isDone ? Colors.green : AppColors.primaryGreen,
                minHeight: 5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              isDone
                  ? 'Upload complete'
                  : '${(item.progress * 100).toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 11,
                color: isDone ? Colors.green : AppColors.primaryGreen,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],

          // Error message
          if (isError && item.errorMessage != null) ...[
            const SizedBox(height: 6),
            Text(
              item.errorMessage!,
              style:
                  const TextStyle(fontSize: 12, color: Colors.red),
            ),
          ],

          // Document detection panel + requirement dropdown (pending state only)
          if (!isDone && !isError && !isUploading) ...[
            if (_isBatchByTypeMode) ...[
              const SizedBox(height: 10),
              _buildBatchStudentMatchPanel(item, isDark),
            ] else ...[
              if (item.hasIdentified || item.isIdentifying) ...[
                const SizedBox(height: 10),
                _buildDetectionPanel(item, requirements, isDark),
              ],
              const SizedBox(height: 10),
              _buildRequirementDropdown(idx, item, requirements),
              if (linkedTemplate != null) ...[
                const SizedBox(height: 8),
                _buildTemplateBanner(linkedTemplate, isDark),
              ],
            ],
          ],
        ],
      ),
    );
  }

  String _detectionMethodLabel(String? method) {
    switch (method) {
      case 'pdf_text':
        return 'PDF Text';
      case 'ocr':
        return 'OCR';
      default:
        return 'Filename';
    }
  }

  String _matchSourceLabel(String? source) {
    switch (source) {
      case 'filename_lrn':
        return 'LRN in filename';
      case 'filename_name':
        return 'Name in filename';
      case 'ocr_lrn':
        return 'LRN in document';
      case 'ocr_name':
        return 'Name in document';
      case 'manual':
        return 'Selected manually';
      default:
        return 'Matched';
    }
  }

  Future<void> _pickStudentForEntry(_UploadEntry entry) async {
    final searchCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool loading = false;
    bool initialized = false;

    Future<void> runSearch(String query, StateSetter setDlgState) async {
      setDlgState(() => loading = true);
      try {
        final storage = const FlutterSecureStorage();
        final token = await storage.read(key: 'jwt_token');
        final dio = ApiConstants.createDio(BaseOptions(
          headers: {'Authorization': 'Bearer $token'},
        ));
        final res = await dio.get('/students', queryParameters: {
          if (query.trim().isNotEmpty) 'search': query.trim(),
          'limit': 15,
        });
        final list = (res.data['students'] as List<dynamic>? ?? [])
            .whereType<Map<String, dynamic>>()
            .toList();
        setDlgState(() {
          results = list;
          loading = false;
        });
      } catch (_) {
        setDlgState(() => loading = false);
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (!initialized) {
            initialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              runSearch('', setDlgState);
            });
          }
          return AlertDialog(
            title: Text(
              'Assign Student · ${entry.fileName}',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
            ),
            content: SizedBox(
              width: 420,
              height: 360,
              child: Column(
                children: [
                  AppTextField(
                    controller: searchCtrl,
                    hintText: 'Search by LRN or student name...',
                    prefixIcon: Icons.search,
                    showClearButton: true,
                    onChanged: (v) => runSearch(v, setDlgState),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator(color: AppColors.primaryGreen))
                        : results.isEmpty
                            ? const Center(child: Text('No matching students found.'))
                            : ListView.separated(
                                itemCount: results.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final s = results[i];
                                  final name = '${s['first_name'] ?? ''} ${s['last_name'] ?? ''}'.trim();
                                  final lrn = (s['lrn'] ?? '').toString();
                                  return ListTile(
                                    dense: true,
                                    title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                    subtitle: Text('LRN: $lrn', style: const TextStyle(fontSize: 11.5)),
                                    onTap: () {
                                      setState(() {
                                        entry.matchedStudentId = s['id'] as int;
                                        entry.matchedStudentLrn = lrn;
                                        entry.matchedStudentName = name;
                                        entry.studentMatchStatus = 'matched';
                                        entry.studentMatchSource = 'manual';
                                      });
                                      Navigator.of(ctx).pop();
                                    },
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('CLOSE'),
              ),
            ],
          );
        },
      ),
    );
    searchCtrl.dispose();
  }

  Widget _buildBatchStudentMatchPanel(_UploadEntry item, bool isDark) {
    if (item.isIdentifying) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primaryGreen),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Matching student from filename / content...',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (item.studentMatchStatus == 'matched' && item.matchedStudentId != null) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.primaryGreen.withValues(alpha: isDark ? 0.14 : 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.primaryGreen.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            const Icon(Icons.person_pin_circle_outlined, size: 18, color: AppColors.primaryGreen),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.matchedStudentName ?? 'Student #${item.matchedStudentId}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    'LRN: ${item.matchedStudentLrn ?? "—"} · ${_matchSourceLabel(item.studentMatchSource)}',
                    style: const TextStyle(fontSize: 11, color: AppColors.primaryGreen, fontWeight: FontWeight.w500),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => _pickStudentForEntry(item),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Change', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
      );
    }

    if (item.studentMatchStatus == 'ambiguous' && item.studentCandidates.isNotEmpty) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: isDark ? 0.14 : 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.help_outline_rounded, size: 16, color: Colors.orange),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Multiple students matched — pick the correct student:',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Colors.orange),
                  ),
                ),
                TextButton(
                  onPressed: () => _pickStudentForEntry(item),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Search', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: item.studentCandidates.map((c) {
                final fullName = (c['fullName'] ?? '').toString();
                final lrn = (c['lrn'] ?? '').toString();
                return ActionChip(
                  label: Text('$fullName ($lrn)', style: const TextStyle(fontSize: 11)),
                  onPressed: () {
                    setState(() {
                      item.matchedStudentId = c['id'] as int;
                      item.matchedStudentLrn = lrn;
                      item.matchedStudentName = fullName;
                      item.studentMatchStatus = 'matched';
                      item.studentMatchSource = 'manual';
                    });
                  },
                );
              }).toList(),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: isDark ? 0.12 : 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.person_search_outlined, size: 18, color: Colors.red),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'No student matched from filename or content',
              style: TextStyle(fontSize: 12, color: Colors.red, fontWeight: FontWeight.w500),
            ),
          ),
          OutlinedButton(
            onPressed: () => _pickStudentForEntry(item),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primaryGreen,
              side: const BorderSide(color: AppColors.primaryGreen),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Select Student', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _buildDetectionPanel(
      _UploadEntry item, List<dynamic> requirements, bool isDark) {
    if (item.isIdentifying) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurface2 : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isDark ? AppColors.darkBorder : Colors.grey.shade200,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.primaryGreen,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Identifying document...',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark
                      ? AppColors.darkTextSecondary
                      : AppColors.textSecondary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    final methodLabel = _detectionMethodLabel(item.detectionMethod);
    final isHigh = item.confidenceLevel == 'high';
    final isMedium = item.confidenceLevel == 'medium';
    final Color confColor = isHigh
        ? AppColors.primaryGreen
        : (isMedium ? Colors.orange : Colors.grey);
    final String confText = isHigh
        ? 'High confidence (${item.confidence}%)'
        : (isMedium
            ? 'Medium confidence (${item.confidence}%)'
            : (item.confidence > 0
                ? 'Low confidence (${item.confidence}%)'
                : 'Low confidence'));

    final bool isVerified = item.identityStatus == 'verified';
    final bool isMismatch = item.identityStatus == 'mismatch';
    final bool isMatchedUnselected = item.identityStatus == 'matched_unselected';

    final Color idColor = isVerified
        ? AppColors.primaryGreen
        : (isMismatch
            ? Colors.red
            : (isMatchedUnselected ? Colors.blue : Colors.grey));
    final String idBadgeText = isVerified
        ? 'Verified'
        : (isMismatch
            ? 'Mismatch'
            : (isMatchedUnselected ? 'Student Found' : 'Unverified'));

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isMismatch
            ? Colors.red.withValues(alpha: isDark ? 0.12 : 0.05)
            : (isDark ? AppColors.darkSurface2 : Colors.grey.shade50),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isMismatch
              ? Colors.red.withValues(alpha: 0.45)
              : (isDark ? AppColors.darkBorder : Colors.grey.shade200),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.document_scanner_outlined,
                size: 14,
                color: isDark
                    ? AppColors.darkTextSecondary
                    : AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                'Document Detection',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                  color: isDark
                      ? AppColors.darkTextPrimary
                      : AppColors.textPrimary,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  methodLabel,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primaryGreen,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _detectionChip(
                label: item.detectedRequirementName ?? 'No match',
                prefix: 'Detected: ',
                color: confColor,
                isDark: isDark,
              ),
              _detectionChip(
                label: confText,
                color: confColor,
                isDark: isDark,
              ),
              _detectionChip(
                label: idBadgeText,
                prefix: 'Student: ',
                color: idColor,
                isDark: isDark,
              ),
            ],
          ),
          if (isMismatch && item.identityMessage != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline, size: 15, color: Colors.red),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      item.identityMessage!,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.red,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (isMatchedUnselected &&
              item.suggestedStudentLrn != null &&
              _matchedStudent == null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.blue.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                children: [
                  const Icon(Icons.person_search, size: 15, color: Colors.blue),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Detected: ${item.suggestedStudentName ?? ''} (${item.suggestedStudentLrn})',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.blue,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      _lrnController.text = item.suggestedStudentLrn!;
                    },
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Use Student',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (isMedium &&
              item.detectedRequirementId != null &&
              item.selectedRequirementId != item.detectedRequirementId) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                children: [
                  const Icon(Icons.lightbulb_outline,
                      size: 15, color: Colors.orange),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Suggested: ${item.detectedRequirementName ?? "Requirement"}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.orange,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      final match = requirements.cast<dynamic>().firstWhere(
                        (r) => r.id == item.detectedRequirementId,
                        orElse: () => null,
                      );
                      if (match != null) {
                        setState(() {
                          item.selectedRequirementId = match.id as int;
                          item.selectedDocumentType = match.name as String;
                        });
                      }
                    },
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.orange.shade800,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Confirm',
                      style:
                          TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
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

  Widget _detectionChip({
    required String label,
    String? prefix,
    required Color color,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        '${prefix ?? ''}$label',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Future<void> _showLearnedAliasesDialog() async {
    final storage = const FlutterSecureStorage();
    final token = await storage.read(key: 'jwt_token');
    final dio = ApiConstants.createDio(BaseOptions(
      headers: {'Authorization': 'Bearer $token'},
    ));

    List<dynamic> aliases = [];
    String? loadError;
    try {
      final res = await dio.get('/documents/identification-aliases');
      aliases = (res.data['aliases'] as List?) ?? [];
    } catch (e) {
      loadError = 'Failed to load learned rules.';
    }

    if (!mounted) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: isDark ? AppColors.darkSurfaceCard : Colors.white,
          title: const Row(
            children: [
              Icon(Icons.auto_awesome, color: AppColors.primaryGreen, size: 20),
              SizedBox(width: 8),
              Expanded(child: Text('Document Identification Rules')),
            ],
          ),
          content: SizedBox(
            width: 480,
            height: 360,
            child: loadError != null
                ? Center(child: Text(loadError))
                : aliases.isEmpty
                    ? const Center(child: Text('No learned rules yet.'))
                    : ListView.separated(
                        itemCount: aliases.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final a = aliases[i] as Map<String, dynamic>;
                          final isLearned = a['source'] == 'admin_learned';
                          final approved = (a['is_approved'] ?? 1) == 1;
                          return ListTile(
                            dense: true,
                            title: Text(
                              '"${a['alias']}" → ${a['requirement_name']}',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${isLearned ? "Learned from admin" : "System default"} • Used ${a['usage_count'] ?? 0}x',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Switch(
                                  value: approved,
                                  activeThumbColor: AppColors.primaryGreen,
                                  onChanged: (val) async {
                                    try {
                                      await dio.patch(
                                        '/documents/identification-aliases/${a['id']}',
                                        data: {'isApproved': val},
                                      );
                                      setDlgState(() {
                                        a['is_approved'] = val ? 1 : 0;
                                      });
                                    } catch (_) {}
                                  },
                                ),
                                if (isLearned)
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline,
                                        size: 18, color: Colors.red),
                                    onPressed: () async {
                                      try {
                                        await dio.delete(
                                          '/documents/identification-aliases/${a['id']}',
                                        );
                                        setDlgState(() {
                                          aliases.removeAt(i);
                                        });
                                      } catch (_) {}
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('CLOSE'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRequirementDropdown(
      int idx, _UploadEntry item, List<dynamic> requirements) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Build ID-based status sets from the per-student provider (accurate source)
    // Falls back to empty sets when no student is matched yet.
    Set<int> missingIds = {};
    Set<int> archivedIds = {};
    Set<int> completedIds = {};
    if (_matchedStudentId != null) {
      final mrAsync = ref.read(missingRequirementsProvider(_matchedStudentId!));
      mrAsync.whenData((mr) {
        missingIds = mr.missing.map((r) => r.id).toSet();
        archivedIds = {...mr.verified, ...mr.pending}
            .where((r) => r.documentStatus?.toLowerCase() == 'archived')
            .map((r) => r.id)
            .toSet();
        completedIds = {...mr.verified, ...mr.pending}
            .where((r) => r.documentStatus?.toLowerCase() != 'archived')
            .map((r) => r.id)
            .toSet();
      });
    }

    String tagFor(int id) {
      if (_matchedStudentId == null) return '';
      if (archivedIds.contains(id)) return ' \u2022 [Archived]';
      if (missingIds.contains(id)) return ' \u2022 [Needed]';
      if (completedIds.contains(id)) return ' \u2022 [Completed]';
      return ''; // not in student scope — no tag
    }

    // Filter requirements based on student grade
    List<dynamic> applicable = requirements;
    if (_matchedStudent != null) {
      bool hasJHS = false, hasSHS = false;
      if (_matchedStudent!.enrollments != null &&
          _matchedStudent!.enrollments!.isNotEmpty) {
        for (final e in _matchedStudent!.enrollments!) {
          if (e.gradeLevel <= 10) hasJHS = true;
          if (e.gradeLevel >= 11) hasSHS = true;
        }
      } else {
        hasJHS = hasSHS = true;
      }
      applicable = requirements.where((r) {
        if (item.selectedRequirementId != null && r.id == item.selectedRequirementId) {
          return true;
        }
        if (!hasJHS && r.category == 'JHS') return false;
        if (!hasSHS && r.category == 'SHS') return false;
        return true;
      }).toList();
    }

    final entries = <DropdownMenuEntry<int>>[];
    final jhs = applicable.where((r) => r.category == 'JHS').toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final shs = applicable.where((r) => r.category == 'SHS').toList()
      ..sort((a, b) => a.name.compareTo(b.name));

    if (jhs.isNotEmpty) {
      entries.add(const DropdownMenuEntry<int>(
        value: -1,
        label: 'Junior High School',
        enabled: false,
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll(Colors.teal),
          textStyle: WidgetStatePropertyAll(
              TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
        ),
      ));
      for (final r in jhs) {
        final maxF = (r is DocumentRequirementModel) ? r.maxFiles : 1;
        final limitHint = maxF > 1 ? ' (Max $maxF files)' : '';
        final statusTag = tagFor(r.id as int);
        entries.add(DropdownMenuEntry<int>(
          value: r.id as int,
          label: '${r.name}${r.isMandatory ? " *" : ""}$statusTag$limitHint',
        ));
      }
    }
    if (shs.isNotEmpty) {
      entries.add(const DropdownMenuEntry<int>(
        value: -2,
        label: 'Senior High School',
        enabled: false,
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll(Colors.purple),
          textStyle: WidgetStatePropertyAll(
              TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
        ),
      ));
      for (final r in shs) {
        final maxF = (r is DocumentRequirementModel) ? r.maxFiles : 1;
        final limitHint = maxF > 1 ? ' (Max $maxF files)' : '';
        final statusTag = tagFor(r.id as int);
        entries.add(DropdownMenuEntry<int>(
          value: r.id as int,
          label: '${r.name}${r.isMandatory ? " *" : ""}$statusTag$limitHint',
        ));
      }
    }

    return DropdownMenu<int>(
      key: ValueKey('dd_${idx}_${item.selectedRequirementId}'),
      initialSelection: item.selectedRequirementId,
      hintText: 'Select Document Type',
      expandedInsets: EdgeInsets.zero,
      menuHeight: 280,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? AppColors.darkSurface2 : AppColors.surfaceWhite,
        hintStyle: TextStyle(color: isDark ? AppColors.darkTextMuted : AppColors.textMuted),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
          borderSide: BorderSide(color: isDark ? AppColors.darkBorder : Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
          borderSide: BorderSide(color: isDark ? AppColors.darkBorder : Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
          borderSide:
              const BorderSide(color: AppColors.primaryGreen, width: 2),
        ),
      ),
      dropdownMenuEntries: entries,
      onSelected: (val) {
        if (val == null || val < 0) return;
        final req = requirements.firstWhere((r) => r.id == val);
        setState(() {
          item.userOverridden = true;
          item.selectedRequirementId = val;
          item.selectedDocumentType = req.name as String;
        });
      },
    );
  }


  Widget _buildStudentRequirementsStrip(List<dynamic> requirements, bool isDark) {
    if (_matchedStudent == null) return const SizedBox.shrink();

    final studentId = _matchedStudentId;
    if (studentId == null) return const SizedBox.shrink();

    // Use per-student missingRequirementsProvider for accurate status
    final missingAsync = ref.watch(missingRequirementsProvider(studentId));

    return missingAsync.when(
      loading: () => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurface2 : AppColors.pageBackground,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: isDark ? AppColors.darkBorder : Colors.grey.shade300),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 14, height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primaryGreen),
            ),
            const SizedBox(width: 8),
            Text(
              'Loading requirements…',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
      error: (e, _) => const SizedBox.shrink(),
      data: (mr) {
        // Categorize using the rich per-student MissingRequirements data
        final needList = mr.missing; // truly missing
        final archivedList = [...mr.verified, ...mr.pending]
            .where((r) => r.documentStatus?.toLowerCase() == 'archived')
            .toList();
        final completedList = [...mr.verified, ...mr.pending]
            .where((r) => r.documentStatus?.toLowerCase() != 'archived')
            .toList();

        final totalAll = needList.length + archivedList.length + completedList.length;
        final completedCount = completedList.length;

        if (totalAll == 0) return const SizedBox.shrink();

        return _PulsingBorderContainer(
          isDark: isDark,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Collapsible header ──
              InkWell(
                onTap: () => setState(() => _requirementsExpanded = !_requirementsExpanded),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.assignment_outlined,
                        size: 15,
                        color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Requirements — $completedCount / $totalAll Completed',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: isDark ? AppColors.darkTextPrimary : AppColors.textPrimary,
                          ),
                        ),
                      ),
                      Icon(
                        _requirementsExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),

              // ── Expandable body ──
              AnimatedCrossFade(
                firstChild: const SizedBox.shrink(),
                secondChild: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (needList.isNotEmpty) ...[
                        const Divider(height: 1),
                        const SizedBox(height: 8),
                        // Separate mandatory vs optional needed
                        _buildChipGroup(
                          label: 'NEEDED — MANDATORY:',
                          labelColor: isDark ? Colors.red.shade300 : Colors.red.shade700,
                          chips: needList.where((r) => r.isMandatory).toList(),
                          chipColor: Colors.red,
                          icon: Icons.error_outline_rounded,
                          isDark: isDark,
                        ),
                        _buildChipGroup(
                          label: 'NEEDED — OPTIONAL:',
                          labelColor: isDark ? Colors.orange.shade300 : Colors.orange.shade700,
                          chips: needList.where((r) => !r.isMandatory).toList(),
                          chipColor: Colors.orange,
                          icon: Icons.warning_amber_rounded,
                          isDark: isDark,
                        ),
                      ],
                      if (archivedList.isNotEmpty)
                        _buildChipGroup(
                          label: 'ARCHIVED (Submit new copy):',
                          labelColor: isDark ? Colors.blueGrey.shade300 : Colors.blueGrey.shade600,
                          chips: archivedList,
                          chipColor: Colors.blueGrey,
                          icon: Icons.archive_outlined,
                          isDark: isDark,
                        ),
                      if (completedList.isNotEmpty)
                        _buildChipGroup(
                          label: 'COMPLETED ON FILE:',
                          labelColor: isDark ? Colors.teal.shade300 : AppColors.primaryGreen,
                          chips: completedList,
                          chipColor: AppColors.primaryGreen,
                          icon: Icons.check_circle_outline,
                          isDark: isDark,
                        ),
                    ],
                  ),
                ),
                crossFadeState: _requirementsExpanded
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                duration: const Duration(milliseconds: 200),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Generic chip group builder used inside the requirements strip.
  Widget _buildChipGroup({
    required String label,
    required Color labelColor,
    required List<DocumentRequirementModel> chips,
    required Color chipColor,
    required IconData icon,
    required bool isDark,
  }) {
    if (chips.isEmpty) return const SizedBox.shrink();
    final borderColor = isDark ? AppColors.darkBorder : Colors.grey.shade300;
    final bgColor = isDark ? AppColors.darkSurface2 : Colors.white;
    final textColor = isDark ? AppColors.darkTextPrimary : AppColors.textPrimary;
    final muteColor = isDark ? AppColors.darkTextMuted : AppColors.textMuted;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: labelColor,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: chips.map((r) {
            final levelTag = r.category == 'JHS' ? 'JHS' : 'SHS';
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: borderColor),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Status icon — only colored element
                  Icon(icon, size: 12, color: chipColor),
                  const SizedBox(width: 5),
                  // JHS/SHS badge — muted grey
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                    decoration: BoxDecoration(
                      color: isDark ? Colors.white10 : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(3),
                      border: Border.all(color: borderColor),
                    ),
                    child: Text(
                      levelTag,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: muteColor,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      r.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: textColor,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      ],
    );
  }


  Widget _buildActionRow() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final doneCnt = _entries.where((e) => e.status == UploadStatus.done).length;
    final totalCnt = _entries.length;
    final pendingCnt =
        _entries.where((e) => e.status == UploadStatus.pending).length;

    return Builder(builder: (ctx) {
      final isSmall = MediaQuery.sizeOf(ctx).width < 600;
      return Column(
        children: [
          if (doneCnt > 0 && totalCnt > doneCnt)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                '$doneCnt / $totalCnt uploaded',
                style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.primaryGreen,
                    fontWeight: FontWeight.w600),
              ),
            ),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: isSmall ? WrapAlignment.center : WrapAlignment.end,
              spacing: AppSizes.p16,
              runSpacing: AppSizes.p16,
              children: [
                TextButton(
                  onPressed: _isUploading
                      ? null
                      : () => setState(() {
                            _entries = [];
                            _currentStep = 0;
                            widget.stepNotifier?.value = _currentStep;
                          }),
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          vertical: 16, horizontal: 24)),
                  child: Text('START OVER',
                      style: TextStyle(
                          color: isDark ? AppColors.darkTextSecondary : AppColors.textSecondary,
                          fontWeight: FontWeight.bold)),
                ),
                SizedBox(
                  width: isSmall ? double.infinity : 220,
                  child: PrimaryButton(
                    label: _isBatchByTypeMode
                        ? (() {
                            final matchedPending = _entries
                                .where((e) =>
                                    e.status == UploadStatus.pending &&
                                    e.matchedStudentId != null)
                                .length;
                            return matchedPending > 0
                                ? 'SAVE MATCHED ($matchedPending)'
                                : 'SAVE MATCHED';
                          })()
                        : (pendingCnt > 1
                            ? 'UPLOAD $pendingCnt FILES'
                            : 'UPLOAD'),
                    isLoading: _isUploading,
                    onPressed:
                        _entries.isEmpty || _isUploading ? null : () => _startUpload(),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _buildDoneBanner() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final errorCnt = _entries.where((e) => e.status == UploadStatus.error).length;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: errorCnt > 0
                ? Colors.orange.withValues(alpha: 0.08)
                : Colors.green.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppSizes.radiusMedium),
            border: Border.all(
              color: errorCnt > 0
                  ? Colors.orange.shade300
                  : Colors.green.shade300,
            ),
          ),
          child: Row(
            children: [
              Icon(
                errorCnt > 0
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle,
                color: errorCnt > 0 ? Colors.orange : Colors.green,
                size: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  errorCnt > 0
                      ? '${_entries.length - errorCnt} uploaded, $errorCnt failed.'
                      : 'All ${_entries.length} file(s) uploaded successfully!',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: errorCnt > 0
                        ? (isDark ? Colors.orange.shade300 : Colors.orange.shade800)
                        : (isDark ? Colors.green.shade300 : Colors.green.shade800),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryGreen,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSizes.radiusMedium)),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('DONE', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }

  // ── Helpers ──────────────────────────────────────────────────
  IconData _fileIcon(String fileName) {
    final ext = fileName.split('.').last.toLowerCase();
    if (ext == 'pdf') return Icons.picture_as_pdf_rounded;
    if (['jpg', 'jpeg', 'png'].contains(ext)) return Icons.image_rounded;
    return Icons.insert_drive_file_rounded;
  }

}


class _PulsingBorderContainer extends StatefulWidget {
  final Widget child;
  final bool isDark;
  const _PulsingBorderContainer({
    required this.child,
    required this.isDark,
  });

  @override
  State<_PulsingBorderContainer> createState() => _PulsingBorderContainerState();
}

class _PulsingBorderContainerState extends State<_PulsingBorderContainer>
    with SingleTickerProviderStateMixin {
  late AnimationController _animCtrl;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.25, end: 0.85).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _animCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulseAnim,
      builder: (context, child) {
        final alpha = _pulseAnim.value;
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: widget.isDark ? AppColors.darkSurface2 : AppColors.pageBackground,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: AppColors.primaryGreen.withValues(alpha: alpha),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: AppColors.primaryGreen.withValues(alpha: alpha * 0.25),
                blurRadius: 6,
                spreadRadius: 0.5,
              ),
            ],
          ),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

