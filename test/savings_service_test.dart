import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/services/savings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  var receipts = <Map<String, dynamic>>[];
  var qrRedemptions = <Map<String, dynamic>>[];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://savings-test.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final result = request.url.path.endsWith('/deal_receipts')
            ? receipts
            : qrRedemptions;
        return http.Response(
          jsonEncode(result),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });

  test('uses recorded savings and counts QR redemptions without double counting',
      () async {
    final qrWithReceipt = {
      'id': 'qr-with-receipt',
      'business_id': 'business',
      'amount': 180,
      'payment_method': 'pos',
      'bill_data': {
        'original_bill_amount': 200,
        'discount_amount': 20,
        'tip_amount': 0,
        'final_amount': 180,
      },
    };
    receipts = [
      {
        'id': 'receipt-1',
        'deal_authorization_id': 'item',
        'deal_authorizations': {
          'amount': 90,
          'payment_method': 'in_app',
          'applied_discount_amount': 10,
          'trusted_partner_discounts': {
            'item_price': 100,
            'percentage': 50,
          },
        },
      },
      {
        'id': 'receipt-2',
        'deal_authorization_id': 'restaurant',
        'deal_authorizations': {
          'amount': 85,
          'payment_method': 'pos',
          'bill_data': {
            'original_bill_amount': 100,
            'discount_amount': 20,
            'tip_amount': 5,
            'final_amount': 85,
          },
          'trusted_partner_discounts': {'is_bill_discount': false},
        },
      },
      {
        'id': 'receipt-3',
        'deal_authorization_id': 'qr-with-receipt',
        'deal_authorizations': qrWithReceipt,
      },
      {
        'id': 'duplicate-receipt',
        'deal_authorization_id': 'qr-with-receipt',
        'deal_authorizations': qrWithReceipt,
      },
    ];
    qrRedemptions = [
      qrWithReceipt,
      {
        'id': 'qr-without-receipt',
        'business_id': 'business',
        'amount': 90,
        'payment_method': 'pos',
        'bill_data': {
          'original_bill_amount': 100,
          'discount_amount': 10,
          'tip_amount': 0,
          'final_amount': 90,
        },
      },
    ];

    final stats = await SavingsService().getUserSavingsStats('member');
    expect(stats, isNotNull);
    expect(stats!['totalDeals'], 4);
    expect(stats['totalSpent'], 500);
    expect(stats['totalSaved'], 60);
    expect(stats['totalPaid'], 445);
    expect(stats['totalTips'], 5);
    expect(stats['totalInAppPayments'], 90);
    expect(stats['totalPosPayments'], 355);
  });

  test('preserves zero-price savings and uses the original deal snapshot', () async {
    receipts = [
      {
        'id': 'free-receipt',
        'deal_authorization_id': 'free',
        'deal_authorizations': {
          'amount': 0,
          'payment_method': 'pos',
          'applied_discount_amount': 100,
        },
      },
      {
        'id': 'legacy-receipt',
        'deal_authorization_id': 'legacy',
        'deal_authorizations': {
          'amount': 90,
          'payment_method': 'pos',
          'deal_snapshot': {
            'item_price': 100,
            'percentage': 10,
            'is_weight_based': false,
            'is_bill_discount': false,
          },
          'trusted_partner_discounts': {
            'item_price': 100,
            'percentage': 50,
            'is_weight_based': false,
            'is_bill_discount': false,
          },
        },
      },
    ];
    qrRedemptions = [];
    final stats = await SavingsService().getUserSavingsStats('member');
    expect(stats, isNotNull);
    expect(stats!['totalSaved'], 110);
    expect(stats['totalSpent'], 200);
    expect(stats['totalPaid'], 90);
  });
}
