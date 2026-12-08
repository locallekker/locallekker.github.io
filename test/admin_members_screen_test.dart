import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/features/admin/admin_members_screen.dart';
import 'package:local_lekker/widgets/profile_photo.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  var promotionState = 'free_period';
  var billingOwner = 'server';
  var reconciliationRequired = false;
  Map<String, dynamic>? submittedReview;
  setUp(() {
    promotionState = 'free_period';
    billingOwner = 'server';
    reconciliationRequired = false;
    submittedReview = null;
  });
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://admin-members-test.supabase.co',
      anonKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final headers = {
          'content-type': 'application/json',
          'content-range': '0-0/1',
        };
        if (request.url.path.endsWith(
          '/rpc/get_admin_member_signup_contact_statuses',
        )) {
          return http.Response(
            '[]',
            200,
            headers: {...headers, 'content-range': '*/0'},
            request: request,
          );
        }
        if (request.url.path.endsWith(
          '/rpc/get_admin_member_promotion_progress',
        )) {
          return http.Response(
            jsonEncode([
              {
                'user_id': 'member-1',
                'progress': {
                  'state': promotionState,
                  'subscription_id': 'subscription-1',
                  'months_elapsed': 1,
                  'months_total': 3,
                  'free_period_end': '2027-01-15T00:00:00Z',
                  'provider_managed': billingOwner == 'paystack',
                  'provider_code_present': billingOwner != 'paystack',
                  'provider_reconciliation_required': reconciliationRequired,
                },
              },
            ]),
            200,
            headers: headers,
            request: request,
          );
        }
        if (request.url.path.endsWith('/rpc/review_subscription_promotion')) {
          submittedReview = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('null', 200, headers: headers, request: request);
        }

        if (request.url.path.endsWith('/profiles')) {
          if (request.url.queryParameters['is_deactivated'] == 'eq.true') {
            return http.Response(
              '[]',
              200,
              headers: {...headers, 'content-range': '*/0'},
              request: request,
            );
          }

          return http.Response(
            jsonEncode([
              {
                'id': 'member-1',
                'name': 'Alice',
                'surname': 'Example',
                'email': 'alice@example.test',
                'contact': '',
                'city': 'East London',
                'role': 'member',
                'subscription': 'active',
                'is_deactivated': false,
                'created_at': '2026-11-14T00:00:00Z',
                'profile_photo_url': 'https://example.test/alice.png',
              },
            ]),
            200,
            headers: headers,
            request: request,
          );
        }

        return http.Response(
          '[]',
          200,
          headers: {...headers, 'content-range': '*/0'},
          request: request,
        );
      }),
    );
  });

  testWidgets('member profile photo opens a zoomable preview', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
    );
    await tester.pumpAndSettle();

    final photo = find.byType(ProfilePhoto);
    expect(photo, findsOneWidget);

    final photoButton = find.ancestor(
      of: photo,
      matching: find.byWidgetPredicate(
        (widget) => widget is InkWell && widget.customBorder is CircleBorder,
      ),
    );
    expect(photoButton, findsOneWidget);

    await tester.tap(photoButton);
    await tester.pumpAndSettle();

    expect(find.text('Alice Example profile photo'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('shows promotion progress for a member', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Free months: 1 of 3 completed'),
      findsOneWidget,
    );
  });

  testWidgets(
    'deactivation without saved provider codes warns of pending cancellation',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deactivate'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Deactivate'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Paystack cancellation is not yet confirmed'),
        findsOneWidget,
      );
      expect(find.text('Member deactivated successfully'), findsNothing);
    },
  );

  testWidgets('flags unverified provider-managed promotion for review', (
    tester,
  ) async {
    promotionState = 'review';
    billingOwner = 'paystack';
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Promotion terms need review'), findsOneWidget);
    expect(
      find.textContaining('Paystack billing needs reconciliation'),
      findsOneWidget,
    );
    expect(find.textContaining('subscription code missing'), findsOneWidget);
  });

  testWidgets('flags reviewed legacy promotion as blocked', (tester) async {
    promotionState = 'complete';
    reconciliationRequired = true;
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'App renewal blocked pending Paystack reconciliation',
      ),
      findsOneWidget,
    );
  });

  testWidgets('requires verification before submitting promotion review', (
    tester,
  ) async {
    promotionState = 'review';
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AdminMembersScreen())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review promotion'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Save verified terms'),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Free period start (UTC)'),
      '2026-01-31T10:00:00Z',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Free period end (UTC)'),
      '2026-04-30T10:00:00Z',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Free months'),
      '3',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Evidence reference'),
      'Verified offer record',
    );
    await tester.ensureVisible(
      find.text('I verified the original promotion terms.'),
    );
    await tester.tap(find.text('I verified the original promotion terms.'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Free period start (UTC)'),
      '2026-02-31T10:00:00Z',
    );
    await tester.tap(find.text('Save verified terms'));
    await tester.pumpAndSettle();
    expect(submittedReview, isNull);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Free period start (UTC)'),
      '2026-01-31T10:00:00Z',
    );
    await tester.tap(find.text('Save verified terms'));
    await tester.pumpAndSettle();
    expect(submittedReview?['p_subscription_id'], 'subscription-1');
    expect(submittedReview?['p_free_months'], 3);
    expect(submittedReview?['p_period_end'], '2026-04-30T10:00:00.000Z');
  });
}
