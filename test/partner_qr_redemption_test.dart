import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/models/discount.dart';
import 'package:local_lekker/models/restaurant_deal.dart';
import 'package:local_lekker/features/business/partner_qr_redemption_page.dart';
import 'package:local_lekker/services/partner_qr_redemption_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Discount discount({
  String id = 'deal-id',
  String name = 'Test deal',
  String type = 'standard',
  double itemPrice = 95,
  double percentage = 0,
  double? fixedAmount,
  bool isWeightBased = false,
  bool isBillDiscount = false,
  bool isOnceOff = false,
  bool requiresManualPrice = false,
  Map<String, dynamic>? customData,
  Map<String, dynamic>? billDiscountData,
  String? termsRevision,
}) =>
    Discount(
      id: id,
      trustedPartnerId: 'partner-id',
      name: name,
      description: '',
      itemName: 'Breakfast',
      itemPrice: itemPrice,
      percentage: percentage,
      fixedAmount: fixedAmount,
      dealType: type,
      customData: customData,
      requiresManualPrice: requiresManualPrice,
      isActive: true,
      isWeightBased: isWeightBased,
      isBillDiscount: isBillDiscount,
      isOnceOff: isOnceOff,
      billDiscountData: billDiscountData,
      termsRevision: termsRevision,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

class _DealService extends PartnerQrRedemptionService {
  _DealService(this.deals, SupabaseClient client) : super(client: client);

  final List<Discount> deals;

  @override
  Future<List<Discount>> getActiveDeals(String businessId) async => deals;
}

void main() {
  testWidgets('switching deals shows the selected deal and its own calculation',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    final service = _DealService([
      discount(
        id: 'menu',
        name: 'Sunday Lunch',
        type: RestaurantDealType.setMenu.key,
        customData: {'normal_price': 60, 'set_price': 40},
      ),
      discount(
        id: 'percent',
        name: '10% off Main Meals',
        type: RestaurantDealType.foodPercent.key,
        customData: {'percentage': 10},
      ),
    ], client);
    await tester.pumpWidget(MaterialApp(
      home: PartnerQrRedemptionPage(
        businessId: 'business',
        redemptionSessionId: 'session',
        member: const {'name': 'Member'},
        service: service,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sunday Lunch').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Bill total (before deal)'), '60');
    await tester.pumpAndSettle();
    expect(find.text('Selected deal'), findsOneWidget);
    expect(find.text('R 40.00'), findsOneWidget);
    expect(find.text('R 20.00'), findsOneWidget);

    await tester.tap(find.text('10% off Main Meals').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Bill total (before deal)'), '60');
    await tester.pumpAndSettle();
    expect(find.text('R 54.00'), findsOneWidget);
    expect(find.text('R 6.00'), findsOneWidget);
    expect(find.text('Number of set menus'), findsNothing);
  });

  test('QR redemption submits the revision displayed to the partner', () async {
    Map<String, dynamic>? requestBody;
    final client = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      httpClient: MockClient((request) async {
        requestBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          '"redemption-id"',
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    final currentDeal = discount(fixedAmount: 16, termsRevision: 'revision-one');
    final quote = PartnerQrRedemptionService.quote(
      deal: currentDeal,
      billTotal: 95,
    );
    await PartnerQrRedemptionService(client: client).completeRedemption(
      businessId: 'business',
      redemptionSessionId: 'session',
      deal: currentDeal,
      quote: quote,
      posTotal: quote.total,
      idempotencyKey: 'key',
      extrasAmount: 0,
      checkoutNotes: '',
    );
    expect((requestBody!['p_checkout'] as Map)['terms_revision'], 'revision-one');
  });

  test('simplified flow submits the computed total as the POS total', () async {
    Map<String, dynamic>? requestBody;
    final client = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      httpClient: MockClient((request) async {
        requestBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          '"redemption-id"',
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    final deal = discount(fixedAmount: 16);
    // The page auto-derives the bill as regular unit price × quantity and no
    // longer collects tip, extras, or a typed till total.
    final quote = PartnerQrRedemptionService.quote(
      deal: deal,
      billTotal: 95 * 2,
      quantity: 2,
    );
    await PartnerQrRedemptionService(client: client).completeRedemption(
      businessId: 'business',
      redemptionSessionId: 'session',
      deal: deal,
      quote: quote,
      posTotal: quote.total,
      idempotencyKey: 'key',
      extrasAmount: 0,
      checkoutNotes: '',
    );
    expect(requestBody!['p_pos_total'], quote.total);
    expect(requestBody!['p_pos_total'], 158);
  });

  group('Partner QR redemption calculator', () {
    test('qualifying gifts distinguish known and partner-confirmed prices', () {
      final known = discount(type: 'buy_get', itemPrice: 95, customData: {
        'pricing_model': 'qualifying_gift_v1',
        'buy_item_name': 'Coffee',
        'buy_item_price': 95,
        'free_item_name': 'Cake',
      });
      expect(known.requiresPartnerPrice, isFalse);
      expect(known.quoteItem(2).total, 190);
      expect(known.quoteItem(2).savings, 0);

      final threshold = discount(type: 'buy_get', itemPrice: 0, customData: {
        'pricing_model': 'qualifying_gift_v1',
        'minimum_spend': 5000,
        'free_item_name': 'Chopping board',
        'free_item_value': 100,
      });
      expect(threshold.requiresPartnerPrice, isTrue);
      expect(() => threshold.quoteItem(1), throwsStateError);
      final quote = threshold.quoteItem(1, manualUnitPrice: 5200);
      expect(quote.total, 5200);
      expect(quote.regularTotal, 5300);
      expect(quote.savings, 100);
      expect(threshold.discountDisplay,
          'Spend R5000.00 or more and get Chopping board');
    });

    test('gift checkout requires the purchase and records no invented savings', () {
      final deal = discount(type: 'buy_get', itemPrice: 0, customData: {
        'pricing_model': 'qualifying_gift_v1',
        'minimum_spend': 5000,
        'free_item_name': 'Chopping board',
      });
      final below = PartnerQrRedemptionService.quote(
        deal: deal, billTotal: 4999, manualUnitPrice: 4999,
      );
      expect(below.isValid, isFalse);
      final quote = PartnerQrRedemptionService.quote(
        deal: deal, billTotal: 5200, manualUnitPrice: 5200,
      );
      expect(quote.isValid, isTrue);
      expect(quote.total, 5200);
      expect(quote.discount, 0);
      expect(quote.checkoutData['checkout']['unit_price'], 5200);
    });

    test('rounds half-cent percentage savings like the database', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          isBillDiscount: true,
          percentage: 10,
          billDiscountData: {'isPercentage': true},
        ),
        billTotal: 1.45,
      );
      expect(quote.discount, 0.15);
      expect(quote.total, 1.30);
    });

    test('item and weight quotes match the server at half-cent boundaries', () {
      for (final scenario in [
        (discount(itemPrice: 1.45, percentage: 10), 2, 2.90, 0.29, 2.61),
        (discount(itemPrice: 0.29, percentage: 50), 1, 0.29, 0.15, 0.14),
        (discount(itemPrice: 2.90, percentage: 10, isWeightBased: true), 500, 1.45, 0.15, 1.30),
        (discount(itemPrice: 2.90, fixedAmount: 0.29, isWeightBased: true), 500, 1.45, 0.15, 1.30),
      ]) {
        final (deal, quantity, regular, savings, total) = scenario;
        final member = deal.quoteItem(quantity);
        final partner = PartnerQrRedemptionService.quote(
          deal: deal,
          billTotal: regular,
          quantity: quantity,
        );
        expect(member.regularTotal, regular);
        expect(member.savings, savings);
        expect(member.total, total);
        expect(partner.discount, savings);
        expect(partner.total, total);
      }
    });

    test('fractional percentages are displayed and calculated without rounding the rate', () {
      final deal = discount(
        isBillDiscount: true,
        percentage: 10.55,
        billDiscountData: {'isPercentage': true},
      );
      final quote = PartnerQrRedemptionService.quote(deal: deal, billTotal: 100);
      expect(deal.discountDisplay, '10.55% off');
      expect(quote.summary, '10.55% off eligible bill items');
      expect(quote.discount, 10.55);
      expect(quote.total, 89.45);
    });

    test('calculates a buy-get deal from an auto-derived bill', () {
      // Mockup example: 2 × bundle, regular R95 each, deal price R79 each.
      final deal = discount(
        type: 'buy_get',
        customData: {'buy_item_price': 95.0, 'total_price': 79.0},
      );
      final quote = PartnerQrRedemptionService.quote(
        deal: deal,
        billTotal: 95 * 2,
        quantity: 2,
      );

      expect(quote.isValid, isTrue);
      expect(quote.billTotal, 190);
      expect(quote.discount, 32);
      expect(quote.total, 158);
    });

    test('buy-get includes the free item in regular price and savings', () {
      final deal = discount(
        type: 'buy_get',
        itemPrice: 95,
        customData: {
          'buy_item_price': 95,
          'free_item_value': 30,
          'total_price': 95,
        },
      );
      final quote = PartnerQrRedemptionService.quote(
        deal: deal,
        billTotal: deal.buyGetRegularPrice * 2,
        quantity: 2,
      );
      expect(deal.dealPrice, 95);
      expect(deal.savings, 30);
      expect(quote.discount, 60);
      expect(quote.total, 190);
    });

    test('edited buy-get deals without total_price use the buy price', () {
      final deal = discount(
        type: 'buy_get',
        itemPrice: 95,
        fixedAmount: 30,
        customData: {'buy_item_price': 95, 'free_item_value': 30},
      );
      final quote = PartnerQrRedemptionService.quote(
        deal: deal,
        billTotal: deal.buyGetRegularPrice,
      );
      expect(quote.isValid, isTrue);
      expect(quote.discount, 30);
      expect(quote.total, 95);
    });

    test('manual price must match the cents sent to the server', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(type: 'percent_item', percentage: 10, requiresManualPrice: true),
        billTotal: 20,
        quantity: 2,
        manualUnitPrice: 10.001,
      );
      expect(quote.isValid, isFalse);
    });

    test('one-time weight deal accepts the weight in grams', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(itemPrice: 200, percentage: 10, isWeightBased: true, isOnceOff: true),
        billTotal: 100,
        quantity: 500,
      );
      expect(quote.isValid, isTrue);
      expect(quote.total, 90);
    });

    test('calculates a bill percentage from the eligible amount alone', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          isBillDiscount: true,
          percentage: 20,
          billDiscountData: {'isPercentage': true},
        ),
        billTotal: 400,
      );

      expect(quote.isValid, isTrue);
      expect(quote.discount, 80);
      expect(quote.total, 320);
    });

    test('calculates a fixed-price deal for multiple items', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(fixedAmount: 16),
        billTotal: 190,
        quantity: 2,
      );

      expect(quote.isValid, isTrue);
      expect(quote.discount, 32);
      expect(quote.total, 158);
    });

    test('calculates a bill percentage after excluding items', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          isBillDiscount: true,
          percentage: 20,
          billDiscountData: {'isPercentage': true},
        ),
        billTotal: 500,
        excludedAmount: 100,
        extrasAmount: 30,
      );

      expect(quote.discount, 80);
      expect(quote.total, 420);
    });

    test('uses the entered price only for manual percentage deals', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          type: 'percent_item',
          percentage: 20,
          requiresManualPrice: true,
        ),
        billTotal: 100,
        quantity: 2,
        manualUnitPrice: 50,
      );

      expect(quote.discount, 20);
      expect(quote.total, 80);
    });

    test('calculates weight-based savings in grams', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          itemPrice: 200,
          percentage: 10,
          isWeightBased: true,
        ),
        billTotal: 100,
        quantity: 500,
      );

      expect(quote.discount, 10);
      expect(quote.total, 90);
    });

    test('calculates restaurant deal totals using restaurant rules', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          type: RestaurantDealType.foodPercent.key,
          percentage: 20,
          customData: {'percentage': 20},
        ),
        billTotal: 500,
        tip: 50,
        restaurantInputs: const RestaurantDealInputs(
          billTotal: 500,
          tip: 50,
          excludedAmount: 100,
        ),
      );

      expect(quote.discount, 80);
      expect(quote.total, 470);
    });

    test('rejects quantities outside the supported range', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(),
        billTotal: 100,
        quantity: 201,
      );

      expect(quote.isValid, isFalse);
    });

    test('checkout-priced cocktails carry server-recalculable prices', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(
          type: RestaurantDealType.bogo.key,
          customData: {
            'item_name': 'cocktails',
            'pricing_mode': 'checkout',
            'buy_qty': 1,
            'free_qty': 1,
          },
        ),
        billTotal: 170,
        restaurantInputs: const RestaurantDealInputs(
          billTotal: 170, itemQty: 2, itemPrices: [95, 75],
        ),
      );
      expect(quote.isValid, isTrue);
      expect(quote.discount, 75);
      expect(quote.total, 95);
      expect(quote.checkoutData['restaurant']['inputs']['item_prices'], [95, 75]);
    });

    test('does not redeem a deal when it gives no savings', () {
      final quote = PartnerQrRedemptionService.quote(
        deal: discount(),
        billTotal: 100,
        quantity: 1,
      );

      expect(quote.isValid, isFalse);
    });
  });
}
