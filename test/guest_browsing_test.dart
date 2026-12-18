import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/features/auth/deal_authorization_request_page.dart';
import 'package:local_lekker/features/auth/deal_selection_page.dart';
import 'package:local_lekker/features/auth/members_home_page.dart';
import 'package:local_lekker/features/auth/trusted_partner_shop_page.dart';
import 'package:local_lekker/features/auth/welcome_page.dart';
import 'package:local_lekker/features/members/restaurant_deal_request_page.dart';
import 'package:local_lekker/models/discount.dart';
import 'package:local_lekker/services/discount_service.dart';
import 'package:local_lekker/services/guest_analytics_service.dart';
import 'package:local_lekker/services/member_activation_service.dart';
import 'package:local_lekker/services/navigation_service.dart';
import 'package:local_lekker/services/supabase_service.dart';
import 'package:local_lekker/widgets/age_verification_dialog.dart';
import 'package:local_lekker/widgets/guest_sign_in_banner.dart';
import 'package:local_lekker/widgets/featured_deals_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  final additionalDeals = <Map<String, dynamic>>[];
  final deal = <String, dynamic>{
    'id': 'd0000000-0000-0000-0000-000000000001',
    'trusted_partner_id': 'a0000000-0000-0000-0000-000000000001',
    'business_id': 'b0000000-0000-0000-0000-000000000001',
    'name': 'Guest fixture deal',
    'item_name': 'Fixture item',
    'item_price': 200,
    'percentage': 25,
    'deal_type': 'standard',
    'is_active': true,
    'created_at': '2026-01-01T00:00:00Z',
    'updated_at': '2026-01-01T00:00:00Z',
  };
  final partner = <String, dynamic>{
    'id': deal['business_id'],
    'owner_member_id': deal['trusted_partner_id'],
    'name': 'Fixture partner',
    'category': 'Restaurant',
    'city': 'Cape Town',
  };

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://guest-test.supabase.co',
      anonKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        requests.add(request);
        Object body = <Object>[];
        if (request.url.path.endsWith('/trusted_partner_discounts')) {
          final category = request.url.queryParameters['deal_category'];
          final createdAt = request.url.queryParameters['created_at'];
          body = category != null || createdAt != null
              ? <Object>[]
              : [deal, ...additionalDeals];
        } else if (request.url.path.endsWith('/guest_business_catalogue')) {
          final hasFlag = [
            'sells_fresh_produce',
            'sells_alcohol',
            'offers_sports_activities',
          ].any(request.url.queryParameters.containsKey);
          body = hasFlag ? <Object>[] : [partner];
        } else if (request.url.path.endsWith(
          '/rpc/discount_accepts_in_app_payment',
        )) {
          body = true;
        }
        return http.Response(
          jsonEncode(body),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    SupabaseService.applyClientCapabilities(Supabase.instance.client);
  });

  tearDownAll(() => Supabase.instance.dispose());

  setUp(() {
    requests.clear();
    additionalDeals.clear();
    DiscountService.invalidateActiveDealsCache();
    GuestAnalyticsService().resetSessionForTesting();
  });

  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pumpAndSettle();
  }

  void expectNoMemberWrites() {
    const allowedRpcs = [
      '/rpc/discount_accepts_in_app_payment',
      '/rpc/record_guest_visit',
      '/rpc/record_guest_deal_request',
    ];
    expect(
      requests.where(
        (r) =>
            r.method != 'GET' &&
            !allowedRpcs.any((rpc) => r.url.path.endsWith(rpc)),
      ),
      isEmpty,
    );
    expect(
      requests.where(
        (r) =>
            r.url.path.endsWith('/profiles') ||
            r.url.path.endsWith('/subscriptions') ||
            r.url.path.endsWith('/user_qr_codes'),
      ),
      isEmpty,
    );
  }

  List<Map<String, dynamic>> guestRequestLogs() => requests
      .where((r) => r.url.path.endsWith('/rpc/record_guest_deal_request'))
      .map((r) => Map<String, dynamic>.from(jsonDecode(r.body) as Map))
      .toList();

  void expectGuestRequestLogged(double? savings) {
    final logs = guestRequestLogs();
    expect(logs, hasLength(1));
    expect(logs.single['p_discount_id'], deal['id']);
    expect(logs.single['p_potential_savings'], savings);
    expect(logs.single['p_guest_id'], isA<String>());
  }

  for (final scenario in [
    (
      'minimum spend gift without a value',
      <String, dynamic>{
        'item_price': 0,
        'percentage': 0,
        'deal_type': 'buy_get',
        'custom_data': {
          'pricing_model': 'qualifying_gift_v1',
          'minimum_spend': 5000,
          'free_item_name': 'Chopping board',
        },
      },
      'R5000.00 + Chopping board',
      null,
    ),
    (
      'minimum spend gift with a value',
      <String, dynamic>{
        'item_price': 0,
        'percentage': 0,
        'deal_type': 'buy_get',
        'custom_data': {
          'pricing_model': 'qualifying_gift_v1',
          'minimum_spend': 5000,
          'free_item_name': 'Chopping board',
          'free_item_value': 250,
        },
      },
      'R5000.00 + Chopping board valued at R250.00',
      null,
    ),
    (
      'fixed purchase gift with a value',
      <String, dynamic>{
        'item_price': 200,
        'percentage': 0,
        'deal_type': 'buy_get',
        'custom_data': {
          'pricing_model': 'qualifying_gift_v1',
          'buy_item_name': 'Purchase',
          'buy_item_price': 200,
          'free_item_name': 'Gift',
          'free_item_value': 50,
        },
      },
      'R200.00 + Gift valued at R50.00',
      null,
    ),
    (
      'partner priced gift without a value',
      <String, dynamic>{
        'item_price': 0,
        'percentage': 0,
        'deal_type': 'buy_get',
        'custom_data': {
          'pricing_model': 'qualifying_gift_v1',
          'buy_item_name': 'Purchase',
          'free_item_name': 'Gift',
        },
      },
      'Partner confirms price + Gift',
      null,
    ),
    (
      'gift without a value',
      <String, dynamic>{
        'item_price': 5000,
        'percentage': 0,
        'deal_type': 'standard',
      },
      'R5000.00',
      null,
    ),
    (
      'buy-get with a valued gift',
      <String, dynamic>{
        'item_price': 200,
        'percentage': 0,
        'deal_type': 'buy_get',
        'custom_data': {'buy_item_price': 200, 'free_item_value': 50},
      },
      'R200.00',
      'Save R50.00',
    ),
    (
      'fixed amount off',
      <String, dynamic>{
        'item_price': 500,
        'percentage': 0,
        'fixed_amount': 100,
        'deal_type': 'standard',
      },
      'R400.00',
      'R100.00 off',
    ),
  ]) {
    testWidgets('${scenario.$1} card displays its actual deal terms', (tester) async {
      final original = Map<String, dynamic>.from(deal);
      addTearDown(() {
        deal
          ..clear()
          ..addAll(original);
        DiscountService.invalidateActiveDealsCache();
      });
      deal.addAll(scenario.$2);
      await open(tester, const DealSelectionPage());
      await tester.tap(find.text('Deals').first);
      await tester.pumpAndSettle();
      expect(find.text(scenario.$3), findsOneWidget);
      expect(find.text('Save R0.00'), findsNothing);
      if ((scenario.$2['custom_data'] as Map?)?['pricing_model'] ==
          'qualifying_gift_v1') {
        final price = tester.widget<Text>(find.text(scenario.$3));
        expect(price.style?.color, const Color(0xFF7FBBA4));
        expect(find.textContaining('Save R'), findsNothing);
      }
      if (scenario.$4 != null) {
        expect(find.text(scenario.$4!), findsOneWidget);
      }
      if (scenario.$1 != 'fixed amount off') {
        final price = tester.widget<Text>(find.text(scenario.$3));
        expect(price.style?.decoration, isNot(TextDecoration.lineThrough));
      }
    });
  }

  testWidgets('empty Buy/Get search fits a short browsing window', (tester) async {
    final original = Map<String, dynamic>.from(deal);
    addTearDown(() {
      deal
        ..clear()
        ..addAll(original);
      DiscountService.invalidateActiveDealsCache();
    });
    deal.addAll({
      'deal_type': 'buy_get',
      'custom_data': {
        'buy_item_price': 200,
        'free_item_value': 50,
      },
    });
    await open(tester, const DealSelectionPage());
    tester.view.physicalSize = const Size(1188, 640);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deals').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All Deal Types'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Buy/Get').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'butche');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('No deals available'), findsOneWidget);
    expect(find.text('Try adjusting your filters'), findsOneWidget);
    await tester.ensureVisible(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Refresh').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final compact in [false, true]) {
    testWidgets('featured deal opens its exact request (compact: $compact)', (tester) async {
      await open(tester, Scaffold(body: FeaturedDealsBanner(compact: compact)));
      await tester.tap(find.text(deal['name'] as String));
      await tester.pumpAndSettle();
      final request = tester.widget<DealAuthorizationRequestPage>(
        find.byType(DealAuthorizationRequestPage),
      );
      expect(request.deal['id'], deal['id']);
      expect(request.deal['quantity'], 1);
      expectNoMemberWrites();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(DealAuthorizationRequestPage), findsNothing);
    });
  }

  for (final scenario in [
    (false, 200.0, 'R200 off'),
    (true, 220.5, 'R220.50 off'),
    (false, null, '25% off'),
  ]) {
    testWidgets('featured savings are not duplicated for ${scenario.$3}', (tester) async {
      final original = Map<String, dynamic>.from(deal);
      addTearDown(() {
        deal
          ..clear()
          ..addAll(original);
        DiscountService.invalidateActiveDealsCache();
      });
      deal['fixed_amount'] = scenario.$2;
      if (scenario.$2 != null) deal['item_price'] = 500;
      await open(tester, Scaffold(body: FeaturedDealsBanner(compact: scenario.$1)));
      final label = find.text(scenario.$3);
      expect(label, findsOneWidget);
      final badge = tester.widget<Container>(
        find.ancestor(of: label, matching: find.byType(Container)).first,
      );
      expect((badge.decoration as BoxDecoration).color, Colors.white);
      expect(
        find.textContaining('Save R'),
        scenario.$2 == null ? findsOneWidget : findsNothing,
      );
    });
  }

  for (final scenario in [(false, 10.0, '10'), (true, 12.5, '12.5')]) {
    testWidgets('featured percentage badge says ${scenario.$3}% off selected item', (tester) async {
      final original = Map<String, dynamic>.from(deal);
      addTearDown(() {
        deal
          ..clear()
          ..addAll(original);
        DiscountService.invalidateActiveDealsCache();
      });
      deal.addAll({
        'deal_type': 'percent_item',
        'requires_manual_price': true,
        'item_price': 0,
        'percentage': scenario.$2,
      });
      await open(tester, Scaffold(body: FeaturedDealsBanner(compact: scenario.$1)));
      expect(find.text('${scenario.$3}% off selected item'), findsOneWidget);
      expect(find.textContaining('partner confirms price'), findsNothing);
      expect(find.textContaining('Save R'), findsNothing);
      await tester.tap(find.text(deal['name'] as String));
      await tester.pumpAndSettle();
      final request = tester.widget<DealAuthorizationRequestPage>(
        find.byType(DealAuthorizationRequestPage),
      );
      expect(request.deal['requires_manual_price'], isTrue);
      expect(
        find.text('The partner will confirm the price and savings when approving your request.'),
        findsOneWidget,
      );
      expectNoMemberWrites();
    });
  }

  testWidgets('featured carousel includes every deal beyond the first five', (tester) async {
    additionalDeals.addAll([
      for (var index = 2; index <= 7; index++)
        {
          ...deal,
          'id': 'featured-deal-$index',
          'name': 'Featured offer $index',
        },
    ]);
    await open(tester, const Scaffold(body: FeaturedDealsBanner()));
    final names = [deal, ...additionalDeals]
        .map((row) => row['name'] as String)
        .toSet();
    final displayed = <String>{};
    for (var index = 0; index < names.length; index++) {
      expect(find.text('${index + 1} / ${names.length}'), findsOneWidget);
      final visibleName = names.singleWhere(
        (name) => find.text(name).hitTestable().evaluate().isNotEmpty,
      );
      displayed.add(visibleName);
      if (index < names.length - 1) {
        await tester.drag(find.byType(PageView), const Offset(-1000, 0));
        await tester.pumpAndSettle();
      }
    }
    expect(displayed, names);
    expectNoMemberWrites();
  });

  testWidgets('swiping featured cards opens the deal currently displayed', (tester) async {
    final otherDeal = {
      ...deal,
      'id': 'd0000000-0000-0000-0000-000000000003',
      'name': 'Another featured deal',
    };
    additionalDeals.add(otherDeal);
    await open(tester, const Scaffold(body: FeaturedDealsBanner()));
    final firstId = find.text(deal['name'] as String).hitTestable().evaluate().isNotEmpty
        ? deal['id']
        : otherDeal['id'];
    await tester.drag(find.byType(PageView), const Offset(-1000, 0));
    await tester.pumpAndSettle();
    final selected = firstId == deal['id'] ? otherDeal : deal;
    await tester.tap(find.text(selected['name'] as String).hitTestable());
    await tester.pumpAndSettle();
    final request = tester.widget<DealAuthorizationRequestPage>(
      find.byType(DealAuthorizationRequestPage),
    );
    expect(request.deal['id'], selected['id']);
    expectNoMemberWrites();
  });

  testWidgets('featured restaurant deal uses its existing request screen', (tester) async {
    final original = Map<String, dynamic>.from(deal);
    addTearDown(() {
      deal
        ..clear()
        ..addAll(original);
      DiscountService.invalidateActiveDealsCache();
    });
    deal.addAll({
      'deal_type': 'restaurant_food_percent',
      'custom_data': {'percentage': 25},
    });
    await open(tester, const Scaffold(body: FeaturedDealsBanner()));
    await tester.tap(find.text(deal['name'] as String));
    await tester.pumpAndSettle();
    final request = tester.widget<RestaurantDealRequestPage>(
      find.byType(RestaurantDealRequestPage),
    );
    expect(request.discount.id, deal['id']);
    expectNoMemberWrites();
  });

  testWidgets('featured deal reports when it is no longer available', (tester) async {
    final original = Map<String, dynamic>.from(deal);
    addTearDown(() {
      deal
        ..clear()
        ..addAll(original);
      DiscountService.invalidateActiveDealsCache();
    });
    await open(tester, const Scaffold(body: FeaturedDealsBanner()));
    deal['id'] = 'd0000000-0000-0000-0000-000000000002';
    await tester.tap(find.text(deal['name'] as String));
    await tester.pumpAndSettle();
    expect(find.byType(DealAuthorizationRequestPage), findsNothing);
    expect(
      find.text('This deal is no longer available. Please choose another deal.'),
      findsOneWidget,
    );
    expectNoMemberWrites();
  });

  test('unauthenticated launch resolves to the member dashboard', () async {
    expect(
      await NavigationService().getInitialScreen(),
      isA<MembersHomePage>(),
    );
    expect(
      SupabaseService.instance.businessCatalogueTable,
      'guest_business_catalogue',
    );
    expect(requests, isEmpty);
    expectNoMemberWrites();
  });

  for (final afterPayment in [false, true]) {
    testWidgets(
      'missing session after ${afterPayment ? 'payment' : 'auth'} returns to guest browsing',
      (tester) async {
        await open(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => afterPayment
                    ? NavigationService().navigateToHomeAfterPayment(context)
                    : NavigationService().navigateToHomeAfterAuth(context),
                child: const Text('Continue'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.byType(MembersHomePage), findsOneWidget);
        expect(find.byType(GuestSignInBanner), findsOneWidget);
        expectNoMemberWrites();
      },
    );
  }

  testWidgets('banner is dismissible and browsing remains accessible', (
    tester,
  ) async {
    await open(tester, const MembersHomePage());
    expect(find.byType(GuestSignInBanner), findsOneWidget);
    expect(find.text('Find Deals'), findsOneWidget);
    final visits = requests
        .where((r) => r.url.path.endsWith('/rpc/record_guest_visit'))
        .toList();
    expect(visits, hasLength(1));
    final guestId = (jsonDecode(visits.single.body) as Map)['p_guest_id'];
    expect(
      (await SharedPreferences.getInstance()).getString(
        GuestAnalyticsService.guestIdKey,
      ),
      guestId,
    );
    await tester.tap(find.byTooltip('Close sign-in banner'));
    await tester.pumpAndSettle();
    expect(find.byType(GuestSignInBanner), findsNothing);

    await tester.tap(find.text('Find Deals'));
    await tester.pumpAndSettle();
    expect(find.byType(DealSelectionPage), findsOneWidget);
    await tester.tap(find.text('Deals').first);
    await tester.pumpAndSettle();
    expect(find.text('Guest fixture deal'), findsWidgets);
    expect(
      requests.any((r) => r.url.path.endsWith('/guest_business_catalogue')),
      isTrue,
    );
    expect(requests.any((r) => r.url.path.endsWith('/businesses')), isFalse);
    expectNoMemberWrites();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(GuestSignInBanner), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'guest profile action opens authentication, not profile editing',
    (tester) async {
      await open(tester, const MembersHomePage());
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      expect(find.byType(WelcomePage), findsOneWidget);
      expect(find.text('Sign Up'), findsOneWidget);
      expect(find.text('Sign In'), findsOneWidget);
      expectNoMemberWrites();
    },
  );

  testWidgets('guest request gate shows exact savings and never authorizes', (
    tester,
  ) async {
    bool? allowed;
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              allowed = await MemberActivationService().ensureCanRequestDeal(
                context,
                savings: 123.45,
              );
            },
            child: const Text('Request'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Request'));
    await tester.pumpAndSettle();
    expect(find.text('You could save R123.45 on this deal'), findsOneWidget);
    expect(find.text('Sign Up'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(allowed, isFalse);
    expectNoMemberWrites();
  });

  for (final fixture in [
    ('standard', <String, dynamic>{'quantity': 3}, '150.00'),
    (
      'weight',
      <String, dynamic>{'is_weight_based': true, 'quantity': 500},
      '25.00',
    ),
    (
      'percent_item with a known price',
      <String, dynamic>{
        'deal_type': 'percent_item',
        'quantity': 2,
      },
      '100.00',
    ),
    (
      'buy_get',
      <String, dynamic>{
        'deal_type': 'buy_get',
        'quantity': 2,
        'custom_data': {'buy_item_price': 200, 'total_price': 150},
      },
      '100.00',
    ),
  ]) {
    testWidgets(
      '${fixture.$1} preview passes quantity-adjusted savings to sign-in',
      (tester) async {
        await open(
          tester,
          DealAuthorizationRequestPage(deal: {...deal, ...fixture.$2}),
        );
        final submit = find.text('Submit Authorization Request');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(
          find.text('You could save R${fixture.$3} on this deal'),
          findsOneWidget,
        );
        expectNoMemberWrites();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Submit Authorization Request'), findsOneWidget);
      },
    );
  }

  for (final scenario in [
    (false, 1, 'R300.00', 'R150.00', 'R150.00'),
    (false, 2, 'R300.00', 'R150.00', 'R300.00'),
    (true, 500, 'R300.00/kg', 'R150.00/kg', 'R75.00'),
  ]) {
    testWidgets('request shows original and discounted unit prices for ${scenario.$2} ${scenario.$1 ? 'grams' : 'items'}', (tester) async {
      await open(
        tester,
        DealAuthorizationRequestPage(deal: {
          ...deal,
          'item_price': 300,
          'percentage': 50,
          'is_weight_based': scenario.$1,
          'quantity': scenario.$2,
        }),
      );
      for (final row in [
        ('Unit Price:', scenario.$3),
        ('Discounted Unit Price:', scenario.$4),
        ('Total Amount:', scenario.$5),
        ('You Save:', scenario.$5),
      ]) {
        expect(
          find.descendant(
            of: find.ancestor(of: find.text(row.$1), matching: find.byType(Row)).first,
            matching: find.text(row.$2),
          ),
          findsOneWidget,
        );
      }
      expect(find.textContaining('Totals are calculated before rounding'), findsNothing);
      expectNoMemberWrites();
    });
  }

  testWidgets('partner-priced percentage does not invent savings', (tester) async {
    await open(
      tester,
      DealAuthorizationRequestPage(deal: {
        ...deal,
        'deal_type': 'percent_item',
        'requires_manual_price': true,
        'quantity': 2,
      }),
    );
    expect(
      find.text('The partner will confirm the price and savings when approving your request.'),
      findsOneWidget,
    );
    final submit = find.text('Submit Authorization Request');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.textContaining('You could save'), findsNothing);
    expectNoMemberWrites();
  });

  testWidgets('free partner-priced deals require in-store redemption', (tester) async {
    await open(
      tester,
      DealAuthorizationRequestPage(deal: {
        ...deal,
        'deal_type': 'percent_item',
        'requires_manual_price': true,
        'percentage': 100,
      }),
    );
    final inApp = find.text('In-App Payment');
    await tester.ensureVisible(inApp);
    await tester.tap(inApp);
    await tester.pumpAndSettle();
    expect(find.text('Free deals must be redeemed in store.'), findsOneWidget);
    expectNoMemberWrites();
  });

  testWidgets('restaurant bill preview shows savings before authentication', (
    tester,
  ) async {
    final discount = Discount.fromJson({
      ...deal,
      'deal_type': 'restaurant_food_percent',
      'custom_data': {'percentage': 25},
    });
    await open(tester, RestaurantDealRequestPage(discount: discount));
    await tester.enterText(find.byType(TextField).first, '400');
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Send request').last);
    await tester.pumpAndSettle();
    expect(find.text('You could save R100.00 on this deal'), findsOneWidget);
    expectGuestRequestLogged(100.0);
    expectNoMemberWrites();
  });

  testWidgets(
    'partner shop request uses calculated savings without choosing payment',
    (tester) async {
      await open(tester, TrustedPartnerShopPage(partner: partner));
      await tester.tap(find.text('Guest fixture deal').first);
      await tester.pumpAndSettle();
      final request = find.text('Request Deal');
      await tester.tap(request);
      await tester.pumpAndSettle();
      expect(find.text('You could save R50.00 on this deal'), findsOneWidget);
      expectGuestRequestLogged(50.0);
      expectNoMemberWrites();
    },
  );

  testWidgets('bill discount dialog routes guests with bill savings', (
    tester,
  ) async {
    final discount = Discount.fromJson({
      ...deal,
      'deal_type': 'bill_discount',
      'is_bill_discount': true,
      'bill_discount_data': {'isPercentage': true},
    });
    await open(
      tester,
      Scaffold(
        body: BillDiscountDialog(
          discount: discount,
          trustedPartnerName: 'Fixture partner',
          deal: {
            ...deal,
            'trusted_partners': {
              'business_name': 'Fixture partner',
              'business_id': deal['business_id'],
            },
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '400');
    await tester.pumpAndSettle();
    final request = find.text('Request Authorization');
    await tester.ensureVisible(request);
    await tester.tap(request);
    await tester.pumpAndSettle();
    expect(find.text('You could save R100.00 on this deal'), findsOneWidget);
    expectGuestRequestLogged(100.0);
    expectNoMemberWrites();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('400'), findsOneWidget);
  });

  testWidgets(
    'checkout-priced BOGO has an auth action without invented savings',
    (tester) async {
      final discount = Discount.fromJson({
        ...deal,
        'deal_type': 'restaurant_bogo',
        'custom_data': {
          'pricing_mode': 'checkout',
          'item_name': 'Fixture item',
        },
      });
      await open(tester, RestaurantDealRequestPage(discount: discount));
      await tester.tap(find.text('Sign up or sign in to redeem'));
      await tester.pumpAndSettle();
      expect(find.byType(WelcomePage), findsOneWidget);
      expect(find.textContaining('You could save'), findsNothing);
      expectGuestRequestLogged(null);
      expectNoMemberWrites();
    },
  );

  testWidgets('guest banner stays compact on a narrow phone and actions work', (
    tester,
  ) async {
    var tapped = false;
    var dismissed = false;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GuestSignInBanner(
            onSignIn: () => tapped = true,
            onDismiss: () => dismissed = true,
          ),
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(GuestSignInBanner)).height,
      lessThanOrEqualTo(120),
    );
    await tester.tap(find.text('Sign up or sign in'));
    expect(tapped, isTrue);
    await tester.tap(find.byTooltip('Close sign-in banner'));
    expect(dismissed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('guests must confirm age without writing a profile', (
    tester,
  ) async {
    bool? confirmed;
    await open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              confirmed = await ensureMemberIsAgeVerified(context);
            },
            child: const Text('Local Sips'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Local Sips'));
    await tester.pumpAndSettle();
    expect(find.text('Age restricted'), findsOneWidget);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Continue'),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
    expectNoMemberWrites();
  });
}
