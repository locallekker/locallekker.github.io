import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logger/logger.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/admin_service.dart';
import 'package:local_lekker/core/theme/app_colors.dart';
import '../../widgets/profile_photo.dart';

enum _MemberTab { active, pending, deactivated }

class AdminMembersScreen extends StatefulWidget {
  const AdminMembersScreen({super.key});

  @override
  State<AdminMembersScreen> createState() => _AdminMembersScreenState();
}

class _AdminMembersScreenState extends State<AdminMembersScreen>
    with SingleTickerProviderStateMixin {
  final _logger = Logger();
  final _adminService = AdminService();
  final _supabase = Supabase.instance.client;
  final _searchController = TextEditingController();

  late TabController _tabController;
  List<Map<String, dynamic>> _activeMembers = [];
  List<Map<String, dynamic>> _pendingMembers = [];
  List<Map<String, dynamic>> _deactivatedMembers = [];
  bool _isLoading = true;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadMembers();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadMembers() async {
    setState(() => _isLoading = true);
    try {
      final allNonDeactivated = await _supabase
          .from('profiles')
          .select('*')
          .eq('role', 'member')
          .or('is_deactivated.is.null,is_deactivated.eq.false')
          .order('created_at', ascending: false);

      final deactivated = await _adminService.getDeactivatedMembers();
      final contactStatusRows = await _supabase.rpc(
        'get_admin_member_signup_contact_statuses',
      );
      final contactStatuses = <String, Map<String, dynamic>>{
        for (final row in contactStatusRows as List)
          row['user_id'].toString(): Map<String, dynamic>.from(row as Map),
      };
      final promotionProgress = <String, Map<String, dynamic>>{};
      var promotionProgressUnavailable = false;
      try {
        final promotionRows = await _supabase.rpc(
          'get_admin_member_promotion_progress',
        );
        for (final row in promotionRows as List) {
          promotionProgress[row['user_id'].toString()] =
              Map<String, dynamic>.from(row['progress'] as Map);
        }
      } catch (e) {
        _logger.e('Failed to load promotion progress: $e');
        promotionProgressUnavailable = true;
      }

      // Split non-deactivated members by subscription status
      final active = <Map<String, dynamic>>[];
      final pending = <Map<String, dynamic>>[];
      for (final m in allNonDeactivated) {
        final member = Map<String, dynamic>.from(m);
        final contactStatus = contactStatuses[member['id'].toString()];
        if (contactStatus != null) {
          member['signup_reminder_status'] = contactStatus;
        }
        member['promotion_progress'] =
            promotionProgress[member['id'].toString()];
        final sub = (m['subscription'] ?? '').toString().toLowerCase();
        if (sub == 'active') {
          active.add(member);
        } else {
          pending.add(member);
        }
      }

      if (!mounted) return;
      setState(() {
        _activeMembers = active;
        _pendingMembers = pending;
        _deactivatedMembers = deactivated.map((member) {
          return {
            ...member,
            'promotion_progress': promotionProgress[member['id'].toString()],
          };
        }).toList();
        _isLoading = false;
      });
      if (promotionProgressUnavailable) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Promotion progress is unavailable.')),
        );
      }
    } catch (e) {
      _logger.e('Error loading members: $e');
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to load members: $e')));
    }
  }

  List<Map<String, dynamic>> _filteredList(List<Map<String, dynamic>> list) {
    if (_searchQuery.isEmpty) return list;
    final q = _searchQuery.toLowerCase();
    return list.where((m) {
      final name = '${m['name'] ?? ''} ${m['surname'] ?? ''}'.toLowerCase();
      final email = (m['email'] ?? '').toString().toLowerCase();
      final phone = (m['contact'] ?? '').toString().toLowerCase();
      return name.contains(q) || email.contains(q) || phone.contains(q);
    }).toList();
  }

  Widget _buildMemberProfilePhoto({
    required String? imageUrl,
    required String displayName,
    required bool isActive,
    required bool isDeactivated,
  }) {
    final photo = ProfilePhoto(
      imageUrl: imageUrl,
      displayName: displayName,
      size: 40,
      backgroundColor: isDeactivated
          ? Colors.grey.shade300
          : isActive
          ? AppColors.primarySwatch.shade100
          : Colors.orange.shade100,
      foregroundColor: isDeactivated
          ? Colors.grey.shade600
          : isActive
          ? AppColors.primarySwatch.shade700
          : Colors.orange.shade700,
    );
    if (imageUrl == null || imageUrl.isEmpty) return photo;

    return Semantics(
      button: true,
      label: 'View $displayName profile photo',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => _showMemberProfilePhoto(imageUrl, displayName),
        child: photo,
      ),
    );
  }

  void _showMemberProfilePhoto(String imageUrl, String memberName) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final screenSize = MediaQuery.sizeOf(dialogContext);
        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: screenSize.width * 0.92,
              maxHeight: screenSize.height * 0.86,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$memberName profile photo',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        icon: const Icon(Icons.close),
                        tooltip: 'Close photo',
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: InteractiveViewer(
                      minScale: 1,
                      maxScale: 4,
                      child: Image.network(
                        imageUrl,
                        fit: BoxFit.contain,
                        loadingBuilder: (context, child, loadingProgress) {
                          if (loadingProgress == null) return child;
                          return const SizedBox(
                            width: 200,
                            height: 200,
                            child: Center(child: CircularProgressIndicator()),
                          );
                        },
                        errorBuilder: (context, error, stackTrace) {
                          return SizedBox(
                            width: 200,
                            height: 200,
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.broken_image_outlined,
                                    size: 48,
                                    color: Colors.grey.shade600,
                                  ),
                                  const SizedBox(height: 8),
                                  const Text('Photo could not be loaded'),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _deactivateMember(Map<String, dynamic> member) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Deactivate Member'),
        content: Text(
          'Deactivate ${member['name'] ?? ''} ${member['surname'] ?? ''}?\n\n'
          'This will cancel their subscription, disable QR codes, and hide them from the platform.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Deactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final result = await _adminService.deactivateMember(member['id']);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['provider_cancellation_pending'] == true
                ? 'Member deactivated. Paystack cancellation is not yet confirmed; admin review is required.'
                : 'Member deactivated successfully',
          ),
        ),
      );
      _loadMembers();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to deactivate: $e')));
    }
  }

  Future<void> _reviewPromotion(Map<String, dynamic> member) async {
    final progress = member['promotion_progress'] as Map<String, dynamic>?;
    final subscriptionId = progress?['subscription_id'] as String?;
    if (subscriptionId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Subscription details are unavailable.')),
      );
      return;
    }
    final review = await showDialog<_PromotionReview>(
      context: context,
      builder: (context) => _PromotionReviewDialog(
        memberName: '${member['name'] ?? ''} ${member['surname'] ?? ''}'.trim(),
      ),
    );
    if (review == null || !mounted) return;
    try {
      await _supabase.rpc(
        'review_subscription_promotion',
        params: {
          'p_subscription_id': subscriptionId,
          'p_period_start': review.start.toIso8601String(),
          'p_period_end': review.end?.toIso8601String(),
          'p_free_months': review.months,
          'p_lifetime': review.lifetime,
          'p_evidence': review.evidence,
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Promotion review saved.')));
      await _loadMembers();
    } catch (e) {
      _logger.e('Failed to save promotion review: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save promotion review: $e')),
      );
    }
  }

  Future<void> _reactivateMember(Map<String, dynamic> member) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reactivate Member'),
        content: Text(
          'Reactivate ${member['name'] ?? ''} ${member['surname'] ?? ''}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.primary),
            child: const Text('Reactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _adminService.reactivateMember(member['id']);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Member reactivated successfully')),
      );
      _loadMembers();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to reactivate: $e')));
    }
  }

  Future<void> _emailMember(String email) async {
    final uri = Uri(scheme: 'mailto', path: email);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No email app is available')),
      );
    }
  }

  Future<void> _copyMemberPhone(String phone) async {
    await Clipboard.setData(ClipboardData(text: phone));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Phone number copied')));
  }

  Future<void> _deleteMember(Map<String, dynamic> member) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Permanently Delete Member'),
        content: Text(
          'WARNING: This will permanently delete ALL data for '
          '${member['name'] ?? ''} ${member['surname'] ?? ''} including their '
          'profile, subscriptions, QR codes, payments, and auth account.\n\n'
          'This action cannot be undone. They will need to re-signup to return.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    // Show a non-dismissible progress dialog so the admin can see something
    // is happening. The full delete chain (Paystack cancel + RPC + auth
    // Edge Function with retries) can take 30+ seconds.
    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Deleting member…')),
          ],
        ),
      ),
    );

    void closeProgress() {
      if (!mounted) return;
      // Pop only the progress dialog, not the underlying screen.
      Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      await _adminService
          .deleteMember(member['id'])
          .timeout(const Duration(minutes: 2));
      closeProgress();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Member completely deleted (data + auth account)'),
          backgroundColor: Colors.green,
        ),
      );
      _loadMembers();
    } catch (e) {
      closeProgress();
      if (!mounted) return;
      final errorMsg = e.toString();
      // A TimeoutException means the operation exceeded the 2-minute budget.
      // The DB data is almost certainly deleted by then; only the auth account
      // deletion (Edge Function) may be incomplete.
      final isTimeout =
          e is TimeoutException ||
          errorMsg.contains('TimeoutException') ||
          errorMsg.contains('Future not completed');
      final isPartialDelete =
          isTimeout ||
          errorMsg.contains('auth account removal failed') ||
          errorMsg.contains('Failed to delete auth user');

      if (isPartialDelete) {
        // Data deleted but auth remains - offer retry
        final retryConfirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Auth Deletion Failed'),
            content: const Text(
              'Member data was deleted but the auth account could not be removed '
              '(server timeout). The member may still be able to log in.\n\n'
              'Would you like to retry deleting the auth account?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Retry Delete Auth'),
              ),
            ],
          ),
        );
        if (retryConfirmed == true && mounted) {
          try {
            await _adminService.retryDeleteAuthUser(member['id']);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Auth account deleted successfully!'),
                backgroundColor: Colors.green,
              ),
            );
          } catch (retryError) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Auth deletion still failing: $retryError'),
                backgroundColor: Colors.red,
                duration: const Duration(seconds: 8),
              ),
            );
          }
        }
        _loadMembers();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 8),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Search bar
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search members...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              filled: true,
              fillColor: Colors.grey.shade50,
            ),
            onChanged: (v) => setState(() => _searchQuery = v),
          ),
        ),
        // Tabs
        TabBar(
          controller: _tabController,
          labelColor: AppColors.primary,
          unselectedLabelColor: Colors.grey,
          tabs: [
            Tab(text: 'Active (${_activeMembers.length})'),
            Tab(text: 'Pending (${_pendingMembers.length})'),
            Tab(text: 'Deactivated (${_deactivatedMembers.length})'),
          ],
        ),
        // Content
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : TabBarView(
                  controller: _tabController,
                  children: [
                    _buildMemberList(
                      _filteredList(_activeMembers),
                      status: _MemberTab.active,
                    ),
                    _buildMemberList(
                      _filteredList(_pendingMembers),
                      status: _MemberTab.pending,
                    ),
                    _buildMemberList(
                      _filteredList(_deactivatedMembers),
                      status: _MemberTab.deactivated,
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildMemberList(
    List<Map<String, dynamic>> members, {
    required _MemberTab status,
  }) {
    final isActive = status == _MemberTab.active;
    final isDeactivated = status == _MemberTab.deactivated;

    if (members.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.people_outline, size: 64, color: Colors.grey.shade300),
            const SizedBox(height: 16),
            Text(
              _searchQuery.isNotEmpty
                  ? 'No members match your search'
                  : isActive
                  ? 'No active members'
                  : isDeactivated
                  ? 'No deactivated members'
                  : 'No pending members',
              style: TextStyle(fontSize: 16, color: Colors.grey.shade600),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadMembers,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: members.length,
        itemBuilder: (context, index) {
          final m = members[index];
          final name = '${m['name'] ?? 'Unknown'} ${m['surname'] ?? ''}'.trim();
          final email = (m['email'] ?? '').toString().trim();
          final phone = (m['contact'] ?? '').toString().trim();
          final city = m['city'] ?? '';
          final profilePhotoUrl = (m['profile_photo_url'] as String?)?.trim();
          final promotionProgress =
              m['promotion_progress'] as Map<String, dynamic>?;
          final reminderStatus =
              m['signup_reminder_status'] as Map<String, dynamic>?;
          final optedOutAt = reminderStatus?['opted_out_at'] != null
              ? DateTime.tryParse(reminderStatus!['opted_out_at'].toString())
              : null;
          final openedAt = reminderStatus?['opened_at'] != null
              ? DateTime.tryParse(reminderStatus!['opened_at'].toString())
              : null;
          final reminderSentAt = reminderStatus?['reminder_sent_at'] != null
              ? DateTime.tryParse(
                  reminderStatus!['reminder_sent_at'].toString(),
                )
              : null;
          final openCount =
              (reminderStatus?['open_count'] as num?)?.toInt() ?? 0;
          // Show the right status label per tab
          final String statusLabel;
          final Color statusColor;
          if (isDeactivated) {
            statusLabel = 'deactivated';
            statusColor = Colors.red;
          } else {
            final sub = (m['subscription'] ?? 'unknown')
                .toString()
                .toLowerCase();
            statusLabel = sub;
            statusColor = sub == 'active' ? Colors.green : Colors.orange;
          }
          final createdAt = m['created_at'] != null
              ? DateTime.tryParse(m['created_at'].toString())
              : null;

          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            child: ListTile(
              leading: _buildMemberProfilePhoto(
                imageUrl: profilePhotoUrl,
                displayName: name,
                isActive: isActive,
                isDeactivated: isDeactivated,
              ),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (status == _MemberTab.pending)
                    Text(
                      'Stopped after email verification, before subscription payment',
                      style: TextStyle(
                        color: Colors.orange.shade800,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (email.isNotEmpty)
                    InkWell(
                      onTap: optedOutAt == null
                          ? () => _emailMember(email)
                          : null,
                      child: SizedBox(
                        width: double.infinity,
                        child: Row(
                          children: [
                            Icon(
                              optedOutAt == null
                                  ? Icons.email_outlined
                                  : Icons.unsubscribe_outlined,
                              size: 15,
                              color: optedOutAt == null
                                  ? Colors.blue.shade700
                                  : Colors.red.shade700,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                email,
                                style: TextStyle(
                                  color: optedOutAt == null
                                      ? Colors.blue.shade700
                                      : Colors.red.shade700,
                                  fontSize: 13,
                                  decoration: optedOutAt == null
                                      ? TextDecoration.underline
                                      : TextDecoration.none,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Text(
                      'No email',
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        fontSize: 13,
                      ),
                    ),
                  if (phone.isNotEmpty)
                    InkWell(
                      onTap: () => _copyMemberPhone(phone),
                      child: SizedBox(
                        width: double.infinity,
                        child: Row(
                          children: [
                            Icon(
                              Icons.phone_outlined,
                              size: 15,
                              color: Colors.blue.shade700,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              phone,
                              style: TextStyle(
                                color: Colors.blue.shade700,
                                fontSize: 13,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Icon(
                              Icons.copy,
                              size: 13,
                              color: Colors.grey.shade600,
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (city.isNotEmpty)
                    Text(
                      city,
                      style: TextStyle(
                        color: Colors.grey.shade500,
                        fontSize: 12,
                      ),
                    ),
                  if (promotionProgress != null)
                    _buildPromotionProgress(promotionProgress),
                  if (status == _MemberTab.pending && optedOutAt != null)
                    _ContactStatusRow(
                      icon: Icons.do_not_disturb_alt_outlined,
                      text:
                          'Opted out ${_formatDateTime(optedOutAt)} - do not contact',
                      color: Colors.red.shade700,
                    )
                  else if (status == _MemberTab.pending && openedAt != null)
                    _ContactStatusRow(
                      icon: Icons.open_in_new,
                      text:
                          'Opened reminder link ${_formatDateTime(openedAt)} ($openCount ${openCount == 1 ? 'time' : 'times'}); subscription still pending',
                      color: Colors.blue.shade700,
                    )
                  else if (status == _MemberTab.pending &&
                      reminderSentAt != null)
                    _ContactStatusRow(
                      icon: Icons.mark_email_read_outlined,
                      text: 'Reminder sent ${_formatDateTime(reminderSentAt)}',
                      color: Colors.teal.shade700,
                    ),
                  Row(
                    children: [
                      _StatusChip(label: statusLabel, color: statusColor),
                      if (createdAt != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          'Joined ${_formatDate(createdAt)}',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              isThreeLine: true,
              trailing: PopupMenuButton<String>(
                onSelected: (action) {
                  switch (action) {
                    case 'deactivate':
                      _deactivateMember(m);
                      break;
                    case 'reactivate':
                      _reactivateMember(m);
                      break;
                    case 'delete':
                      _deleteMember(m);
                      break;
                    case 'review_promotion':
                      _reviewPromotion(m);
                      break;
                  }
                },
                itemBuilder: (ctx) => [
                  if (promotionProgress?['state'] == 'review')
                    const PopupMenuItem(
                      value: 'review_promotion',
                      child: ListTile(
                        leading: Icon(Icons.fact_check_outlined),
                        title: Text('Review promotion'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  if (!isDeactivated)
                    const PopupMenuItem(
                      value: 'deactivate',
                      child: ListTile(
                        leading: Icon(Icons.block, color: Colors.orange),
                        title: Text('Deactivate'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  if (isDeactivated)
                    const PopupMenuItem(
                      value: 'reactivate',
                      child: ListTile(
                        leading: Icon(
                          Icons.check_circle,
                          color: AppColors.primary,
                        ),
                        title: Text('Reactivate'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      leading: Icon(Icons.delete_forever, color: Colors.red),
                      title: Text('Delete'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPromotionProgress(Map<String, dynamic> progress) {
    final state = progress['state'];
    final providerManaged = progress['provider_managed'] == true;
    final providerReconciliationRequired =
        progress['provider_reconciliation_required'] == true;
    final end = DateTime.tryParse(
      progress['free_period_end']?.toString() ?? '',
    )?.toLocal();
    final String text;
    if (state == 'free_period' || state == 'complete') {
      final elapsed = progress['months_elapsed'];
      final total = progress['months_total'];
      text =
          'Free months: $elapsed of $total completed'
          '${end != null ? ' · ends ${_formatDate(end)}' : ''}';
    } else if (state == 'lifetime') {
      text = 'Lifetime promotion';
    } else if (state == 'not_promotional') {
      text = 'Paystack-managed subscription';
    } else {
      text = 'Promotion terms need review; app renewal blocked';
    }
    return _ContactStatusRow(
      icon: Icons.card_giftcard_outlined,
      text: providerManaged
          ? '$text · Paystack billing needs reconciliation'
                '${progress['provider_code_present'] == false ? ' (subscription code missing)' : ''}'
          : providerReconciliationRequired
          ? '$text · App renewal blocked pending Paystack reconciliation'
          : text,
      color:
          state == 'review' || providerManaged || providerReconciliationRequired
          ? Colors.orange.shade800
          : Colors.teal.shade700,
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day}/${date.month}/${date.year}';
  }

  String _formatDateTime(DateTime date) {
    final local = date.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '${_formatDate(local)} $hour:$minute';
  }
}

class _PromotionReview {
  const _PromotionReview({
    required this.start,
    required this.end,
    required this.months,
    required this.lifetime,
    required this.evidence,
  });

  final DateTime start;
  final DateTime? end;
  final int? months;
  final bool lifetime;
  final String evidence;
}

class _PromotionReviewDialog extends StatefulWidget {
  const _PromotionReviewDialog({required this.memberName});

  final String memberName;

  @override
  State<_PromotionReviewDialog> createState() => _PromotionReviewDialogState();
}

class _PromotionReviewDialogState extends State<_PromotionReviewDialog> {
  final _form = GlobalKey<FormState>();
  final _start = TextEditingController();
  final _end = TextEditingController();
  final _months = TextEditingController();
  final _evidence = TextEditingController();
  bool _lifetime = false;
  bool _confirmed = false;

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    _months.dispose();
    _evidence.dispose();
    super.dispose();
  }

  DateTime? _utcTimestamp(String text) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$').hasMatch(text)) {
      return null;
    }
    final parsed = DateTime.tryParse(text);
    if (parsed == null ||
        parsed.toIso8601String() != '${text.substring(0, 19)}.000Z') {
      return null;
    }
    return parsed;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Review ${widget.memberName}\'s promotion'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Use the original verified terms, not an estimate. Saving may '
                'allow an automatic renewal when due. This does not cancel or '
                'change a Paystack-managed subscription.',
              ),
              TextFormField(
                controller: _start,
                decoration: const InputDecoration(
                  labelText: 'Free period start (UTC)',
                  hintText: '2026-01-31T10:00:00Z',
                ),
                validator: (value) => _utcTimestamp(value?.trim() ?? '') == null
                    ? 'Enter a UTC timestamp as YYYY-MM-DDTHH:MM:SSZ'
                    : null,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Lifetime promotion'),
                value: _lifetime,
                onChanged: (value) => setState(() => _lifetime = value),
              ),
              if (!_lifetime) ...[
                TextFormField(
                  controller: _end,
                  decoration: const InputDecoration(
                    labelText: 'Free period end (UTC)',
                    hintText: '2026-04-30T10:00:00Z',
                  ),
                  validator: (value) =>
                      _utcTimestamp(value?.trim() ?? '') == null
                      ? 'Enter a UTC timestamp as YYYY-MM-DDTHH:MM:SSZ'
                      : null,
                ),
                TextFormField(
                  controller: _months,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Free months'),
                  validator: (value) {
                    final months = int.tryParse(value?.trim() ?? '');
                    return months == null || months < 1 || months > 1200
                        ? 'Enter a whole number from 1 to 1200'
                        : null;
                  },
                ),
              ],
              TextFormField(
                controller: _evidence,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Evidence reference',
                  helperText:
                      'Identify the records checked; do not enter secrets.',
                ),
                validator: (value) => (value?.trim().length ?? 0) < 12
                    ? 'Provide at least 12 characters of evidence'
                    : null,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('I verified the original promotion terms.'),
                value: _confirmed,
                onChanged: (value) =>
                    setState(() => _confirmed = value == true),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: !_confirmed
              ? null
              : () {
                  if (!_form.currentState!.validate()) return;
                  Navigator.pop(
                    context,
                    _PromotionReview(
                      start: _utcTimestamp(_start.text.trim())!,
                      end: _lifetime ? null : _utcTimestamp(_end.text.trim()),
                      months: _lifetime ? null : int.parse(_months.text.trim()),
                      lifetime: _lifetime,
                      evidence: _evidence.text.trim(),
                    ),
                  );
                },
          child: const Text('Save verified terms'),
        ),
      ],
    );
  }
}

class _ContactStatusRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;

  const _ContactStatusRow({
    required this.icon,
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  const _StatusChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.15),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
