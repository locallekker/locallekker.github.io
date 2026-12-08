import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:local_lekker/core/theme/app_colors.dart';
import 'package:local_lekker/widgets/branded_app_bar.dart';

import '../../services/referral_service.dart';
import '../../services/supabase_service.dart';
import '../auth/welcome_page.dart';

/// Home screen for the 'sales_rep' role: shows the rep's unique referral
/// code, the shareable QR (Play Store redirect), and signup/commission
/// stats. Referral conversions only appear once the referred member's
/// subscription payment succeeded and their QR is live.
class SalesRepHomePage extends StatefulWidget {
  const SalesRepHomePage({super.key});

  @override
  State<SalesRepHomePage> createState() => _SalesRepHomePageState();
}

class _SalesRepHomePageState extends State<SalesRepHomePage> {
  Map<String, dynamic>? _summary;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  Future<void> _loadSummary() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final summary = await ReferralService().getMySalesRepSummary();
    if (!mounted) return;
    setState(() {
      _summary = summary;
      _loading = false;
      if (summary == null) {
        _error = 'Could not load your sales rep profile. Pull to retry.';
      }
    });
  }

  Future<void> _signOut() async {
    await SupabaseService.instance.signOut();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const WelcomePage()),
      (route) => false,
    );
  }

  String _formatRand(num cents) => 'R${(cents / 100).toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrandedAppBar(
        title: const Text('Sales Rep Dashboard'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Sign out',
            onPressed: _signOut,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadSummary,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? ListView(
                    children: [
                      const SizedBox(height: 120),
                      Center(child: Text(_error!)),
                    ],
                  )
                : _buildContent(),
      ),
    );
  }

  Widget _buildContent() {
    final summary = _summary!;
    final code = summary['referral_code'] as String? ?? '';
    final isActive = summary['is_active'] == true;
    final qrUrl = ReferralService().buildReferralQrUrl(code);
    final conversions =
        (summary['recent_conversions'] as List?) ?? const <dynamic>[];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!isActive)
          Card(
            color: Colors.red.shade50,
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Your referral code has been deactivated. '
                'Contact the Local Lekker admin.',
                style: TextStyle(color: Colors.red),
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(
                  'Your Referral Code',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Referral code copied')),
                    );
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        code,
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                          color: AppColors.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(Icons.copy, size: 18),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: QrImageView(
                    data: qrUrl,
                    version: QrVersions.auto,
                    size: 220,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'New members scan this QR to install Local Lekker with '
                  'your code applied automatically.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: _statCard(
                'Converted',
                '${summary['converted_count'] ?? 0}',
                Icons.verified,
                Colors.green,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _statCard(
                'Pending',
                '${summary['pending_count'] ?? 0}',
                Icons.hourglass_top,
                Colors.orange,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _statCard(
                'Payments',
                '${summary['payments_count'] ?? 0}',
                Icons.payments,
                AppColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _statCard(
                'Total Paid',
                _formatRand((summary['payments_total_cents'] as num?) ?? 0),
                Icons.account_balance_wallet,
                AppColors.primary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          'Converted Signups',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (conversions.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                'No converted signups yet.\nConversions appear once a member '
                'you referred completes their subscription payment.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            ),
          )
        else
          ...conversions.map((c) {
            final conv = c as Map;
            final when = DateTime.tryParse('${conv['converted_at']}');
            return Card(
              child: ListTile(
                leading: const Icon(Icons.person, color: AppColors.primary),
                title: Text('${conv['name'] ?? 'Member'}'),
                subtitle: when != null
                    ? Text(
                        'Converted ${when.toLocal().toString().split('.').first}',
                      )
                    : null,
                trailing:
                    const Icon(Icons.verified, color: Colors.green, size: 20),
              ),
            );
          }),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _statCard(String label, String value, IconData icon, Color color) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Icon(icon, color: color),
            const SizedBox(height: 6),
            Text(
              value,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}
