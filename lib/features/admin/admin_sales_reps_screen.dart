import 'package:flutter/material.dart';
import 'package:local_lekker/core/theme/app_colors.dart';

import '../../services/referral_service.dart';
import 'admin_add_sales_rep_screen.dart';
import 'admin_sales_rep_detail_screen.dart';

/// Admin "Sales Reps" section: lists every rep with their referral code and
/// converted/pending signup counts. Converted counts only include members
/// whose subscription payment succeeded and whose QR is live.
class AdminSalesRepsScreen extends StatefulWidget {
  const AdminSalesRepsScreen({super.key});

  @override
  State<AdminSalesRepsScreen> createState() => AdminSalesRepsScreenState();
}

class AdminSalesRepsScreenState extends State<AdminSalesRepsScreen> {
  /// Public entry point used by the parent dashboard's AppBar action.
  Future<void> navigateToAddSalesRep() => _navigateToAddSalesRep();

  List<Map<String, dynamic>> _reps = [];
  bool _isLoading = true;
  String? _error;
  String _searchQuery = '';
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadReps();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadReps() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final reps = await ReferralService().adminListSalesReps();
      if (!mounted) return;
      setState(() {
        _reps = reps;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load sales reps: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _navigateToAddSalesRep() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AdminAddSalesRepScreen()),
    );
    if (created == true) _loadReps();
  }

  List<Map<String, dynamic>> get _filteredReps {
    if (_searchQuery.isEmpty) return _reps;
    final q = _searchQuery.toLowerCase();
    return _reps.where((rep) {
      return '${rep['full_name']}'.toLowerCase().contains(q) ||
          '${rep['email']}'.toLowerCase().contains(q) ||
          '${rep['referral_code']}'.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search by name, email or code',
                prefixIcon: const Icon(Icons.search),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!))
                    : RefreshIndicator(
                        onRefresh: _loadReps,
                        child: _filteredReps.isEmpty
                            ? ListView(
                                children: const [
                                  SizedBox(height: 120),
                                  Center(
                                    child: Text(
                                      'No sales reps yet.\nUse the + button '
                                      'above to create one.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: Colors.grey),
                                    ),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                itemCount: _filteredReps.length,
                                itemBuilder: (context, i) =>
                                    _buildRepTile(_filteredReps[i]),
                              ),
                      ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _navigateToAddSalesRep,
        tooltip: 'Add Sales Rep',
        child: const Icon(Icons.person_add),
      ),
    );
  }

  Widget _buildRepTile(Map<String, dynamic> rep) {
    final isActive = rep['is_active'] == true;
    final converted = rep['converted_count'] ?? 0;
    final pending = rep['pending_count'] ?? 0;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: isActive ? AppColors.primary : Colors.grey,
          child: const Icon(Icons.badge, color: Colors.white),
        ),
        title: Text(
          '${rep['full_name']}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${rep['email']}'),
            Text(
              'Code: ${rep['referral_code']}'
              '${isActive ? '' : '  •  DEACTIVATED'}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isActive ? AppColors.primary : Colors.red,
              ),
            ),
          ],
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '$converted converted',
              style: const TextStyle(
                color: Colors.green,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
            Text(
              '$pending pending',
              style: const TextStyle(color: Colors.orange, fontSize: 12),
            ),
          ],
        ),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AdminSalesRepDetailScreen(rep: rep),
            ),
          );
          _loadReps();
        },
      ),
    );
  }
}
