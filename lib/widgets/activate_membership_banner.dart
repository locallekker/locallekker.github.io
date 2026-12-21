import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../services/member_activation_service.dart';
import '../services/supabase_service.dart';

/// Slim, tappable reminder for signed-in members whose membership is not
/// live. Resolves its own visibility (hidden for guests, TP members and active
/// subscribers) and opens the subscription payment flow when tapped.
class ActivateMembershipBanner extends StatefulWidget {
  const ActivateMembershipBanner({
    super.key,
    this.compact = false,
    this.onDark = false,
    this.margin = EdgeInsets.zero,
    this.onReturn,
    this.promptLoader,
    this.onActivateTap,
    this.fallback,
  });

  /// Single-line layout for tight spaces.
  final bool compact;

  /// Translucent styling for use over the dark hero gradient.
  final bool onDark;

  final EdgeInsetsGeometry margin;

  /// Called after the payment flow is dismissed so hosts can refresh.
  final VoidCallback? onReturn;

  /// Overrides how the prompt kind is resolved (tests / hosts with state).
  final Future<MembershipPromptKind?> Function()? promptLoader;

  /// Overrides the tap action; receives the resolved kind.
  final Future<void> Function(MembershipPromptKind kind)? onActivateTap;

  /// Rendered in place of the banner when no reminder applies, so hosts can
  /// swap the reminder into an existing slot without changing layout height.
  final Widget? fallback;

  @override
  State<ActivateMembershipBanner> createState() =>
      _ActivateMembershipBannerState();
}

class _ActivateMembershipBannerState extends State<ActivateMembershipBanner> {
  MembershipPromptKind? _kind;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant ActivateMembershipBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.promptLoader != widget.promptLoader) _resolve();
  }

  Future<void> _resolve() async {
    final loader = widget.promptLoader ?? _defaultLoader;
    final kind = await loader();
    if (mounted) setState(() => _kind = kind);
  }

  Future<MembershipPromptKind?> _defaultLoader() async {
    final user = SupabaseService.instance.getCurrentUser();
    if (user == null) return null;
    return MemberActivationService().membershipPromptFor(user.id);
  }

  Future<void> _onTap() async {
    final kind = _kind;
    if (kind == null || _busy) return;
    setState(() => _busy = true);
    try {
      if (widget.onActivateTap != null) {
        await widget.onActivateTap!(kind);
      } else {
        await MemberActivationService().startActivation(
          context,
          isReactivation: kind == MembershipPromptKind.renew,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    widget.onReturn?.call();
    await _resolve();
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    if (kind == null) return widget.fallback ?? const SizedBox.shrink();

    final renew = kind == MembershipPromptKind.renew;
    final title = renew ? 'Renew your membership' : 'Activate your membership';
    final subtitle = renew
        ? 'Renew your subscription to reactivate your QR code and deal savings'
        : 'Complete your subscription to activate your membership and start saving';
    final cta = renew ? 'Renew' : 'Activate';

    final onDark = widget.onDark;
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.14)
        : AppColors.success.withValues(alpha: 0.10);
    final border = onDark
        ? Colors.white.withValues(alpha: 0.22)
        : AppColors.success.withValues(alpha: 0.35);
    final titleColor = onDark ? Colors.white : AppColors.textPrimary;
    final subtitleColor = onDark
        ? Colors.white.withValues(alpha: 0.85)
        : AppColors.textSecondary;
    final iconBg = onDark ? Colors.white : AppColors.success;
    final iconColor = onDark ? AppColors.success : Colors.white;

    final icon = Container(
      width: widget.compact ? 28 : 36,
      height: widget.compact ? 28 : 36,
      decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
      child: Icon(
        Icons.workspace_premium_rounded,
        size: widget.compact ? 16 : 20,
        color: iconColor,
      ),
    );

    final Widget trailing = widget.compact
        ? Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: onDark ? Colors.white : AppColors.success,
          )
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: onDark ? Colors.white : AppColors.success,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              cta,
              style: TextStyle(
                color: onDark ? AppColors.primary : Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          );

    return Padding(
      padding: widget.margin,
      child: Semantics(
        button: true,
        label: '$title. $subtitle',
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _busy ? null : _onTap,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: border),
              ),
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 8 : 12,
                vertical: widget.compact ? 5 : 10,
              ),
              child: Row(
                children: [
                  icon,
                  SizedBox(width: widget.compact ? 8 : 10),
                  Expanded(
                    child: widget.compact
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: titleColor,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  height: 1.15,
                                ),
                              ),
                              Text(
                                renew
                                    ? 'Renew subscription to reactivate'
                                    : 'Complete subscription to activate',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: subtitleColor,
                                  fontSize: 10.5,
                                  height: 1.15,
                                ),
                              ),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  color: titleColor,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: subtitleColor,
                                  fontSize: 12,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(width: 10),
                  trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
