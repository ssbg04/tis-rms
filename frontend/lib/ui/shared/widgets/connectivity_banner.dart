import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../providers/connected_users_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/document_provider.dart';
import '../../providers/notification_provider.dart';
import '../../providers/student_provider.dart';

/// Wraps the main authenticated layout with a non-blocking floating banner
/// whenever the server connection drops or reconnects, and automatically
/// refreshes active data providers when connectivity is restored.
class ConnectivityBannerWrapper extends ConsumerStatefulWidget {
  final Widget child;

  const ConnectivityBannerWrapper({
    super.key,
    required this.child,
  });

  @override
  ConsumerState<ConnectivityBannerWrapper> createState() =>
      _ConnectivityBannerWrapperState();
}

class _ConnectivityBannerWrapperState
    extends ConsumerState<ConnectivityBannerWrapper> {
  bool _showRestoredToast = false;
  bool _isRetrying = false;
  Timer? _restoredTimer;

  @override
  void dispose() {
    _restoredTimer?.cancel();
    super.dispose();
  }

  void _refreshActiveProviders() {
    ref.invalidate(dashboardDataProvider);
    ref.invalidate(dashboardKpisProvider);
    ref.invalidate(dashboardNeedsAttentionProvider);
    ref.invalidate(studentPageProvider);
    ref.invalidate(documentPageProvider);
    ref.invalidate(studentFoldersProvider);
    ref.invalidate(notificationsProvider);
  }

  Future<void> _handleRetry() async {
    if (_isRetrying) return;
    setState(() => _isRetrying = true);
    try {
      await ref.read(heartbeatServiceProvider).checkNow();
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ServerConnectionStatus>(
      serverConnectionStatusProvider,
      (prev, next) {
        if ((prev == ServerConnectionStatus.offline ||
                prev == ServerConnectionStatus.reconnecting) &&
            next == ServerConnectionStatus.connected) {
          _refreshActiveProviders();
          _restoredTimer?.cancel();
          setState(() => _showRestoredToast = true);
          _restoredTimer = Timer(const Duration(milliseconds: 2600), () {
            if (mounted) setState(() => _showRestoredToast = false);
          });
        } else if (next != ServerConnectionStatus.connected &&
            _showRestoredToast) {
          _restoredTimer?.cancel();
          setState(() => _showRestoredToast = false);
        }
      },
    );

    final status = ref.watch(serverConnectionStatusProvider);
    final isVisible =
        status != ServerConnectionStatus.connected || _showRestoredToast;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final isDesktop =
        !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    final topOffset = isDesktop
        ? 42.0
        : MediaQuery.paddingOf(context).top + 8.0;

    final Color bgColor;
    final IconData icon;
    final String label;

    if (status == ServerConnectionStatus.offline) {
      bgColor = const Color(0xFFB91C1C);
      icon = Icons.cloud_off_rounded;
      label = 'Server unreachable — waiting for connection';
    } else if (status == ServerConnectionStatus.reconnecting) {
      bgColor = const Color(0xFFB45309);
      icon = Icons.sync_rounded;
      label = 'Reconnecting to TIS Server…';
    } else {
      bgColor = AppColors.primaryGreen;
      icon = Icons.cloud_done_rounded;
      label = 'Back online — data refreshed';
    }

    return Stack(
      children: [
        widget.child,
        Positioned(
          top: topOffset,
          left: 16,
          right: 16,
          child: IgnorePointer(
            ignoring: !isVisible,
            child: AnimatedSlide(
              offset: isVisible ? Offset.zero : const Offset(0, -1.6),
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: isVisible ? 1.0 : 0.0,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                child: Center(
                  child: Material(
                    color: bgColor,
                    elevation: 3,
                    shadowColor: Colors.black.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(999),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (status == ServerConnectionStatus.reconnecting ||
                              _isRetrying)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          else
                            Icon(icon, size: 16, color: Colors.white),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (status == ServerConnectionStatus.offline) ...[
                            const SizedBox(width: 10),
                            InkWell(
                              onTap: _isRetrying ? null : _handleRetry,
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Text(
                                  'Retry',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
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
}
