import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:local_lekker/features/auth/members_home_page.dart';
import 'package:local_lekker/features/auth/members_signup_page.dart';
import 'package:local_lekker/features/auth/member_profile_page.dart';
import 'package:local_lekker/features/auth/widgets/otp_verification_dialog.dart';
import 'package:local_lekker/features/member/member_terms_content.dart';
import 'package:local_lekker/features/member/member_terms_page.dart';
import 'package:local_lekker/features/payments/payments_feature.dart';
import 'package:local_lekker/services/navigation_service.dart';
import 'package:local_lekker/services/deep_link_service.dart';
import 'package:local_lekker/services/member_activation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryAuthStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};

  @override
  Future<String?> getItem({required String key}) async => _values[key];

  @override
  Future<void> setItem({required String key, required String value}) async {
    _values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async {
    _values.remove(key);
  }
}

String signupOtpLink(String email, String code) {
  final encoded = utf8
      .encode(email)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'https://locallekker.github.io/signup-otp/#email_hex=$encoded&code=$code';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const userId = 'ab100000-0000-0000-0000-000000000001';
  final requests = <http.Request>[];
  var termsAccepted = false;
  var failTerms = false;
  var failMarketingPreferences = false;
  var failPasswordUpdate = false;
  var samePasswordUpdate = false;
  var failOtpSend = false;
  var failOtpVerification = false;
  var rateLimitOtpSend = false;
  var existingMarketingConsent = false;
  var profileHasOptionalDetails = true;
  var dropProfileDobUpdate = false;
  final savedProfileOverrides = <String, dynamic>{};
  var subscriptionStatus = 'pending';
  var dealCities = <String>['Johannesburg'];
  var partnerCities = <String>['Cape Town'];
  var failSignupLocations = false;
  final profile = <String, dynamic>{
    'id': userId,
    'role': 'member',
    'name': 'Signup',
    'surname': 'Fixture',
    'email': 'promo@example.test',
    'street': '1 Fixture Street',
    'suburb': 'Fixture Suburb',
    'city': 'Johannesburg',
    'province': 'Gauteng',
    'contact': '0820000000',
    'gender': 'Other',
    'ethnicity': 'Other',
    'date_of_birth': '1990-01-01',
    'created_at': '2026-11-11T00:00:00Z',
    'is_tp_member': false,
    'verified': false,
  };

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    dotenv.loadFromString(
      envString:
          'SUPABASE_URL=https://promo-test.supabase.co\n'
          'SUPABASE_ANON_KEY=fixture',
    );
    final jwtPayload = base64Url
        .encode(
          utf8.encode(
            jsonEncode({
              'sub': userId,
              'exp':
                  DateTime.now()
                      .add(const Duration(hours: 1))
                      .millisecondsSinceEpoch ~/
                  1000,
            }),
          ),
        )
        .replaceAll('=', '');
    await Supabase.initialize(
      url: 'https://promo-test.supabase.co',
      anonKey: 'fixture',
      authOptions: FlutterAuthClientOptions(
        autoRefreshToken: false,
        pkceAsyncStorage: _MemoryAuthStorage(),
      ),
      httpClient: MockClient((request) async {
        requests.add(request);
        Object? body = <Object>[];
        if (request.url.path.endsWith('/guest_business_catalogue') &&
            request.url.queryParameters['select'] == 'city') {
          if (failSignupLocations) {
            return http.Response(
              jsonEncode({'message': 'Locations unavailable', 'code': 'fixture'}),
              503,
              headers: {'content-type': 'application/json'},
            );
          }
          body = partnerCities.map((city) => {'city': city}).toList();
        } else if (request.url.path.endsWith('/trusted_partner_discounts') &&
            request.url.queryParameters['select'] == 'city') {
          body = dealCities.map((city) => {'city': city}).toList();
        } else if (request.url.path == '/auth/v1/otp') {
          if (rateLimitOtpSend) {
            return http.Response(
              jsonEncode({
                'msg': 'Too many requests',
                'error_code': 'over_email_send_rate_limit',
              }),
              429,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }
          if (failOtpSend) {
            return http.Response(
              jsonEncode({'msg': 'Email service unavailable'}),
              500,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }
          body = <String, dynamic>{};
        } else if (request.url.path == '/auth/v1/user' &&
            request.method == 'PUT') {
          if (samePasswordUpdate) {
            return http.Response(
              jsonEncode({
                'msg': 'New password should be different from the old password.',
                'code': 'same_password',
              }),
              422,
              request: request,
              headers: {
                'content-type': 'application/json',
                'x-supabase-api-version': '2024-01-01',
              },
            );
          }
          if (failPasswordUpdate) {
            return http.Response(
              jsonEncode({'msg': 'Password update failed'}),
              500,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }
          body = {
            'id': userId,
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': 'promo@example.test',
            'app_metadata': <String, dynamic>{},
            'user_metadata': <String, dynamic>{},
            'created_at': '2026-11-11T00:00:00Z',
          };
        } else if (request.url.path == '/auth/v1/verify' &&
            failOtpVerification) {
          return http.Response(
            jsonEncode({'msg': 'Token has expired or is invalid'}),
            403,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        } else if (request.url.path == '/auth/v1/token' ||
            request.url.path == '/auth/v1/verify') {
          body = {
            'access_token': 'eyJhbGciOiJIUzI1NiJ9.$jwtPayload.fixture',
            'refresh_token': 'fixture-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': userId,
              'aud': 'authenticated',
              'role': 'authenticated',
              'email': 'promo@example.test',
              'app_metadata': <String, dynamic>{},
              'user_metadata': <String, dynamic>{},
              'created_at': '2026-11-11T00:00:00Z',
            },
          };
        } else if (request.url.path.endsWith('/rpc/get_my_role')) {
          body = 'member';
        } else if (request.url.path.endsWith('/rpc/accept_member_terms')) {
          termsAccepted = !failTerms;
          body = termsAccepted;
        } else if (request.url.path.endsWith(
          '/rpc/save_member_marketing_preferences',
        )) {
          body = !failMarketingPreferences;
        } else if (request.url.path.endsWith('/rpc/get_subscription_status')) {
          body = {'subscription_status': subscriptionStatus};
        } else if (request.url.path.endsWith(
          '/rpc/check_promo_eligibility_for_email',
        )) {
          body = {
            'participant_id': 'fixture-participant',
            'promotion_id': 'fixture-promotion',
            'name': 'One Month Free Trial',
            'free_months': 1,
            'initial_charge_cents': 100,
            'renewal_charge_cents': 9900,
          };
        } else if (request.url.path.endsWith('/profiles')) {
          if (request.method == 'PATCH') {
            final updates = jsonDecode(request.body) as Map<String, dynamic>;
            if (dropProfileDobUpdate) updates.remove('date_of_birth');
            savedProfileOverrides.addAll(updates);
          }
          body =
              request.url.queryParameters.containsKey('email') &&
                  !existingMarketingConsent
              ? null
              : {
                  ...profile,
                  if (!profileHasOptionalDetails) ...{
                    'street': null,
                    'suburb': null,
                    'gender': null,
                    'ethnicity': null,
                    'date_of_birth': null,
                  },
                  ...savedProfileOverrides,
                  'is_deactivated': existingMarketingConsent,
                  'marketing_email_consent': existingMarketingConsent,
                  'marketing_whatsapp_consent': existingMarketingConsent,
                  'subscription': subscriptionStatus,
                  'member_terms_accepted': termsAccepted,
                  'member_terms_version': termsAccepted
                      ? MemberTermsContent.termsVersion
                      : null,
                };
        }
        return http.Response(
          jsonEncode(body),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await Supabase.instance.client.auth.signInWithPassword(
      email: 'promo@example.test',
      password: 'fixture',
    );
  });

  tearDownAll(() => Supabase.instance.dispose());
  setUp(() {
    requests.clear();
    SharedPreferences.setMockInitialValues({});
    termsAccepted = false;
    failTerms = false;
    failMarketingPreferences = false;
    failPasswordUpdate = false;
    samePasswordUpdate = false;
    failOtpSend = false;
    failOtpVerification = false;
    rateLimitOtpSend = false;
    existingMarketingConsent = false;
    profileHasOptionalDetails = true;
    dropProfileDobUpdate = false;
    savedProfileOverrides.clear();
    subscriptionStatus = 'pending';
    dealCities = ['Johannesburg'];
    partnerCities = ['Cape Town'];
    failSignupLocations = false;
  });

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsOneWidget);
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  }

  Future<void> completeSignupForm(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: MembersSignupPage()));
    for (final entry in {
      'Email': 'promo@example.test',
      'Create Password': 'Fixture123!',
      'Confirm Password': 'Fixture123!',
      'Name': 'Signup',
      'Surname': 'Fixture',
      'Contact Number': '0820000000',
    }.entries) {
      final field = find.widgetWithText(TextFormField, entry.key);
      await tester.ensureVisible(field);
      await tester.enterText(field, entry.value);
      await tester.pump();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();

    for (final entry in {
      'Province': 'Gauteng',
      'City': 'Johannesburg',
    }.entries) {
      final field = find.widgetWithText(
        DropdownButtonFormField<String>,
        entry.key,
      );
      await tester.ensureVisible(field);
      tester
          .widget<DropdownButton<String>>(
            find.descendant(
              of: field,
              matching: find.byType(DropdownButton<String>),
            ),
          )
          .onChanged!(entry.value);
      await tester.pump();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final terms = find.widgetWithText(
      CheckboxListTile,
      'I have read and agree to the Local Lekker Club Terms and Conditions and acknowledge the Privacy Notice.',
    );
    await tester.ensureVisible(terms);
    await tester.tap(terms);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Create Account'),
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(find.text('Create Account'));
    await tester.pumpAndSettle();
  }

  Future<void> completeSignupVerification(WidgetTester tester) async {
    ScaffoldMessenger.of(
      tester.element(find.byType(MembersSignupPage)),
    ).clearSnackBars();
    await tester.ensureVisible(find.text('Create Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    final dialogFinder = find.byType(OtpVerificationDialog);
    expect(dialogFinder, findsOneWidget);
    final dialog = tester.widget<OtpVerificationDialog>(dialogFinder);
    Navigator.of(tester.element(dialogFinder)).pop();
    await dialog.onVerificationSuccess(userId);
    await tester.pumpAndSettle();
  }

  List<String> signupProvinces(WidgetTester tester) {
    final field = find.widgetWithText(DropdownButtonFormField<String>, 'Province');
    final dropdown = tester.widget<DropdownButton<String>>(
      find.descendant(of: field, matching: find.byType(DropdownButton<String>)),
    );
    return dropdown.items!.map((item) => item.value!).toList();
  }

  DropdownButton<String> signupDropdown(WidgetTester tester, String label) {
    final field = find.widgetWithText(DropdownButtonFormField<String>, label);
    return tester.widget<DropdownButton<String>>(
      find.descendant(of: field, matching: find.byType(DropdownButton<String>)),
    );
  }

  testWidgets('signup cities only include active deals in the selected province', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    dealCities = [' johannesburg ', 'JOHANNESBURG', '', 'Unknown town'];
    partnerCities = ['Cape Town', 'Cape Town', ' pretoria '];
    await tester.pumpWidget(const MaterialApp(home: MembersSignupPage()));
    await tester.pumpAndSettle();
    expect(signupDropdown(tester, 'City').items, isEmpty);
    expect(signupDropdown(tester, 'City').onChanged, isNull);

    signupDropdown(tester, 'Province').onChanged!('Gauteng');
    await tester.pump();
    expect(
      signupDropdown(tester, 'City').items!.map((item) => item.value),
      ['Johannesburg', 'Pretoria'],
    );
    signupDropdown(tester, 'City').onChanged!('Johannesburg');
    await tester.pump();

    signupDropdown(tester, 'Province').onChanged!('Western Cape');
    await tester.pump();
    expect(
      signupDropdown(tester, 'City').items!.map((item) => item.value),
      ['Cape Town'],
    );
    expect(signupDropdown(tester, 'City').value, isNull);
    await closePage(tester);
  });

  testWidgets('signup lists only provinces represented by active deal cities', (
    tester,
  ) async {
    dealCities = [' johannesburg ', 'JOHANNESBURG', '', 'Unknown town'];
    partnerCities = ['Cape Town', 'Cape Town'];
    await tester.pumpWidget(const MaterialApp(home: MembersSignupPage()));
    await tester.pumpAndSettle();
    expect(signupProvinces(tester), ['Gauteng', 'Western Cape']);
    final dealRequest = requests.singleWhere(
      (r) => r.url.path.endsWith('/trusted_partner_discounts'),
    );
    expect(dealRequest.url.queryParameters['is_active'], 'eq.true');
    expect(
      requests.any((r) => r.url.path.endsWith('/guest_business_catalogue')),
      isTrue,
    );
    expect(requests.any((r) => r.url.path.endsWith('/businesses')), isFalse);
    await closePage(tester);
  });

  testWidgets('signup location failure stays visible and can be retried', (
    tester,
  ) async {
    failSignupLocations = true;
    await tester.pumpWidget(const MaterialApp(home: MembersSignupPage()));
    await tester.pumpAndSettle();
    expect(signupProvinces(tester), isEmpty);
    expect(find.text('Retry loading provinces'), findsOneWidget);
    failSignupLocations = false;
    await tester.ensureVisible(find.text('Retry loading provinces'));
    await tester.tap(find.text('Retry loading provinces'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.widgetWithText(DropdownButtonFormField<String>, 'Province'),
      -150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(signupProvinces(tester), ['Gauteng', 'Western Cape']);
    await closePage(tester);
  });

  testWidgets('signup does not offer inactive regions when no deals are loaded', (
    tester,
  ) async {
    dealCities = [];
    partnerCities = [];
    await tester.pumpWidget(const MaterialApp(home: MembersSignupPage()));
    await tester.pumpAndSettle();
    expect(signupProvinces(tester), isEmpty);
    expect(
      find.text('No provinces with active deals are available yet.'),
      findsOneWidget,
    );
    await closePage(tester);
  });

  testWidgets('signup without marketing selection proceeds without opting in', (
    tester,
  ) async {
    failMarketingPreferences = true;
    await completeSignupForm(tester);
    for (final field in [
      'Suburb', 'Enter Suburb', 'Gender', 'Ethnicity', 'Street Address', 'Pick Date',
    ]) {
      expect(find.text(field, skipOffstage: false), findsNothing);
    }
    for (final channel in ['Email', 'WhatsApp']) {
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, channel),
            )
            .value,
        isFalse,
      );
    }
    await completeSignupVerification(tester);
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    final passwordUpdate = requests.singleWhere(
      (request) =>
          request.url.path == '/auth/v1/user' && request.method == 'PUT',
    );
    expect(
      (jsonDecode(passwordUpdate.body) as Map<String, dynamic>)['password'],
      'Fixture123!',
    );
    expect(
      requests.where(
        (request) =>
            request.url.path.endsWith('/rpc/save_member_marketing_preferences'),
      ),
      isEmpty,
    );
    final savedProfile = requests.firstWhere(
      (request) => request.url.path.endsWith('/profiles') && request.method == 'POST',
    );
    final savedData = jsonDecode(savedProfile.body) as Map<String, dynamic>;
    for (final field in ['suburb', 'gender', 'ethnicity', 'street', 'date_of_birth']) {
      expect(savedData.containsKey(field), isFalse);
    }
    await closePage(tester);
  });

  testWidgets('signup sends verification without including the password', (
    tester,
  ) async {
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    final otpRequests = requests.where(
      (request) => request.url.path == '/auth/v1/otp',
    ).toList();
    expect(otpRequests, hasLength(1));
    expect(otpRequests.single.body, isNot(contains('Fixture123!')));
    final otpData = jsonDecode(otpRequests.single.body) as Map<String, dynamic>;
    expect(otpData['data'], isNot(contains('suburb')));
    expect(
      otpRequests.single.url.queryParameters['redirect_to'],
      'https://locallekker.github.io/signup-otp/',
    );
    expect(find.text('Enter 6-digit OTP'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('signup link fills the matching code and waits for Verify', (
    tester,
  ) async {
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    final service = DeepLinkService();
    service.handleManualLink(signupOtpLink('other@example.com', '111111'));
    await tester.pump();
    await tester.pump();
    final input = find.widgetWithText(TextField, 'Enter 6-digit OTP');
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(
      tester.widget<TextField>(input).decoration!.errorText,
      'This link is for a different email address.',
    );

    service.handleManualLink(signupOtpLink('promo@example.test', '123456'));
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.text, '123456');
    expect(requests.where((r) => r.url.path == '/auth/v1/verify'), isEmpty);

    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();
    final verify = requests.singleWhere((r) => r.url.path == '/auth/v1/verify');
    expect(jsonDecode(verify.body)['token'], '123456');
    await closePage(tester);
  });

  testWidgets('expired linked code is rejected and can be resent', (tester) async {
    failOtpVerification = true;
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    DeepLinkService().handleManualLink(
      signupOtpLink('promo@example.test', '123456'),
    );
    await tester.pump();
    await tester.tap(find.text('Verify'));
    await tester.pumpAndSettle();
    expect(find.text('OTP has expired. Please request a new one.'), findsOneWidget);
    expect(find.byType(PaymentRequiredScreen), findsNothing);
    await tester.tap(find.text('Resend OTP'));
    await tester.pumpAndSettle();
    final input = find.widgetWithText(TextField, 'Enter 6-digit OTP');
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(requests.where((r) => r.url.path == '/auth/v1/otp'), hasLength(2));
    await closePage(tester);
  });

  testWidgets('reopened signup uses the linked code without sending another', (
    tester,
  ) async {
    DeepLinkService().handleManualLink(
      signupOtpLink('promo@example.test', '654321'),
    );
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    final input = find.widgetWithText(TextField, 'Enter 6-digit OTP');
    expect(tester.widget<TextField>(input).controller!.text, '654321');
    expect(requests.where((r) => r.url.path == '/auth/v1/otp'), isEmpty);
    expect(requests.where((r) => r.url.path == '/auth/v1/verify'), isEmpty);
    await tester.tap(find.text('Resend OTP'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(requests.where((r) => r.url.path == '/auth/v1/otp'), hasLength(1));
    await closePage(tester);
  });

  testWidgets('signup shows send errors and allows retry', (tester) async {
    failOtpSend = true;
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Email service unavailable'), findsOneWidget);
    expect(find.text('Send OTP'), findsOneWidget);
    failOtpSend = false;
    await tester.tap(find.text('Send OTP'));
    await tester.pumpAndSettle();
    expect(find.text('Enter 6-digit OTP'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('signup does not continue to payment if password saving fails', (
    tester,
  ) async {
    failPasswordUpdate = true;
    await completeSignupForm(tester);
    await completeSignupVerification(tester);
    expect(find.byType(PaymentRequiredScreen), findsNothing);
    expect(find.textContaining('password could not be saved'), findsOneWidget);
    expect(
      requests.where(
        (request) => request.url.path.endsWith('/rpc/accept_member_terms'),
      ),
      isEmpty,
    );
    await closePage(tester);
  });

  testWidgets('rate-limited signup does not claim a code was sent', (
    tester,
  ) async {
    rateLimitOtpSend = true;
    await completeSignupForm(tester);
    await tester.tap(find.text('Create Account'));
    await tester.pumpAndSettle();
    expect(find.textContaining('rate-limited'), findsOneWidget);
    expect(find.text('Enter 6-digit OTP'), findsNothing);
    expect(find.text('Send OTP'), findsOneWidget);
    rateLimitOtpSend = false;
    await tester.tap(find.text('Send OTP'));
    await tester.pumpAndSettle();
    expect(find.text('Enter 6-digit OTP'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('signup continues when the verified password is already set', (
    tester,
  ) async {
    samePasswordUpdate = true;
    await completeSignupForm(tester);
    await completeSignupVerification(tester);
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    expect(termsAccepted, isTrue);
    await closePage(tester);
  });

  for (final channel in ['Email', 'WhatsApp']) {
    testWidgets('signup saves only the selected $channel marketing opt-in', (
      tester,
    ) async {
      await completeSignupForm(tester);
      final checkbox = find.widgetWithText(CheckboxListTile, channel);
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pump();
      await completeSignupVerification(tester);
      await pumpUntil(tester, find.byType(PaymentRequiredScreen));
      final request = requests.singleWhere(
        (request) =>
            request.url.path.endsWith('/rpc/save_member_marketing_preferences'),
      );
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['p_email_consent'], channel == 'Email');
      expect(body['p_whatsapp_consent'], channel == 'WhatsApp');
      await closePage(tester);
    });
  }

  testWidgets('unchecking existing marketing opt-ins saves both as false', (
    tester,
  ) async {
    existingMarketingConsent = true;
    await completeSignupForm(tester);
    for (final channel in ['Email', 'WhatsApp']) {
      final checkbox = find.widgetWithText(CheckboxListTile, channel);
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      await tester.ensureVisible(checkbox);
      await tester.pumpAndSettle();
      await tester.tap(checkbox);
      await tester.pump();
    }
    await completeSignupVerification(tester);
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    final request = requests.singleWhere(
      (request) =>
          request.url.path.endsWith('/rpc/save_member_marketing_preferences'),
    );
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['p_email_consent'], isFalse);
    expect(body['p_whatsapp_consent'], isFalse);
    await closePage(tester);
  });

  testWidgets('accepting signup terms opens the eligible one-month offer', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: MemberTermsPage()));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.text('Accept & Proceed to Payment'));
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    await pumpUntil(tester, find.textContaining('One Month Free Trial:'));
    expect(
      find.text(
        'One Month Free Trial: Pay R1.00 now, then get 1 month(s) free. '
        'After that, auto-renews at R99.00/month.',
      ),
      findsOneWidget,
    );
    expect(find.text('Proceed to Payment'), findsNothing);
    await tester.ensureVisible(find.text('Activate Entry Offer'));
    await tester.tap(find.text('Activate Entry Offer'));
    await pumpUntil(tester, find.byType(PaymentOptionsScreen));
    final options = tester.widget<PaymentOptionsScreen>(
      find.byType(PaymentOptionsScreen),
    );
    expect(options.selectedPlan, 'promotion_intro');
    expect(options.planDetails['promotion_id'], 'fixture-promotion');
    expect(options.planDetails['participant_id'], 'fixture-participant');
    expect(options.planDetails['free_months'], 1);
    expect(options.planDetails['price'], 1);
    expect(
      requests.where(
        (request) =>
            request.url.path.contains('subscription-billing') ||
            request.url.path.endsWith('/promotion_participant_emails') &&
                request.method != 'GET',
      ),
      isEmpty,
    );
    await closePage(tester);
  });

  testWidgets(
    'failed terms acceptance stays retryable without claiming an offer',
    (tester) async {
      failTerms = true;
      await tester.pumpWidget(const MaterialApp(home: MemberTermsPage()));
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.text('Accept & Proceed to Payment'));
      await tester.pumpAndSettle();
      expect(
        find.text('Failed to save acceptance. Try again.'),
        findsOneWidget,
      );
      expect(find.byType(PaymentRequiredScreen), findsNothing);
      expect(
        requests.where(
          (request) => request.url.path.endsWith(
            '/rpc/check_promo_eligibility_for_email',
          ),
        ),
        isEmpty,
      );
      await closePage(tester);
    },
  );

  testWidgets('ordinary sign-in keeps pending members in browse mode', (
    tester,
  ) async {
    termsAccepted = true;
    profileHasOptionalDetails = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  NavigationService().navigateToHomeAfterAuth(context),
              child: const Text('Sign in'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Sign in'));
    await pumpUntil(tester, find.byType(MembersHomePage));
    expect(find.byType(PaymentRequiredScreen), findsNothing);
    await closePage(tester);
  });

  testWidgets('members can save their profile without deferred details', (
    tester,
  ) async {
    profileHasOptionalDetails = false;
    await tester.pumpWidget(const MaterialApp(home: MemberProfilePage()));
    await pumpUntil(tester, find.byType(ListView));
    final save = find.text('Save Profile Changes');
    await tester.scrollUntilVisible(
      save,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(savedProfileOverrides.containsKey('date_of_birth'), isFalse);
    expect(savedProfileOverrides.containsKey('gender'), isFalse);
    expect(savedProfileOverrides.containsKey('ethnicity'), isFalse);
    expect(savedProfileOverrides['street'], '');
    expect(savedProfileOverrides['suburb'], '');
    await closePage(tester);
  });

  testWidgets('members can add the deferred fields in their profile', (
    tester,
  ) async {
    profileHasOptionalDetails = false;
    await tester.pumpWidget(const MaterialApp(home: MemberProfilePage()));
    await pumpUntil(tester, find.byType(ListView));
    final suburb = find.widgetWithText(TextFormField, 'Suburb (optional)');
    await tester.scrollUntilVisible(
      suburb,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.enterText(suburb, 'New Suburb');
    await tester.scrollUntilVisible(
      find.text('Date of Birth (optional)'),
      -200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.ensureVisible(find.text('Pick Date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pick Date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    for (final entry in {
      'Gender (optional)': 'Other',
      'Ethnicity (optional)': 'Other',
    }.entries) {
      final field = find.widgetWithText(DropdownButtonFormField<String>, entry.key);
      await tester.ensureVisible(field);
      tester.widget<DropdownButton<String>>(
        find.descendant(of: field, matching: find.byType(DropdownButton<String>)),
      ).onChanged!(entry.value);
      await tester.pump();
    }
    final street = find.widgetWithText(TextFormField, 'Street Address (optional)');
    await tester.scrollUntilVisible(
      street,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.enterText(street, '1 Fixture Street');
    final save = find.text('Save Profile Changes');
    await tester.scrollUntilVisible(
      save,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    dropProfileDobUpdate = true;
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('Some profile fields did not persist'), findsOneWidget);
    expect(savedProfileOverrides.containsKey('date_of_birth'), isFalse);
    dropProfileDobUpdate = false;
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(savedProfileOverrides['gender'], 'Other');
    expect(savedProfileOverrides['ethnicity'], 'Other');
    expect(savedProfileOverrides['street'], '1 Fixture Street');
    expect(savedProfileOverrides['suburb'], 'New Suburb');
    expect(savedProfileOverrides['date_of_birth'], isNotNull);
    await closePage(tester);
  });

  testWidgets(
    'signup with accepted terms goes directly to the promotional offer',
    (tester) async {
      termsAccepted = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => NavigationService().navigateToHomeAfterAuth(
                  context,
                  continueToPayment: true,
                ),
                child: const Text('Complete signup'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Complete signup'));
      await pumpUntil(tester, find.byType(PaymentRequiredScreen));
      await pumpUntil(tester, find.textContaining('One Month Free Trial:'));
      await closePage(tester);
    },
  );

  testWidgets('skipping signup payment opens deals instead of the auth page', (
    tester,
  ) async {
    termsAccepted = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () =>
                          NavigationService().navigateToHomeAfterAuth(
                            context,
                            continueToPayment: true,
                          ),
                      child: const Text('Complete signup'),
                    ),
                  ),
                ),
              ),
              child: const Text('Signup/sign-in entry'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Signup/sign-in entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Complete signup'));
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    final skip = find.text('Skip for now – browse deals');
    await tester.ensureVisible(skip);
    await tester.pumpAndSettle();
    await tester.tap(skip);
    await pumpUntil(tester, find.byType(MembersHomePage));
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.text('Signup/sign-in entry', skipOffstage: false),
      findsNothing,
    );
    expect(Supabase.instance.client.auth.currentUser?.id, userId);
    expect(
      requests.where(
        (request) =>
            request.url.path.endsWith('/logout') ||
            request.url.path.contains('subscription-billing'),
      ),
      isEmpty,
    );
    await closePage(tester);
  });

  testWidgets('skipping in-app activation returns to the calling deal page', (
    tester,
  ) async {
    termsAccepted = true;
    var activationReturned = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await MemberActivationService().startActivation(
                  context,
                  potentialSavings: 25,
                );
                activationReturned = true;
              },
              child: const Text('Activate from deal'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Activate from deal'));
    await pumpUntil(tester, find.byType(PaymentRequiredScreen));
    final skip = find.text('Skip for now – browse deals');
    await tester.ensureVisible(skip);
    await tester.pumpAndSettle();
    await tester.tap(skip);
    await tester.pumpAndSettle();
    expect(find.text('Activate from deal'), findsOneWidget);
    expect(find.byType(PaymentRequiredScreen), findsNothing);
    expect(activationReturned, isTrue);
    expect(Supabase.instance.client.auth.currentUser?.id, userId);
    await closePage(tester);
  });

  testWidgets(
    'active membership is not asked to pay again after accepting terms',
    (tester) async {
      termsAccepted = true;
      subscriptionStatus = 'active';
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => NavigationService().navigateToHomeAfterAuth(
                  context,
                  continueToPayment: true,
                ),
                child: const Text('Continue'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Continue'));
      await pumpUntil(tester, find.byType(MembersHomePage));
      expect(find.byType(PaymentRequiredScreen), findsNothing);
      await closePage(tester);
    },
  );
}
