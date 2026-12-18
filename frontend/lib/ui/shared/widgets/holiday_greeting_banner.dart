import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/utils/philippine_holiday_service.dart';

/// Compact holiday pill displayed on the Login screen when today is a Philippine holiday.
class HolidayGreetingPill extends StatelessWidget {
  final DateTime? dateOverride;
  final bool compact;
  final bool onBrandSurface;

  const HolidayGreetingPill({
    super.key,
    this.dateOverride,
    this.compact = false,
    this.onBrandSurface = false,
  });

  @override
  Widget build(BuildContext context) {
    final holiday = PhilippineHolidayService.getHolidayForDate(dateOverride);
    if (holiday == null) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = onBrandSurface
        ? Colors.white.withValues(alpha: 0.16)
        : holiday.primaryAccent.withValues(alpha: isDark ? 0.18 : 0.10);
    final borderColor = onBrandSurface
        ? Colors.white.withValues(alpha: 0.30)
        : holiday.primaryAccent.withValues(alpha: isDark ? 0.40 : 0.28);
    final iconColor = onBrandSurface ? Colors.white : holiday.primaryAccent;
    final textColor =
        (onBrandSurface || isDark) ? Colors.white : holiday.primaryAccent;

    return Container(
      margin: EdgeInsets.only(top: compact ? 8 : 12),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 5 : 6,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            holiday.badgeIcon,
            size: compact ? 14 : 15,
            color: iconColor,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${holiday.greeting} • ${holiday.name}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 11.5 : 12.5,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dismissible Dashboard banner showing today's Philippine holiday and classification
/// (e.g. Regular Holiday, Special Non-Working Day), remembered per date.
class HolidayGreetingBanner extends StatefulWidget {
  final DateTime? dateOverride;

  const HolidayGreetingBanner({
    super.key,
    this.dateOverride,
  });

  @override
  State<HolidayGreetingBanner> createState() => _HolidayGreetingBannerState();
}

class _HolidayGreetingBannerState extends State<HolidayGreetingBanner> {
  bool _dismissed = false;
  bool _loaded = false;

  String _prefKey(DateTime d) =>
      'dismissed_holiday_banner_${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  DateTime get _effectiveDate =>
      widget.dateOverride ?? PhilippineHolidayService.debugDateOverride ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _loadDismissedState();
  }

  Future<void> _loadDismissedState() async {
    final holiday = PhilippineHolidayService.getHolidayForDate(_effectiveDate);
    if (holiday == null) {
      if (mounted) setState(() => _loaded = true);
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final dismissed = prefs.getBool(_prefKey(_effectiveDate)) ?? false;
      if (mounted) {
        setState(() {
          _dismissed = dismissed;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _dismiss() async {
    setState(() => _dismissed = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKey(_effectiveDate), true);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final holiday = PhilippineHolidayService.getHolidayForDate(_effectiveDate);
    if (holiday == null) return const SizedBox.shrink();

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 220);
    final isVisible = _loaded && !_dismissed;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => SizeTransition(
        sizeFactor: animation,
        alignment: Alignment.topCenter,
        child: FadeTransition(
          opacity: animation,
          child: child,
        ),
      ),
      child: !isVisible
          ? const SizedBox.shrink(key: ValueKey('holiday_banner_hidden'))
          : Container(
              key: const ValueKey('holiday_banner_visible'),
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    holiday.primaryAccent.withValues(alpha: isDark ? 0.22 : 0.11),
                    holiday.secondaryAccent.withValues(alpha: isDark ? 0.14 : 0.06),
                  ],
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: holiday.primaryAccent.withValues(alpha: isDark ? 0.42 : 0.25),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [holiday.primaryAccent, holiday.secondaryAccent],
                      ),
                    ),
                    child: Icon(holiday.badgeIcon, size: 18, color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          holiday.greeting,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                          ),
                        ),
                        Text(
                          'Today is ${holiday.name}',
                          style: TextStyle(
                            fontSize: 13,
                            color: onSurface.withValues(alpha: 0.78),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: holiday.primaryAccent.withValues(alpha: isDark ? 0.28 : 0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            holiday.categoryLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : holiday.primaryAccent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _dismiss,
                    tooltip: 'Dismiss for today',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
