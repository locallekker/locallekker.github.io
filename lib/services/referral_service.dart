import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:logger/logger.dart';
import 'package:play_install_referrer/play_install_referrer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'supabase_service.dart';

/// Sales rep referral programme service.
///
/// Handles:
/// - Capturing the Play Store install referrer (rep QR → Play Store →
///   install) so the rep's code is pre-filled at signup.
/// - Persisting a pending referral code until the member has an
///   authenticated session, then recording it via `record_member_referral`.
/// - Sales rep + admin referral data access.
class ReferralService {
  static final ReferralService _instance = ReferralService._internal();
  factory ReferralService() => _instance;
  ReferralService._internal();

  final Logger _logger = Logger();

  static const String _pendingCodeKey = 'pending_referral_code';
  static const String _pendingSourceKey = 'pending_referral_source';
  static const String _installReferrerCheckedKey = 'install_referrer_checked';

  /// Builds the URL a sales rep's QR code encodes. Scanning routes through
  /// the referral-redirect edge function to the Play Store with the rep's
  /// code in the install referrer.
  String buildReferralQrUrl(String referralCode) {
    final supabaseUrl =
        (dotenv.env['SUPABASE_URL'] ?? '').replaceAll(RegExp(r'/+$'), '');
    return '$supabaseUrl/functions/v1/referral-redirect?code=${Uri.encodeQueryComponent(referralCode)}';
  }

  /// Reads the Play Store install referrer exactly once per install and
  /// stashes any sales rep code it carries. Safe to call on every launch.
  Future<void> captureInstallReferrer() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_installReferrerCheckedKey) == true) return;
      await prefs.setBool(_installReferrerCheckedKey, true);

      final details = await PlayInstallReferrer.installReferrer;
      final referrer = details.installReferrer;
      if (referrer == null || referrer.isEmpty) return;

      final params = Uri.splitQueryString(referrer);
      if (params['utm_source'] != 'sales_rep') return;

      final code = (params['utm_content'] ?? '').trim().toUpperCase();
      if (code.isEmpty) return;

      await prefs.setString(_pendingCodeKey, code);
      await prefs.setString(_pendingSourceKey, 'qr_install');
      _logger.i('ReferralService: captured install referrer code $code');
    } catch (e) {
      // Not installed via Play Store / emulator / referrer unavailable.
      _logger.d('ReferralService: install referrer unavailable: $e');
    }
  }

  /// The referral code waiting to be attached to a new account, if any.
  Future<String?> getPendingCode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_pendingCodeKey);
    } catch (_) {
      return null;
    }
  }

  /// Stores a manually entered code so it survives the signup/OTP flow and
  /// can be retried after login if recording fails mid-signup.
  Future<void> savePendingCode(String code, {String source = 'manual'}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingCodeKey, code.trim().toUpperCase());
      await prefs.setString(_pendingSourceKey, source);
    } catch (e) {
      _logger.w('ReferralService.savePendingCode failed: $e');
    }
  }

  Future<void> clearPendingCode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_pendingCodeKey);
      await prefs.remove(_pendingSourceKey);
    } catch (e) {
      _logger.w('ReferralService.clearPendingCode failed: $e');
    }
  }

  /// Validates a referral code server-side. Returns the rep's first name
  /// when valid, null otherwise.
  Future<String?> validateCode(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return null;
    try {
      final res = await SupabaseService.instance.client.rpc(
        'validate_referral_code',
        params: {'p_code': trimmed},
      );
      if (res is Map && res['valid'] == true) {
        return (res['rep_name'] as String?) ?? '';
      }
      return null;
    } catch (e) {
      _logger.w('ReferralService.validateCode failed: $e');
      return null;
    }
  }

  /// Records the pending referral (if any) against the signed-in member.
  /// Clears the pending code on success or when the code is rejected for a
  /// permanent reason; keeps it for transient failures so it can be retried.
  Future<bool> recordPendingReferral() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString(_pendingCodeKey);
      if (code == null || code.isEmpty) return false;
      final source = prefs.getString(_pendingSourceKey) ?? 'manual';
      return await recordReferral(code, source: source);
    } catch (e) {
      _logger.w('ReferralService.recordPendingReferral failed: $e');
      return false;
    }
  }

  /// Records [code] against the signed-in member via SECURITY DEFINER RPC.
  Future<bool> recordReferral(String code, {String source = 'manual'}) async {
    try {
      final res = await SupabaseService.instance.client.rpc(
        'record_member_referral',
        params: {'p_code': code.trim(), 'p_source': source},
      );
      if (res is Map && res['ok'] == true) {
        _logger.i('ReferralService: referral recorded for code $code');
        await clearPendingCode();
        return true;
      }
      final reason = res is Map ? res['reason']?.toString() : null;
      _logger.w('ReferralService: referral rejected: $reason');
      // Permanent rejections — retrying later can never succeed.
      if (const {
        'invalid_code',
        'self_referral',
        'already_converted',
        'existing_member',
        'referral_already_recorded',
        'not_a_member',
        'invalid_source',
      }.contains(reason)) {
        await clearPendingCode();
      }
      return false;
    } catch (e) {
      _logger.e('ReferralService.recordReferral error: $e');
      return false;
    }
  }

  // ── Sales rep self-service ────────────────────────────────────────────

  /// Summary for the signed-in sales rep: code, counts, commission totals.
  Future<Map<String, dynamic>?> getMySalesRepSummary() async {
    try {
      final res = await SupabaseService.instance.client.rpc(
        'get_my_sales_rep_summary',
      );
      if (res is Map<String, dynamic> && res['ok'] == true) return res;
      if (res is Map && res['ok'] == true) {
        return Map<String, dynamic>.from(res);
      }
      return null;
    } catch (e) {
      _logger.e('ReferralService.getMySalesRepSummary error: $e');
      return null;
    }
  }

  // ── Admin operations ──────────────────────────────────────────────────

  /// Creates a sales rep auth account + referral code. Returns the RPC
  /// payload: {ok, user_id, sales_rep_id, referral_code} or {ok:false,error}.
  Future<Map<String, dynamic>> adminCreateSalesRep({
    required String email,
    required String password,
    required String name,
    required String surname,
    String? contact,
  }) async {
    try {
      final res = await SupabaseService.instance.client.rpc(
        'admin_create_sales_rep',
        params: {
          'payload': {
            'email': email.trim().toLowerCase(),
            'password': password,
            'name': name.trim(),
            'surname': surname.trim(),
            'contact': contact?.trim(),
          },
        },
      );
      if (res is Map) return Map<String, dynamic>.from(res);
      return {'ok': false, 'error': 'unexpected_response'};
    } catch (e) {
      _logger.e('ReferralService.adminCreateSalesRep error: $e');
      return {'ok': false, 'error': e.toString()};
    }
  }

  Future<bool> adminSetSalesRepActive({
    required String salesRepId,
    required bool active,
  }) async {
    try {
      final res = await SupabaseService.instance.client.rpc(
        'admin_set_sales_rep_active',
        params: {'p_sales_rep_id': salesRepId, 'p_active': active},
      );
      return res == true;
    } catch (e) {
      _logger.e('ReferralService.adminSetSalesRepActive error: $e');
      return false;
    }
  }

  /// All sales reps with their pending/converted referral counts.
  Future<List<Map<String, dynamic>>> adminListSalesReps() async {
    final client = SupabaseService.instance.client;
    final reps = await client
        .from('sales_reps')
        .select(
          'id, user_id, full_name, email, contact_number, referral_code, '
          'is_active, created_at, member_referrals(status)',
        )
        .order('created_at', ascending: false);

    return (reps as List).map((raw) {
      final rep = Map<String, dynamic>.from(raw as Map);
      final referrals = (rep.remove('member_referrals') as List? ?? const []);
      rep['converted_count'] = referrals
          .where((r) => (r as Map)['status'] == 'converted')
          .length;
      rep['pending_count'] = referrals
          .where((r) => (r as Map)['status'] == 'pending')
          .length;
      return rep;
    }).toList();
  }

  /// Referrals for one rep, with the referred member's details embedded.
  Future<List<Map<String, dynamic>>> adminListReferralsForRep(
    String salesRepId, {
    required String status,
  }) async {
    final client = SupabaseService.instance.client;
    final rows = await client
        .from('member_referrals')
        .select(
          'id, code_used, source, status, converted_at, created_at, '
          'profiles!member_referrals_referred_user_id_fkey(name, surname, email, contact)',
        )
        .eq('sales_rep_id', salesRepId)
        .eq('status', status)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
  }

  /// Commission (successful payment) rows for one rep.
  Future<List<Map<String, dynamic>>> adminListCommissionsForRep(
    String salesRepId,
  ) async {
    final client = SupabaseService.instance.client;
    final rows = await client
        .from('referral_commissions')
        .select(
          'id, payment_source, payment_reference, purpose, amount_cents, '
          'paid_at, created_at, referral_id, '
          'member_referrals!referral_commissions_referral_id_fkey('
          'profiles!member_referrals_referred_user_id_fkey(name, surname))',
        )
        .eq('sales_rep_id', salesRepId)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
  }
}
