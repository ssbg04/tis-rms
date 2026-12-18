part of 'settings_screen.dart';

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
