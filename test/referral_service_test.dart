import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:local_lekker/services/referral_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReferralService.buildReferralQrUrl', () {
    test('builds the referral-redirect URL from SUPABASE_URL', () {
      dotenv.loadFromString(
        envString: 'SUPABASE_URL=https://example.supabase.co',
      );
      final url = ReferralService().buildReferralQrUrl('LL7K3M9A');
      expect(
        url,
        'https://example.supabase.co/functions/v1/referral-redirect?code=LL7K3M9A',
      );
    });

    test('strips trailing slashes and URL-encodes the code', () {
      dotenv.loadFromString(
        envString: 'SUPABASE_URL=https://example.supabase.co//',
      );
      final url = ReferralService().buildReferralQrUrl('LL 7&9');
      expect(url, startsWith('https://example.supabase.co/functions/'));
      expect(url, endsWith('?code=LL+7%269'));
    });
  });

  group('ReferralService pending code persistence', () {
    test('saves normalized code and source, then clears it', () async {
      SharedPreferences.setMockInitialValues({});
      final service = ReferralService();

      await service.savePendingCode('  ll7k3m9a ', source: 'qr_install');
      expect(await service.getPendingCode(), 'LL7K3M9A');

      await service.clearPendingCode();
      expect(await service.getPendingCode(), isNull);
    });

    test('recordPendingReferral is a no-op without a pending code', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ReferralService().recordPendingReferral(), isFalse);
    });
  });
}
