import 'dart:async';
import 'package:flutter/material.dart';
import 'package:local_lekker/widgets/branded_app_bar.dart';
import '../../core/utils/deal_pricing.dart';
import '../../models/discount.dart';
import '../../services/deal_authorization_service.dart';
import '../../services/supabase_service.dart';
import '../../services/admin_engagement_service.dart';
import '../../services/in_app_payment_availability_service.dart';
import '../../services/member_activation_service.dart';

class DealAuthorizationRequestPage extends StatefulWidget {
  final Map<String, dynamic> deal;

  const DealAuthorizationRequestPage({super.key, required this.deal});

  @override
  State<DealAuthorizationRequestPage> createState() =>
      _DealAuthorizationRequestPageState();
}

class _DealAuthorizationRequestPageState
    extends State<DealAuthorizationRequestPage> {
  // Brand colors
  static const Color _kBrandBlue = Color(0xFF0E5BA0); // RGB 0,20,137
  static const Color _kBrandGreen = Color(0xFF3C8C44); // RGB 0,119,73
  static const Color _kBrandGreenLight = Color(0xFFE6F2EC); // light green bg

  final DealAuthorizationService _dealService = DealAuthorizationService();
  final TextEditingController _notesController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  String? _selectedPaymentMethod; // null means not yet chosen
  bool? _inAppAvailable; // null while checking partner banking
  bool _isSubmitting = false;
  late int _quantity; // Current quantity (items or grams)

  @override
  void initState() {
    super.initState();
    // Initialize quantity from deal data
    final discount = Discount.fromJson(widget.deal);
    unawaited(AdminEngagementService().recordDealOpen(discount.id));
    _quantity = (discount.isOnceOff && !discount.isWeightBased) ||
            (discount.isQualifyingGift && discount.minimumSpend != null)
        ? 1
        : widget.deal['quantity'] as int? ?? (discount.isWeightBased ? 100 : 1);
    unawaited(_loadInAppAvailability(discount.id));
  }

  Future<void> _loadInAppAvailability(String discountId) async {
    final available = await InAppPaymentAvailabilityService()
        .isAvailableForDiscount(discountId);
    if (!mounted) return;
    setState(() => _inAppAvailable = available);
  }

  String? get _partnerName {
    final trustedPartner = widget.deal['trusted_partners'];
    if (trustedPartner is Map) {
      return trustedPartner['business_name'] as String?;
    }
    return null;
  }

  Future<void> _switchToPayInStore() async {
    setState(() {
      _inAppAvailable = false;
      _selectedPaymentMethod = 'pos';
    });
    await InAppPaymentAvailabilityService().showUnavailableDialog(
      context,
      discountId: Discount.fromJson(widget.deal).id,
      partnerName: _partnerName,
    );
  }

  Future<void> _selectPaymentMethod(String method) async {
    if (method != 'in_app') {
      setState(() => _selectedPaymentMethod = method);
      return;
    }
    final discount = Discount.fromJson(widget.deal);
    if (discount.requiresPartnerPrice && discount.percentage >= 100) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Free deals must be redeemed in store.')),
      );
      return;
    }
    final available = _inAppAvailable ??
        await InAppPaymentAvailabilityService().isAvailableForDiscount(
          Discount.fromJson(widget.deal).id,
        );
    if (!mounted) return;
    if (available) {
      setState(() {
        _inAppAvailable = true;
        _selectedPaymentMethod = 'in_app';
      });
    } else {
      await _switchToPayInStore();
    }
  }

  @override
  void dispose() {
    _notesController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _submitRequest() async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);

    try {
      final discount = Discount.fromJson(widget.deal);

      double? memberEnteredPrice;
      if (discount.isBuyGet && !discount.requiresPartnerPrice) {
        memberEnteredPrice = discount.buyGetRegularPrice;
      }
      final itemQuote = discount.requiresPartnerPrice ? null : discount.quoteItem(_quantity);
      final amount = itemQuote?.total;
      final appliedDiscountAmount = itemQuote?.savings;

      if (!discount.requiresPartnerPrice && (amount == null || amount <= 0)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('This deal has no pricing set. Please contact the business.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      if (SupabaseService.instance.getCurrentUser() == null) {
        await MemberActivationService().ensureCanRequestDeal(
          context,
          savings: appliedDiscountAmount,
          dealId: discount.id,
        );
        return;
      }

      // Require explicit payment method selection
      if (_selectedPaymentMethod == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Please select a payment method before submitting.'),
              backgroundColor: Colors.orange,
              behavior: SnackBarBehavior.floating,
              margin: EdgeInsets.only(bottom: 80, left: 16, right: 16),
            ),
          );
        }
        return;
      }

      // Browse-free members: show the "complete subscription to save" popup
      // with this deal's saving instead of submitting.
      final canRequest = await MemberActivationService().ensureCanRequestDeal(
        context,
        savings: appliedDiscountAmount,
      );
      if (!canRequest) return;

      final user = SupabaseService.instance.getCurrentUser();
      if (user == null) {
        throw Exception('Please sign in again to request this deal.');
      }
      await _dealService.requestDealAuthorization(
        memberId: user.id,
        discountId: discount.id,
        paymentMethod: _selectedPaymentMethod!,
        amount: amount,
        quantity: _quantity,
        memberEnteredPrice: memberEnteredPrice,
        appliedDiscountAmount: appliedDiscountAmount,
        dealType: discount.dealType,
        dealSnapshot: widget.deal,
        notes: _notesController.text.trim().isEmpty
            ? null
            : _notesController.text.trim(),
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Deal authorization request submitted successfully!'),
            backgroundColor: _kBrandGreen,
            behavior: SnackBarBehavior.floating,
            margin: EdgeInsets.only(bottom: 80, left: 16, right: 16),
            duration: Duration(seconds: 3),
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (InAppPaymentAvailabilityService.isUnavailableError(e)) {
        if (mounted) {
          setState(() => _isSubmitting = false);
          await _switchToPayInStore();
        }
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to submit request: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final discount = Discount.fromJson(widget.deal);
    final trustedPartner =
        widget.deal['trusted_partners'] as Map<String, dynamic>?;

    return Scaffold(
      appBar: BrandedAppBar(
        title: const Text('Request Deal Authorization'),
        backgroundColor: _kBrandBlue,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Deal details card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trustedPartner?['business_name'] ?? 'Unknown Partner',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      discount.name,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      discount.description,
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _kBrandGreenLight,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        discount.discountDisplay,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _kBrandGreen,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Quantity
            const Text(
              'Quantity',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final discount = Discount.fromJson(widget.deal);
                final isWeightBased = discount.isWeightBased;

                if ((discount.isOnceOff && !isWeightBased) ||
                    (discount.isQualifyingGift && discount.minimumSpend != null)) {
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          const Text(
                            'Items:',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            discount.minimumSpend != null
                                ? '1 qualifying purchase'
                                : '1 (once-off deal)',
                            style: const TextStyle(
                              fontSize: 14,
                              fontStyle: FontStyle.italic,
                              color: Colors.grey,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Text(
                          isWeightBased ? 'Weight:' : 'Items:',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.grey.shade300),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              IconButton(
                                onPressed: () {
                                  setState(() {
                                    if (isWeightBased) {
                                      // Decrement by 100g, minimum 100g
                                      if (_quantity > 100) {
                                        _quantity -= 100;
                                      }
                                    } else {
                                      // Decrement by 1, minimum 1
                                      if (_quantity > 1) {
                                        _quantity -= 1;
                                      }
                                    }
                                  });
                                },
                                icon: const Icon(Icons.remove),
                                iconSize: 18,
                                padding: const EdgeInsets.all(8),
                                constraints: const BoxConstraints(
                                  minWidth: 36,
                                  minHeight: 36,
                                ),
                              ),
                              Container(
                                width: isWeightBased ? 60 : 40,
                                alignment: Alignment.center,
                                child: Text(
                                  isWeightBased
                                      ? '${_quantity}g'
                                      : _quantity.toString(),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                              IconButton(
                                onPressed: () {
                                  setState(() {
                                    if (isWeightBased) {
                                      // Increment by 100g
                                      _quantity += 100;
                                    } else {
                                      // Increment by 1
                                      _quantity += 1;
                                    }
                                  });
                                },
                                icon: const Icon(Icons.add),
                                iconSize: 18,
                                padding: const EdgeInsets.all(8),
                                constraints: const BoxConstraints(
                                  minWidth: 36,
                                  minHeight: 36,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 24),

            // Deal total based on quantity
            const Text(
              'Deal Total',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            if (discount.requiresPartnerPrice)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    discount.isQualifyingGift
                        ? 'The partner will confirm the purchase price when approving your request.'
                        : 'The partner will confirm the price and savings when approving your request.',
                  ),
                ),
              )
            else Builder(
              builder: (context) {
                final discount = Discount.fromJson(widget.deal);
                final isWeightBased = discount.isWeightBased;

                final quote = discount.quoteItem(_quantity);
                final totalPrice = quote.total;
                final totalSavings = quote.savings;
                final unitQuote = discount.quoteItem(
                  isWeightBased ? 1000 : 1,
                );
                final unitPrice = discount.isBuyGet
                    ? unitQuote.total
                    : unitQuote.regularTotal;
                final roundedUnitTotal = quantityPrice(
                  unitQuote.total,
                  quantity: _quantity,
                  divisor: isWeightBased ? 1000 : 1,
                );
                final quantityLabel = isWeightBased
                    ? '${(_quantity / 1000.0).toStringAsFixed(1)}kg'
                    : '$_quantity × ${discount.itemName}';

                return Card(
                  color: _kBrandGreenLight,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Quantity:',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.grey.shade700,
                              ),
                            ),
                            Text(
                              isWeightBased
                                  ? '$quantityLabel × ${discount.itemName}'
                                  : quantityLabel,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Unit Price:',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.grey.shade700,
                              ),
                            ),
                            Text(
                              'R${unitPrice.toStringAsFixed(2)}${isWeightBased ? '/kg' : ''}',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                        if (!discount.isBuyGet && unitQuote.savings > 0) ...[
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Discounted Unit Price:',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                              Text(
                                'R${unitQuote.total.toStringAsFixed(2)}${isWeightBased ? '/kg' : ''}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: _kBrandGreen,
                                ),
                              ),
                            ],
                          ),
                        ],
                        const Divider(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Total Amount:',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              'R${totalPrice.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: _kBrandGreen,
                              ),
                            ),
                          ],
                        ),
                        if (totalSavings > 0) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'You Save:',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                              Text(
                                'R${totalSavings.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: _kBrandGreen,
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (roundedUnitTotal != totalPrice) ...[
                          const SizedBox(height: 8),
                          const Text(
                            'Totals are calculated before rounding; the displayed discounted unit price is rounded.',
                            style: TextStyle(fontSize: 12),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 24),

            // Payment method selection
            Row(
              children: [
                const Text(
                  'Payment Method',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 4),
                Text(
                  '*',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: Colors.red.shade600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Choose how you will pay for this deal',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 12),
            _buildPaymentMethodCard(
              'in_app',
              'In-App Payment',
              discount.requiresPartnerPrice && discount.percentage >= 100
                  ? 'Free deals must be redeemed in store'
                  : _inAppAvailable == false
                  ? 'Not available for this partner yet - please pay in store'
                  : 'Pay securely through the app after the partner approves your request',
              Icons.phone_android,
              unavailable: _inAppAvailable == false ||
                  (discount.requiresPartnerPrice && discount.percentage >= 100),
            ),
            const SizedBox(height: 12),
            _buildPaymentMethodCard(
              'pos',
              'POS Payment (In-Store)',
              'Visit the partner\'s store and pay at their counter',
              Icons.store,
            ),

            const SizedBox(height: 24),

            // Notes (optional)
            const Text(
              'Additional Notes (Optional)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _notesController,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'Any special requests or notes...',
                border: OutlineInputBorder(),
              ),
            ),

            const SizedBox(height: 32),

            // Submit button
            Padding(
              padding: const EdgeInsets.only(bottom: 70),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _isSubmitting ? null : _submitRequest,
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: _kBrandBlue,
                    foregroundColor: Colors.white,
                  ),
                  child: _isSubmitting
                      ? const CircularProgressIndicator(color: Colors.white)
                      : const Text(
                          'Submit Authorization Request',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaymentMethodCard(
    String method,
    String title,
    String description,
    IconData icon, {
    bool unavailable = false,
  }) {
    final isSelected = _selectedPaymentMethod == method;

    return Opacity(
      opacity: unavailable ? 0.5 : 1,
      child: Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected
              ? _kBrandBlue
              : Colors.grey.shade300,
          width: isSelected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _selectPaymentMethod(method),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(
                icon,
                size: 32,
                color: isSelected
                    ? _kBrandBlue
                    : Colors.grey.shade600,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: isSelected
                            ? _kBrandBlue
                            : Colors.black,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      description,
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isSelected
                        ? _kBrandBlue
                        : Colors.grey.shade400,
                    width: 2,
                  ),
                ),
                child: isSelected
                    ? Container(
                        margin: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _kBrandBlue,
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
