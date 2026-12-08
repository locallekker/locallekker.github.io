import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:local_lekker/core/theme/app_colors.dart';
import 'package:local_lekker/widgets/branded_app_bar.dart';

import '../../services/referral_service.dart';

/// Admin detail view for one sales rep: referral QR, converted signups
/// (payment succeeded + member QR live), pending signups (signed up, not
/// yet paid), and the commission payment history.
class AdminSalesRepDetailScreen extends StatefulWidget {
  final Map<String, dynamic> rep;

  const AdminSalesRepDetailScreen({super.key, required this.rep});

  @override
  State<AdminSalesRepDetailScreen> createState() =>
      _AdminSalesRepDetailScreenState();
}

class _AdminSalesRepDetailScreenState extends State<AdminSalesRepDetailScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late bool _isActive;

  List<Map<String, dynamic>> _converted = [];
  List<Map<String, dynamic>> _pending = [];
  List<Map<String, dynamic>> _payments = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _isActive = widget.rep['is_active'] == true;
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  String get _repId => widget.rep['id'] as String;

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        ReferralService().adminListReferralsForRep(_repId, status: 'converted'),
        ReferralService().adminListReferralsForRep(_repId, status: 'pending'),
        ReferralService().adminListCommissionsForRep(_repId),
      ]);
      if (!mounted) return;
      setState(() {
        _converted = results[0];
        _pending = results[1];
        _payments = results[2];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load referrals: $e')),
      );
    }
  }

  Future<void> _toggleActive() async {
    final target = !_isActive;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(target ? 'Reactivate rep?' : 'Deactivate rep?'),
        content: Text(
          target
              ? 'The referral code will accept new signups again.'
              : 'The referral code will stop accepting new signups. '
                  'Existing referrals and commissions are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(target ? 'Reactivate' : 'Deactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final ok = await ReferralService().adminSetSalesRepActive(
      salesRepId: _repId,
      active: target,
    );
    if (!mounted) return;
    if (ok) {
      setState(() => _isActive = target);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not update the sales rep')),
      );
    }
  }

  String _formatRand(num cents) => 'R${(cents / 100).toStringAsFixed(2)}';

  String _formatDate(dynamic value) {
    final parsed = DateTime.tryParse('$value');
    if (parsed == null) return '';
    return parsed.toLocal().toString().split('.').first;
  }

  String _memberName(Map<String, dynamic>? profile) {
    if (profile == null) return 'Member';
    final name = '${profile['name'] ?? ''} ${profile['surname'] ?? ''}'.trim();
    return name.isEmpty ? 'Member' : name;
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.rep['referral_code'] as String? ?? '';
    final qrUrl = ReferralService().buildReferralQrUrl(code);

    return Scaffold(
      appBar: BrandedAppBar(
        title: Text('${widget.rep['full_name']}'),
        actions: [
          IconButton(
            icon: Icon(
              _isActive ? Icons.block : Icons.check_circle,
              color: _isActive ? Colors.red : Colors.green,
            ),
            tooltip: _isActive ? 'Deactivate' : 'Reactivate',
            onPressed: _toggleActive,
          ),
        ],
      ),
      body: Column(
        children: [
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => _showQrDialog(code, qrUrl),
                    child: QrImageView(
                      data: qrUrl,
                      version: QrVersions.auto,
                      size: 90,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          onTap: () {
                            Clipboard.setData(ClipboardData(text: code));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Code copied')),
                            );
                          },
                          child: Text(
                            code,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 2,
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                        Text('${widget.rep['email']}'),
                        if ((widget.rep['contact_number'] ?? '')
                            .toString()
                            .isNotEmpty)
                          Text('${widget.rep['contact_number']}'),
                        if (!_isActive)
                          const Text(
                            'DEACTIVATED',
                            style: TextStyle(
                              color: Colors.red,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          TabBar(
            controller: _tabController,
            labelColor: AppColors.primary,
            tabs: [
              Tab(text: 'Converted (${_converted.length})'),
              Tab(text: 'Pending (${_pending.length})'),
              Tab(text: 'Payments (${_payments.length})'),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildReferralList(
                        _converted,
                        emptyText: 'No converted signups yet.\n'
                            'Referrals appear here once the member\'s '
                            'subscription payment succeeds and their QR is live.',
                        converted: true,
                      ),
                      _buildReferralList(
                        _pending,
                        emptyText:
                            'No pending signups. Members who used this code '
                            'but have not completed payment appear here.',
                        converted: false,
                      ),
                      _buildPaymentsList(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  void _showQrDialog(String code, String qrUrl) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(code, textAlign: TextAlign.center),
        content: SizedBox(
          width: 280,
          height: 280,
          child: QrImageView(data: qrUrl, version: QrVersions.auto),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: qrUrl));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Referral link copied')),
              );
            },
            child: const Text('Copy Link'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildReferralList(
    List<Map<String, dynamic>> referrals, {
    required String emptyText,
    required bool converted,
  }) {
    if (referrals.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          children: [
            const SizedBox(height: 80),
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  emptyText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.builder(
        itemCount: referrals.length,
        itemBuilder: (context, i) {
          final referral = referrals[i];
          final profile = referral['profiles'] as Map<String, dynamic>?;
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: ListTile(
              leading: Icon(
                converted ? Icons.verified : Icons.hourglass_top,
                color: converted ? Colors.green : Colors.orange,
              ),
              title: Text(_memberName(profile)),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if ((profile?['email'] ?? '').toString().isNotEmpty)
                    Text('${profile!['email']}'),
                  Text(
                    converted
                        ? 'Converted ${_formatDate(referral['converted_at'])}'
                        : 'Signed up ${_formatDate(referral['created_at'])}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              trailing: Text(
                referral['source'] == 'qr_install' ? 'QR' : 'Code',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPaymentsList() {
    if (_payments.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          children: const [
            SizedBox(height: 80),
            Center(
              child: Text(
                'No payments yet.\nEvery successful subscription payment '
                '(signup + renewals) by a referred member appears here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            ),
          ],
        ),
      );
    }

    final totalCents = _payments.fold<num>(
      0,
      (sum, p) => sum + ((p['amount_cents'] as num?) ?? 0),
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Total paid by referred members:',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                _formatRand(totalCents),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadData,
            child: ListView.builder(
              itemCount: _payments.length,
              itemBuilder: (context, i) {
                final payment = _payments[i];
                final referral =
                    payment['member_referrals'] as Map<String, dynamic>?;
                final profile = referral?['profiles'] as Map<String, dynamic>?;
                return Card(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: ListTile(
                    leading:
                        const Icon(Icons.payments, color: AppColors.primary),
                    title: Text(_memberName(profile)),
                    subtitle: Text(
                      '${payment['purpose'] ?? 'subscription'} • '
                      '${_formatDate(payment['paid_at'] ?? payment['created_at'])}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: Text(
                      _formatRand((payment['amount_cents'] as num?) ?? 0),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
