import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:local_lekker/core/theme/app_colors.dart';
import 'package:local_lekker/widgets/branded_app_bar.dart';

import '../../services/referral_service.dart';

/// Admin form that creates a sales rep account (new 'sales_rep' role) and
/// shows the generated referral code + QR on success.
class AdminAddSalesRepScreen extends StatefulWidget {
  const AdminAddSalesRepScreen({super.key});

  @override
  State<AdminAddSalesRepScreen> createState() => _AdminAddSalesRepScreenState();
}

class _AdminAddSalesRepScreenState extends State<AdminAddSalesRepScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _surnameController = TextEditingController();
  final _emailController = TextEditingController();
  final _contactController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _passwordController.text = _generatePassword();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _surnameController.dispose();
    _emailController.dispose();
    _contactController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  String _generatePassword() {
    const chars =
        'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789!@#%';
    final rng = Random.secure();
    return List.generate(12, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _submitting = true);

    final result = await ReferralService().adminCreateSalesRep(
      email: _emailController.text,
      password: _passwordController.text,
      name: _nameController.text,
      surname: _surnameController.text,
      contact: _contactController.text,
    );

    if (!mounted) return;
    setState(() => _submitting = false);

    if (result['ok'] == true) {
      await _showSuccessDialog(result['referral_code'] as String? ?? '');
      if (mounted) Navigator.pop(context, true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not create sales rep: ${result['error']}'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _showSuccessDialog(String code) async {
    final qrUrl = ReferralService().buildReferralQrUrl(code);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Sales Rep Created'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Share these sign-in details with the rep:'),
              const SizedBox(height: 12),
              SelectableText(
                'Email: ${_emailController.text.trim()}\n'
                'Password: ${_passwordController.text}',
              ),
              const Divider(height: 24),
              Text(
                code,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(height: 12),
              QrImageView(data: qrUrl, version: QrVersions.auto, size: 180),
              const SizedBox(height: 8),
              const Text(
                'The rep can also see this code and QR on their own '
                'dashboard after signing in.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(
                ClipboardData(
                  text: 'Local Lekker Sales Rep\n'
                      'Email: ${_emailController.text.trim()}\n'
                      'Password: ${_passwordController.text}\n'
                      'Referral code: $code\n'
                      'Referral link: $qrUrl',
                ),
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Details copied to clipboard')),
              );
            },
            child: const Text('Copy Details'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrandedAppBar(title: const Text('Add Sales Rep')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Name'),
              validator: (v) =>
                  v?.trim().isEmpty ?? true ? 'Please enter a name' : null,
            ),
            TextFormField(
              controller: _surnameController,
              decoration: const InputDecoration(labelText: 'Surname'),
            ),
            TextFormField(
              controller: _emailController,
              decoration: const InputDecoration(labelText: 'Email'),
              keyboardType: TextInputType.emailAddress,
              validator: (v) {
                final value = v?.trim() ?? '';
                if (value.isEmpty) return 'Please enter an email';
                if (!value.contains('@') || !value.contains('.')) {
                  return 'Please enter a valid email';
                }
                return null;
              },
            ),
            TextFormField(
              controller: _contactController,
              decoration:
                  const InputDecoration(labelText: 'Contact Number (optional)'),
              keyboardType: TextInputType.phone,
            ),
            TextFormField(
              controller: _passwordController,
              decoration: InputDecoration(
                labelText: 'Temporary Password',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Generate new password',
                  onPressed: () => setState(
                    () => _passwordController.text = _generatePassword(),
                  ),
                ),
              ),
              validator: (v) =>
                  (v ?? '').length < 8 ? 'At least 8 characters' : null,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.person_add),
              label: Text(_submitting ? 'Creating…' : 'Create Sales Rep'),
            ),
            const SizedBox(height: 12),
            const Text(
              'A unique referral code and QR are generated automatically. '
              'Referred signups appear under this rep once the member\'s '
              'subscription payment succeeds and their QR is live.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }
}
