part of 'upload_ocr_modal.dart';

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

