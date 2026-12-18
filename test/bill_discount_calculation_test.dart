import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/features/auth/deal_authorization_request_page.dart';
import 'package:local_lekker/features/auth/deal_selection_page.dart';
import 'package:local_lekker/models/discount.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://bill-test.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(
        (request) async => http.Response(
          'true',
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
  });

  testWidgets(
    'bill discount includes excluded items in percentage tip and rejects excess exclusions',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final deal = Discount(
        id: '',
        trustedPartnerId: 'partner',
        name: 'Bill deal',
        description: '',
        itemName: 'Bill',
        itemPrice: 0,
        percentage: 20,
        isActive: true,
        isBillDiscount: true,
        billDiscountData: {
          'isPercentage': true,
          'exclusions': [
            {'name': 'Drinks', 'amount': 20, 'allDays': true},
          ],
        },
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BillDiscountDialog(
              discount: deal,
              trustedPartnerName: 'Partner',
              deal: const {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Enter your bill amount'),
        '100',
      );
      await tester.tap(find.byIcon(Icons.add));
      await tester.tap(find.text('Add Tip'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Enter tip percentage'),
        '10',
      );
      await tester.pumpAndSettle();
      expect(find.text('-R16.00'), findsOneWidget);
      expect(find.text('+R8.40'), findsOneWidget);
      expect(find.text('R92.40'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Enter your bill amount'),
        '10',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Excluded items cannot exceed the bill amount.'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.text('Request Authorization', skipOffstage: false),
      );
      final button = tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('Request Authorization', skipOffstage: false),
          matching: find.byWidgetPredicate(
            (widget) => widget is ElevatedButton,
            skipOffstage: false,
          ),
        ),
      );
      expect(button.onPressed, isNull);
    },
  );

  testWidgets('once-off weight deals let the member choose the weight',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final deal = Discount(
      id: '',
      trustedPartnerId: 'partner',
      name: 'Weight deal',
      description: '',
      itemName: 'Product',
      itemPrice: 2.90,
      percentage: 10,
      isActive: true,
      isWeightBased: true,
      isOnceOff: true,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    await tester.pumpWidget(MaterialApp(
      home: DealAuthorizationRequestPage(deal: deal.toJson()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('100g'), findsOneWidget);
    expect(find.text('R2.61/kg'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.text('200g'), findsOneWidget);
  });

  testWidgets('item quote explains aggregate rounding', (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final deal = Discount(
      id: '',
      trustedPartnerId: 'partner',
      name: 'Fractional deal',
      description: '',
      itemName: 'Product',
      itemPrice: 1.45,
      percentage: 10,
      isActive: true,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    await tester.pumpWidget(MaterialApp(
      home: DealAuthorizationRequestPage(deal: {...deal.toJson(), 'quantity': 2}),
    ));
    await tester.pumpAndSettle();
    expect(find.text('R1.30'), findsOneWidget);
    expect(find.text('R2.61'), findsOneWidget);
    expect(
      find.text('Totals are calculated before rounding; the displayed discounted unit price is rounded.'),
      findsOneWidget,
    );
  });
}
