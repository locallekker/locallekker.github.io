import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import 'category_entry_banner.dart';
import 'fresh_local_banner.dart';
import 'local_eats_banner.dart';
import 'local_sips_banner.dart';
import 'locally_active_banner.dart';
import 'partners_banner.dart';

/// Member-home entry row: Partners is always shown, with Fresh & Local,
/// Local Sips and Locally Active joining it only when qualifying partners
/// exist. One banner fills the full width, others split it evenly.
class MemberCategoryBannerRow extends StatelessWidget {
  final VoidCallback onTapPartners;
  final int partnerCount;
  final int dealCount;

  final bool showFreshLocal;
  final VoidCallback onTapFreshLocal;
  final int freshNewDeals;
  final int freshPartnerCount;
  final int freshDealCount;

  final bool showLocalSips;
  final VoidCallback onTapLocalSips;
  final int sipsNewDeals;
  final int sipsPartnerCount;
  final int sipsDealCount;

  final bool showLocalEats;
  final VoidCallback onTapLocalEats;
  final int eatsNewDeals;
  final int eatsPartnerCount;
  final int eatsDealCount;

  final bool showLocallyActive;
  final VoidCallback onTapLocallyActive;
  final int activeNewDeals;
  final int activePartnerCount;
  final int activeDealCount;
  final bool dense;
  final VoidCallback? onTapDeals;

  const MemberCategoryBannerRow({
    super.key,
    required this.onTapPartners,
    this.partnerCount = 0,
    this.dealCount = 0,
    this.showFreshLocal = false,
    required this.onTapFreshLocal,
    this.freshNewDeals = 0,
    this.freshPartnerCount = 0,
    this.freshDealCount = 0,
    this.showLocalSips = false,
    required this.onTapLocalSips,
    this.sipsNewDeals = 0,
    this.sipsPartnerCount = 0,
    this.sipsDealCount = 0,
    this.showLocalEats = false,
    required this.onTapLocalEats,
    this.eatsNewDeals = 0,
    this.eatsPartnerCount = 0,
    this.eatsDealCount = 0,
    this.showLocallyActive = false,
    required this.onTapLocallyActive,
    this.activeNewDeals = 0,
    this.activePartnerCount = 0,
    this.activeDealCount = 0,
    this.dense = false,
    this.onTapDeals,
  });

  @override
  Widget build(BuildContext context) {
    final compact =
        showFreshLocal || showLocalSips || showLocalEats || showLocallyActive;

    final banners = <Widget>[
      if (onTapDeals != null)
        CategoryEntryBanner(
          onTap: onTapDeals!,
          title: 'Find Deals',
          subtitle: 'Browse all offers',
          icon: Icons.local_offer_outlined,
          gradientColors: const [AppColors.sunYellow, Color(0xFF956400)],
          shadowColor: const Color(0xFF956400),
          partnerCount: partnerCount,
          dealCount: dealCount,
          compact: true,
        ),
      PartnersBanner(
        onTap: onTapPartners,
        partnerCount: partnerCount,
        dealCount: dealCount,
        compact: compact || dense,
      ),
      if (showFreshLocal)
        FreshLocalBanner(
          onTap: onTapFreshLocal,
          newDealCount: freshNewDeals,
          partnerCount: freshPartnerCount,
          dealCount: freshDealCount,
          compact: true,
        ),
      if (showLocalSips)
        LocalSipsBanner(
          onTap: onTapLocalSips,
          newDealCount: sipsNewDeals,
          partnerCount: sipsPartnerCount,
          dealCount: sipsDealCount,
          compact: true,
        ),
      if (showLocalEats)
        LocalEatsBanner(
          onTap: onTapLocalEats,
          newDealCount: eatsNewDeals,
          partnerCount: eatsPartnerCount,
          dealCount: eatsDealCount,
          compact: true,
        ),
      if (showLocallyActive)
        LocallyActiveBanner(
          onTap: onTapLocallyActive,
          newDealCount: activeNewDeals,
          partnerCount: activePartnerCount,
          dealCount: activeDealCount,
          compact: true,
        ),
    ];

    if (banners.length == 1 && !dense) return banners.first;

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = dense || constraints.maxWidth < 620
            ? 2
            : (banners.length > 4 ? 3 : banners.length);
        final rows = (banners.length + columns - 1) ~/ columns;
        final screenHeight = MediaQuery.sizeOf(context).height;
        final rowHeight = dense
            ? (screenHeight >= 800
                      ? 108.0
                      : screenHeight >= 700
                      ? 80.0
                      : 56.0) *
                  MediaQuery.textScalerOf(
                    context,
                  ).scale(1).clamp(1.0, double.infinity)
            : 132.0;

        return SizedBox(
          height: rows * rowHeight + (rows - 1) * 8.0,
          child: Column(
            children: [
              for (var row = 0; row < rows; row++) ...[
                if (row > 0) const SizedBox(height: 8),
                Expanded(
                  child: Row(
                    children: [
                      for (var column = 0; column < columns; column++) ...[
                        if (column > 0) const SizedBox(width: 8),
                        if (row * columns + column < banners.length)
                          Expanded(child: banners[row * columns + column]),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
