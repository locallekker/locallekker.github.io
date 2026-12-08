import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';

class GuestSignInBanner extends StatelessWidget {
  final VoidCallback onSignIn;
  final VoidCallback onDismiss;
  final bool compact;

  const GuestSignInBanner({
    super.key,
    required this.onSignIn,
    required this.onDismiss,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Material(
        color: AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Browse free',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                ),
              ),
              Expanded(
                flex: 2,
                child: TextButton(
                  onPressed: onSignIn,
                  child: const Text(
                    'Join / sign in',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close sign-in banner',
                onPressed: onDismiss,
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
        ),
      );
    }
    return Material(
      color: AppColors.primary.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Browse free. Join to save.',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  tooltip: 'Close sign-in banner',
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 4),
            FilledButton(
              onPressed: onSignIn,
              child: const Text('Sign up or sign in'),
            ),
          ],
        ),
      ),
    );
  }
}
