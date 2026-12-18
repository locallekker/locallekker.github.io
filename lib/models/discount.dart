import '../core/utils/deal_pricing.dart';
import 'restaurant_deal.dart';

class ItemDealQuote {
  final double regularTotal;
  final double savings;
  final double total;

  const ItemDealQuote({
    required this.regularTotal,
    required this.savings,
    required this.total,
  });
}

class Discount {
  /// Admin-only deal that sends members to the partner's website.
  static const String websiteRedirectType = 'website_redirect';

  /// Admin-only deal (Locally Active category) that sends members to an
  /// external booking page (e.g. Playtomic) stored in custom_data.
  static const String bookingRedirectType = 'booking_redirect';

  final String id;
  final String trustedPartnerId;
  final String name;
  final String description;
  final String itemName;
  final double itemPrice;
  final double percentage;
  final double? fixedAmount;
  final String
  dealType; // standard | bill_discount | once_off | weight | buy_get | percent_item
  final Map<String, dynamic>? customData; // type-specific payload
  final bool
  requiresManualPrice; // when true the partner supplies the price at approval
  final bool isActive;
  final bool isWeightBased;
  final bool isBillDiscount;
  final bool isOnceOff;
  final Map<String, dynamic>? billDiscountData;
  final String? imageUrl;
  final Map<String, dynamic>? scheduleData;
  final String dealCategory;
  final bool offersDelivery;
  final String? termsRevision;
  final String? databaseUpdatedAt;
  final String? city; // City where this deal is available
  final DateTime createdAt;
  final DateTime updatedAt;

  Discount({
    required this.id,
    required this.trustedPartnerId,
    required this.name,
    required this.description,
    required this.itemName,
    required this.itemPrice,
    required this.percentage,
    this.fixedAmount,
    this.dealType = 'standard',
    this.customData,
    this.requiresManualPrice = false,
    required this.isActive,
    this.isWeightBased = false,
    this.isBillDiscount = false,
    this.isOnceOff = false,
    this.billDiscountData,
    this.imageUrl,
    this.scheduleData,
    this.dealCategory = 'Other',
    this.offersDelivery = false,
    this.termsRevision,
    this.databaseUpdatedAt,
    this.city,
    required this.createdAt,
    required this.updatedAt,
  });

  factory Discount.fromJson(Map<String, dynamic> json) {
    return Discount(
      id: (json['id'] as String?) ?? '',
      trustedPartnerId: (json['trusted_partner_id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Unnamed Deal',
      description: (json['description'] as String?) ?? '',
      itemName: (json['item_name'] as String?) ?? 'Item',
      itemPrice: (json['item_price'] as num?)?.toDouble() ?? 0.0,
      percentage: (json['percentage'] as num?)?.toDouble() ?? 0.0,
      fixedAmount: json['fixed_amount'] != null
          ? (json['fixed_amount'] as num).toDouble()
          : null,
      dealType: (json['deal_type'] as String?) ?? 'standard',
      customData: json['custom_data'] != null
          ? Map<String, dynamic>.from(
              json['custom_data'] as Map<String, dynamic>,
            )
          : null,
      requiresManualPrice: (json['requires_manual_price'] as bool?) ?? false,
      isActive: (json['is_active'] as bool?) ?? true,
      isWeightBased: (json['is_weight_based'] as bool?) ?? false,
      isBillDiscount: (json['is_bill_discount'] as bool?) ?? false,
      isOnceOff: (json['is_once_off'] as bool?) ?? false,
      billDiscountData: json['bill_discount_data'] as Map<String, dynamic>?,
      imageUrl: json['image_url'] as String?,
      scheduleData: json['schedule_data'] as Map<String, dynamic>?,
      dealCategory: (json['deal_category'] as String?) ?? 'Other',
      offersDelivery: (json['offers_delivery'] as bool?) ?? false,
      termsRevision: json['terms_revision'] as String?,
      databaseUpdatedAt: json['updated_at'] as String?,
      city: json['city'] as String?,
      createdAt: DateTime.parse(
        (json['created_at'] as String?) ??
            DateTime.now().toUtc().toIso8601String(),
      ),
      updatedAt: DateTime.parse(
        (json['updated_at'] as String?) ??
            DateTime.now().toUtc().toIso8601String(),
      ),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'trusted_partner_id': trustedPartnerId,
      'name': name,
      'description': description,
      'item_name': itemName,
      'item_price': itemPrice,
      'percentage': percentage,
      'fixed_amount': fixedAmount,
      'deal_type': dealType,
      'custom_data': customData,
      'requires_manual_price': requiresManualPrice,
      'is_active': isActive,
      'is_weight_based': isWeightBased,
      'is_bill_discount': isBillDiscount,
      'is_once_off': isOnceOff,
      'bill_discount_data': billDiscountData,
      'image_url': imageUrl,
      'schedule_data': scheduleData,
      'deal_category': dealCategory,
      'offers_delivery': offersDelivery,
      'terms_revision': termsRevision,
      'city': city,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
    };
  }

  bool get isBuyGet {
    final type = dealType.trim().toLowerCase();
    return type == 'buy_get' || type == 'buyget';
  }

  bool get isPercentItem {
    final type = dealType.trim().toLowerCase();
    return type == 'percent_item' || type == 'percentitem';
  }

  bool get isQualifyingGift =>
      isBuyGet && customData?['pricing_model'] == 'qualifying_gift_v1';

  double? get minimumSpend =>
      (customData?['minimum_spend'] as num?)?.toDouble();

  bool get requiresPartnerPrice =>
      (isPercentItem && requiresManualPrice) ||
      (isQualifyingGift &&
          (minimumSpend != null ||
              (customData?['buy_item_price'] as num?) == null));

  String get qualifyingGiftPriceDisplay {
    final price = minimumSpend ?? (requiresPartnerPrice ? null : dealPrice);
    final purchase = price == null
        ? 'Partner confirms price'
        : 'R${price.toStringAsFixed(2)}';
    final giftName = customData?['free_item_name'] as String;
    final gift = savings > 0
        ? '+ $giftName valued at R${savings.toStringAsFixed(2)}'
        : '+ $giftName';
    return '$purchase $gift';
  }

  String get percentageDisplay => formatPercentage(percentage);

  /// Item sold at its normal price, with delivery included at no charge.
  bool get isFreeDelivery {
    final type = dealType.trim().toLowerCase();
    return type == 'free_delivery' || type == 'freedelivery';
  }

  bool get isWebsiteRedirect =>
      dealType.trim().toLowerCase() == websiteRedirectType;

  bool get isBookingRedirect =>
      dealType.trim().toLowerCase() == bookingRedirectType;

  String? get bookingUrl => customData?['booking_url'] as String?;

  bool get isRestaurantDeal => RestaurantDealType.isRestaurantKey(dealType);

  RestaurantDealType? get restaurantType => RestaurantDealType.fromKey(dealType);

  RestaurantDealConfig? get restaurantConfig {
    final type = restaurantType;
    return type == null ? null : RestaurantDealConfig(type, customData);
  }

  double get buyGetRegularPrice {
    final buyPrice =
        (customData?['buy_item_price'] as num?)?.toDouble() ?? itemPrice;
    final freeValue =
        (customData?['free_item_value'] as num?)?.toDouble() ?? fixedAmount ?? 0;
    return buyPrice + freeValue;
  }

  double get dealPrice {
    // Type-aware pricing
    if (isBuyGet) {
      final totalPrice = customData?['total_price'];
      if (totalPrice is num) return totalPrice.toDouble();
      final buyPrice = customData?['buy_item_price'];
      if (buyPrice is num) return buyPrice.toDouble();
      // Fallback to itemPrice if customData not available
      return itemPrice;
    }

    if (isPercentItem && requiresManualPrice) {
      // Price is confirmed later by the partner.
      return 0.0;
    }

    if (fixedAmount != null && fixedAmount! > 0) {
      return itemPrice - fixedAmount!.clamp(0, itemPrice);
    } else {
      return itemPrice - percentageSavings(
        itemPrice,
        percentage.clamp(0, 100).toDouble(),
      );
    }
  }

  ItemDealQuote quoteItem(int quantity, {double? manualUnitPrice}) {
    if (isQualifyingGift) {
      final purchasePrice = requiresPartnerPrice
          ? manualUnitPrice
          : (customData?['buy_item_price'] as num?)?.toDouble();
      if (purchasePrice == null) {
        throw StateError('The partner must confirm the purchase price.');
      }
      final total = quantityPrice(purchasePrice, quantity: quantity);
      final giftValue =
          (customData?['free_item_value'] as num?)?.toDouble() ?? 0;
      final saving = quantityPrice(giftValue, quantity: quantity);
      return ItemDealQuote(
        regularTotal: ((total * 100).round() + (saving * 100).round()) / 100,
        savings: saving,
        total: total,
      );
    }
    final unitPrice = isBuyGet
        ? buyGetRegularPrice
        : isPercentItem && requiresManualPrice
            ? manualUnitPrice ?? 0
            : itemPrice;
    final divisor = isWeightBased ? 1000 : 1;
    final regularTotal = quantityPrice(unitPrice, quantity: quantity, divisor: divisor);
    final double calculatedSavings;
    if (isBuyGet) {
      calculatedSavings = quantityPrice(
        (unitPrice - dealPrice).clamp(0, double.infinity),
        quantity: quantity,
        divisor: divisor,
      );
    } else if (!(isPercentItem && requiresManualPrice) &&
        fixedAmount != null && fixedAmount! > 0) {
      calculatedSavings = quantityPrice(
        fixedAmount!.clamp(0, unitPrice),
        quantity: quantity,
        divisor: divisor,
      );
    } else {
      calculatedSavings = percentageSavings(
        unitPrice,
        percentage.clamp(0, 100).toDouble(),
        quantity: quantity,
        quantityDivisor: divisor,
      );
    }
    final saving = calculatedSavings.clamp(0.0, regularTotal);
    return ItemDealQuote(
      regularTotal: regularTotal,
      savings: saving,
      total: (regularTotal * 100 - saving * 100).round() / 100,
    );
  }

  double get savings {
    if (isBuyGet) {
      if (isQualifyingGift) {
        return (customData?['free_item_value'] as num?)?.toDouble() ?? 0;
      }
      return (buyGetRegularPrice - dealPrice).clamp(0, double.infinity);
    }

    if (isPercentItem && requiresManualPrice) {
      return 0.0;
    }

    return itemPrice - dealPrice;
  }

  String get discountDisplay {
    if (isWebsiteRedirect) {
      return 'Visit website';
    }

    if (isBookingRedirect) {
      return 'Book now';
    }

    final restaurant = restaurantConfig;
    if (restaurant != null) {
      return restaurant.headline;
    }
    if (isRestaurantDeal) {
      return 'Restaurant deal';
    }

    if (isFreeDelivery) {
      return 'Free delivery';
    }

    if (isBuyGet) {
      final buyName = customData?['buy_item_name'] ?? itemName;
      final freeName = customData?['free_item_name'] ?? 'bonus item';
      if (isQualifyingGift && minimumSpend != null) {
        return 'Spend R${minimumSpend!.toStringAsFixed(2)} or more and get $freeName';
      }
      return 'Buy $buyName get $freeName';
    }

    if (isPercentItem) {
      return requiresManualPrice
          ? '$percentageDisplay% off (partner confirms price)'
          : '$percentageDisplay% off';
    }

    if (isBillDiscount && billDiscountData?['isPercentage'] == true) {
      return '$percentageDisplay% off';
    }

    if (fixedAmount != null && fixedAmount! > 0) {
      return 'R${fixedAmount!.toStringAsFixed(2)} off';
    } else {
      return '$percentageDisplay% off';
    }
  }
}
