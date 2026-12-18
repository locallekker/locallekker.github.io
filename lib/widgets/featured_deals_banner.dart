import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme/app_colors.dart';
import '../features/auth/deal_selection_page.dart';
import '../models/discount.dart';
import '../services/discount_service.dart';

class FeaturedDealsBanner extends StatefulWidget {
  final bool compact;

  const FeaturedDealsBanner({super.key, this.compact = false});

  @override
  State<FeaturedDealsBanner> createState() => _FeaturedDealsBannerState();
}

class _FeaturedDealsBannerState extends State<FeaturedDealsBanner> {
  static const _lastFeaturedDealKey = 'last_featured_deal_id';
  static const _rotationInterval = Duration(seconds: 6);

  final PageController _pageController = PageController();
  final DiscountService _discountService = DiscountService();

  List<_FeaturedDeal> _deals = [];
  Timer? _rotationTimer;
  int _currentPage = 0;
  bool _isLoading = true;
  bool _isOpeningDeal = false;
  String? _errorMessage;
  double get _cardHeight => widget.compact
      ? (MediaQuery.sizeOf(context).height >= 800 ? 180 : 140) *
            max(1.0, MediaQuery.textScalerOf(context).scale(1))
      : 224;

  @override
  void initState() {
    super.initState();
    _loadDeals();
  }

  @override
  void dispose() {
    _rotationTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadDeals() async {
    _rotationTimer?.cancel();
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final rows = await _discountService
          .getAllActiveDiscountsWithTrustedPartners(forceRefresh: true);

      final deals = rows.map((row) {
        final partnerData = row['trusted_partners'];
        final businessName = partnerData is Map
            ? partnerData['business_name']?.toString().trim()
            : null;
        return _FeaturedDeal(
          discount: Discount.fromJson(row),
          businessName: businessName == null || businessName.isEmpty
              ? 'Trusted local partner'
              : businessName,
        );
      }).toList()..shuffle(Random());

      if (deals.isNotEmpty) {
        final previousDealId = await _readLastFeaturedDealId();
        if (deals.length > 1 && deals.first.discount.id == previousDealId) {
          deals.add(deals.removeAt(0));
        }
        await _saveLastFeaturedDealId(deals.first.discount.id);
      }

      if (!mounted) return;
      setState(() {
        _deals = deals;
        _isLoading = false;
        _currentPage = 0;
      });
      _startRotation();
    } catch (error, stackTrace) {
      debugPrint('Failed to load featured deals: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Featured deals are temporarily unavailable.';
      });
    }
  }

  Future<String?> _readLastFeaturedDealId() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getString(_lastFeaturedDealKey);
    } catch (error, stackTrace) {
      debugPrint(
        'Could not read the previous featured deal: $error\n$stackTrace',
      );
      return null;
    }
  }

  Future<void> _saveLastFeaturedDealId(String dealId) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(_lastFeaturedDealKey, dealId);
      if (!saved) {
        debugPrint('Could not save the featured deal selection.');
      }
    } catch (error, stackTrace) {
      debugPrint(
        'Could not save the featured deal selection: $error\n$stackTrace',
      );
    }
  }

  void _startRotation() {
    _rotationTimer?.cancel();
    if (_deals.length < 2) return;

    _rotationTimer = Timer.periodic(_rotationInterval, (_) {
      if (!mounted || !_pageController.hasClients) return;
      final nextPage = (_currentPage + 1) % _deals.length;
      unawaited(
        _pageController.animateToPage(
          nextPage,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeInOut,
        ),
      );
    });
  }

  Future<void> _openDeal(Discount deal) async {
    if (_isOpeningDeal) return;
    _isOpeningDeal = true;
    _rotationTimer?.cancel();
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DealSelectionPage(initialDealId: deal.id),
        ),
      );
    } finally {
      _isOpeningDeal = false;
      if (mounted) _startRotation();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isLoading && _errorMessage == null && _deals.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const CustomPaint(
              size: Size(24, 24),
              painter: _SouthAfricanFlamePainter(),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.compact ? 'Featured deals' : 'Featured partner deals',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: widget.compact ? 14 : null,
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_deals.length > 1)
              Text(
                '${_currentPage + 1} / ${_deals.length}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        SizedBox(height: widget.compact ? 6 : 10),
        if (_isLoading)
          _buildLoadingCard()
        else if (_errorMessage != null)
          _buildErrorCard()
        else
          SizedBox(
            height: _cardHeight,
            child: PageView.builder(
              controller: _pageController,
              itemCount: _deals.length,
              onPageChanged: (page) => setState(() => _currentPage = page),
              itemBuilder: (context, index) =>
                  _buildDealCard(context, _deals[index]),
            ),
          ),
      ],
    );
  }

  Widget _buildLoadingCard() {
    return Container(
      height: _cardHeight,
      decoration: BoxDecoration(
        color: AppColors.primarySoft.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text('Finding offers from local partners...'),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorCard() {
    return Container(
      height: 150,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.primarySoft.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.storefront_outlined,
            color: AppColors.primary,
            size: 32,
          ),
          const SizedBox(width: 14),
          Expanded(child: Text(_errorMessage!)),
          IconButton(
            onPressed: _loadDeals,
            tooltip: 'Retry loading deals',
            icon: const Icon(Icons.refresh, color: AppColors.primary),
          ),
        ],
      ),
    );
  }

  Widget _buildDealCard(BuildContext context, _FeaturedDeal featuredDeal) {
    final deal = featuredDeal.discount;
    final savings = deal.savings;
    final discountLabel = deal.isPercentItem && deal.requiresManualPrice
        ? '${deal.percentageDisplay}% off selected item'
        : deal.discountDisplay;
    final showsAmountOff = !deal.isBuyGet && (deal.fixedAmount ?? 0) > 0;
    final categoryGradient = _categoryGradient(deal.dealCategory);

    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: InkWell(
        onTap: () => _openDeal(deal),
        borderRadius: BorderRadius.circular(20),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: categoryGradient),
                ),
              ),
              Positioned(
                right: 56,
                top: -50,
                child: Container(
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.06),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.all(widget.compact ? 8 : 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              deal.dealCategory.toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.7,
                              ),
                            ),
                          ),
                          SizedBox(height: widget.compact ? 4 : 8),
                          Text(
                            deal.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: widget.compact ? 14 : 18,
                              height: 1.15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          SizedBox(height: widget.compact ? 2 : 4),
                          Text(
                            featuredDeal.businessName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.86),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (widget.compact)
                            const Spacer()
                          else ...[
                            const SizedBox(height: 4),
                            Expanded(
                              child: Text(
                                deal.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.78),
                                  fontSize: 11,
                                  height: 1.25,
                                ),
                              ),
                            ),
                          ],
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: widget.compact ? 4 : 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              showsAmountOff
                                  ? discountLabel.replaceFirst('.00 off', ' off')
                                  : discountLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (savings > 0 && !showsAmountOff) ...[
                            SizedBox(height: widget.compact ? 2 : 4),
                            Text(
                              'Save R${savings.toStringAsFixed(2)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    _buildDealImage(deal.imageUrl),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  LinearGradient _categoryGradient(String category) {
    switch (category.trim().toLowerCase()) {
      case 'fresh & local':
      case 'grocery and necessities':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF7CB342), Color(0xFF4B7F1F), Color(0xFF2E5511)],
        );
      case 'local sips':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFA64253), Color(0xFF722F37), Color(0xFF3E141A)],
        );
      case 'locally active':
      case 'health and fitness':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0288D1), Color(0xFF01579B), Color(0xFF002C4D)],
        );
      case 'local eats':
      case 'food and drink':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF0643A), Color(0xFFB83227), Color(0xFF642218)],
        );
      case 'entertainment':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF7E57C2), Color(0xFF512DA8), Color(0xFF311B92)],
        );
      case 'retail':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFF8F00), Color(0xFFEF6C00), Color(0xFFBF360C)],
        );
      case 'beauty':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFD81B60), Color(0xFFAD1457), Color(0xFF880E4F)],
        );
      case 'home':
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF00897B), Color(0xFF00695C), Color(0xFF004D40)],
        );
      default:
        return AppColors.primaryGradient;
    }
  }

  Widget _buildDealImage(String? imageUrl) {
    final height = widget.compact ? _cardHeight - 24 : 142.0;
    final width = widget.compact ? height * 0.59 : 82.0;
    final fallback = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
      ),
      child: const Icon(
        Icons.storefront_rounded,
        color: Colors.white,
        size: 34,
      ),
    );

    if (imageUrl == null || imageUrl.trim().isEmpty) return fallback;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Image.network(
        imageUrl,
        width: width,
        height: height,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => fallback,
      ),
    );
  }
}

class _SouthAfricanFlamePainter extends CustomPainter {
  const _SouthAfricanFlamePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 24, 12),
      Paint()..color = const Color(0xFFDE3831),
    );
    canvas.drawRect(
      const Rect.fromLTWH(0, 12, 24, 12),
      Paint()..color = const Color(0xFF002395),
    );

    final fork = Path()
      ..moveTo(0, 0)
      ..lineTo(11, 8)
      ..lineTo(24, 8)
      ..lineTo(24, 16)
      ..lineTo(11, 16)
      ..lineTo(0, 24)
      ..close();
    canvas.drawPath(fork, Paint()..color = Colors.white);

    final triangle = Path()
      ..moveTo(0, 0)
      ..lineTo(13, 12)
      ..lineTo(0, 24)
      ..close();
    canvas.drawPath(triangle, Paint()..color = const Color(0xFFFFB612));

    final greenFork = Path()
      ..moveTo(0, 1)
      ..lineTo(11, 9.5)
      ..lineTo(24, 9.5)
      ..lineTo(24, 14.5)
      ..lineTo(11, 14.5)
      ..lineTo(0, 23)
      ..lineTo(0, 19)
      ..lineTo(9, 12)
      ..lineTo(0, 5)
      ..close();
    canvas.drawPath(greenFork, Paint()..color = const Color(0xFF007A4D));

    final blackTriangle = Path()
      ..moveTo(0, 6)
      ..lineTo(7.5, 12)
      ..lineTo(0, 18)
      ..close();
    canvas.drawPath(blackTriangle, Paint()..color = Colors.black);

    // Apply the original Material flame as an alpha mask for the flag.
    canvas.saveLayer(
      const Rect.fromLTWH(0, 0, 24, 24),
      Paint()..blendMode = BlendMode.dstIn,
    );
    final icon = Icons.local_fire_department;
    final mask = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: 24,
          height: 1,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    mask.paint(canvas, Offset.zero);
    mask.dispose();
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SouthAfricanFlamePainter oldDelegate) => false;
}

class _FeaturedDeal {
  final Discount discount;
  final String businessName;

  const _FeaturedDeal({required this.discount, required this.businessName});
}
