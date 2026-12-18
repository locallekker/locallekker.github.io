import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_lekker/services/deep_link_service.dart';

String signupLink(String email, String code) {
  final encoded = utf8
      .encode(email)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'https://locallekker.github.io/signup-otp/#email_hex=$encoded&code=$code';
}

void main() {
  test('deep links do not log their contents or authentication tokens', () async {
    final service = DeepLinkService();
    final events = <String?>[];
    final subscription = service.linkStream.listen(events.add);
    final logs = <String>[];

    await runZoned(
      () async {
        service.handleManualLink(
          'locallekker://auth/callback#access_token=secret-reset'
          '&refresh_token=secret-refresh&type=recovery',
        );
        service.handleManualLink(
          'locallekker://auth/callback#access_token=secret-signup&type=signup',
        );
        service.handleManualLink(
          'locallekker://auth/callback#access_token=secret-invite&type=invite',
        );
        service.handleManualLink(
          'locallekker://payment/callback?reference=secret-payment',
        );
        await Future<void>.delayed(Duration.zero);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => logs.add(line),
      ),
    );

    expect(events, contains('password_reset:secret-reset:secret-refresh'));
    expect(events, contains('signup_confirmation:secret-signup:null'));
    expect(events, contains('invite:secret-invite:null'));
    expect(events, contains('payment_callback:secret-payment'));
    expect(logs.join('\n'), isNot(contains('secret-')));
    await subscription.cancel();
  });

  test('signup links are matched to the email and consumed once', () async {
    final service = DeepLinkService();
    final url = signupLink('Access_token+test@example.com', '123456');
    expect(url, isNot(contains('access_token')));
    service.handleManualLink(url);

    expect(service.takeSignupOtp('other@example.com'), isNull);
    final link = service.takeSignupOtp(' access_token+test@example.com ');
    expect(link?.email, 'access_token+test@example.com');
    expect(link?.code, '123456');
    expect(service.takeSignupOtp('access_token+test@example.com'), isNull);
  });

  test(
    'invalid signup links are rejected without logging their contents',
    () async {
      final service = DeepLinkService();
      final events = <String?>[];
      final logs = <String>[];
      final subscription = service.linkStream.listen(events.add);
      await runZoned(
        () async {
          service.handleManualLink(signupLink('member@example.com', 'secret'));
          service.handleManualLink(
            'https://locallekker.github.io/signup-otp/'
            '#email_hex=not-hex&code=123456',
          );
          service.handleManualLink(
            'https://other.example/signup-otp/'
            '#email_hex=6d656d626572406578616d706c652e636f6d&code=123456',
          );
          await Future<void>.delayed(Duration.zero);
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => logs.add(line),
        ),
      );
      expect(events, ['signup_otp_invalid', 'signup_otp_invalid']);
      expect(service.pendingSignupOtp, isNull);
      expect(logs.join('\n'), isNot(contains('secret')));
      await subscription.cancel();
    },
  );
}
