part of 'add_student_modal.dart';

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
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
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
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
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
