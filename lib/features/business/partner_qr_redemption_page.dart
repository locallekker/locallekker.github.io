import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/deal_pricing.dart';
import '../../models/discount.dart';
import '../../models/restaurant_deal.dart';
import '../../services/partner_qr_redemption_service.dart';
import '../auth/deal_authorization_dashboard.dart';

/// Returned as the page's navigation result when the partner wants to scan
/// another member QR code straight away.
const String kScanAnotherQrResult = 'scan_again';

/// Snapshot of a confirmed redemption shown on the confirmation screen.
class _ConfirmedRedemption {
  final String memberName;
  final String dealName;
  final int? quantity;
  final bool isWeightBased;
  final bool isBillDiscount;
  final double totalDealPrice;
  final double savings;
  final DateTime confirmedAt;

  const _ConfirmedRedemption({
    required this.memberName,
    required this.dealName,
    required this.quantity,
    required this.isWeightBased,
    required this.isBillDiscount,
    required this.totalDealPrice,
    required this.savings,
    required this.confirmedAt,
  });
}

/// Combined member verification + deal selection + redemption screen.
///
/// Simplified flow: the member's verified details are shown at the top, the
/// business's active deals below. Only the essential input (quantity or
/// eligible amount) is required; savings are calculated automatically and the
/// computed total is submitted, so no POS till total needs to be typed in.
class PartnerQrRedemptionPage extends StatefulWidget {
  final String businessId;
  final String redemptionSessionId;
  final Map<String, dynamic> member;
  final PartnerQrRedemptionService? service;

  const PartnerQrRedemptionPage({
    super.key,
    required this.businessId,
    required this.redemptionSessionId,
    required this.member,
    this.service,
  });

  @override
  State<PartnerQrRedemptionPage> createState() =>
      _PartnerQrRedemptionPageState();
}

class _PartnerQrRedemptionPageState extends State<PartnerQrRedemptionPage> {
  static const _green = Color(0xFF005846);
  static const _lightGreen = Color(0xFFE8F3EF);
  late final _service = widget.service ?? PartnerQrRedemptionService();

  // Restaurant deals still need the bill total for their server-validated
  // calculations; all other deal types derive the bill automatically.
  final _billController = TextEditingController();
  final _eligibleAmountController = TextEditingController();
  final _manualPriceController = TextEditingController();
  final _notesController = TextEditingController();
  final Map<String, TextEditingController> _detailControllers = {};
  final String _idempotencyKey = const Uuid().v4();

  List<Discount> _deals = [];
  Discount? _selectedDeal;
  bool _loadingDeals = true;
  bool _submitting = false;
  bool _showNotes = false;
  String? _loadError;
  int _quantity = 1;
  _ConfirmedRedemption? _confirmation;

  String get _memberName => [
        widget.member['name']?.toString() ?? '',
        widget.member['surname']?.toString() ?? '',
      ].where((part) => part.isNotEmpty).join(' ');

  String? get _memberDisplayId {
    final raw = widget.member['member_id']?.toString().replaceAll('-', '');
    if (raw == null || raw.length < 6) return null;
    return 'LL${raw.substring(0, 6).toUpperCase()}';
  }

  @override
  void initState() {
    super.initState();
    _loadDeals();
    for (final controller in [
      _billController,
      _eligibleAmountController,
      _manualPriceController,
    ]) {
      controller.addListener(_refreshQuote);
    }
  }

  @override
  void dispose() {
    _billController.dispose();
    _eligibleAmountController.dispose();
    _manualPriceController.dispose();
    _notesController.dispose();
    for (final controller in _detailControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadDeals() async {
    try {
      final deals = await _service.getActiveDeals(widget.businessId);
      if (!mounted) return;
      setState(() {
        _deals = deals;
        _loadingDeals = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDeals = false;
        _loadError = _readableError(e);
      });
    }
  }

  void _refreshQuote() {
    if (mounted) setState(() {});
  }

  double _number(TextEditingController controller) =>
      double.tryParse(controller.text.trim().replaceAll(',', '.')) ?? 0;

  TextEditingController _detailController(String key) =>
      _detailControllers.putIfAbsent(key, TextEditingController.new);

  int _detailQuantity(String key) =>
      int.tryParse(_detailController(key).text.trim()) ?? 0;

  double _detailAmount(String key) => _number(_detailController(key));

  /// Regular (pre-deal) unit price used to derive the bill automatically.
  double _unitRegularPrice(Discount deal) {
    if (deal.isQualifyingGift && deal.requiresPartnerPrice) {
      final giftValue =
          (deal.customData?['free_item_value'] as num?)?.toDouble() ?? 0;
      return _number(_manualPriceController) + giftValue;
    }
    if (deal.isPercentItem && deal.requiresManualPrice) {
      return _number(_manualPriceController);
    }
    if (deal.isBuyGet) {
      return deal.buyGetRegularPrice;
    }
    return deal.itemPrice;
  }

  /// Bill total submitted with the redemption. Only restaurant deals and
  /// bill discounts need partner input; item deals use price × quantity.
  double _autoBillTotal(Discount deal) {
    if (deal.restaurantConfig != null) return _number(_billController);
    if (deal.isBillDiscount) return _number(_eligibleAmountController);
    final unitPrice = _unitRegularPrice(deal);
    if (!unitPrice.isFinite || unitPrice < 0) return 0;
    return quantityPrice(
      unitPrice,
      quantity: _quantity,
      divisor: deal.isWeightBased ? 1000 : 1,
    );
  }

  RestaurantDealInputs? _restaurantInputs(Discount deal) {
    final config = deal.restaurantConfig;
    if (config == null) return null;
    final type = config.type;
    return RestaurantDealInputs(
      billTotal: _number(_billController),
      tip: 0,
      excludedAmount: type == RestaurantDealType.foodPercent
          ? _detailAmount('excluded_amount')
          : 0,
      qualifyingAmount: type == RestaurantDealType.happyHour
          ? _detailAmount('qualifying_amount')
          : 0,
      itemQty: type == RestaurantDealType.bogo
          ? _detailQuantity('item_qty')
          : 0,
      itemPrices: config.bogoPriceAtCheckout
          ? [
              for (var index = 0;
                  index < _detailQuantity('item_qty').clamp(0, 200);
                  index++)
                _detailAmount('bogo_price_$index'),
            ]
          : const [],
      menuQty: type == RestaurantDealType.setMenu
          ? _detailQuantity('menu_qty')
          : 0,
      adultQty: type == RestaurantDealType.kidsFree
          ? _detailQuantity('adult_qty')
          : 0,
      kidQty: type == RestaurantDealType.kidsFree
          ? _detailQuantity('kid_qty')
          : 0,
      qualifyingQty: type == RestaurantDealType.freeItem
          ? _detailQuantity('qualifying_qty')
          : 0,
      freeQty: type == RestaurantDealType.freeItem
          ? _detailQuantity('free_qty')
          : 0,
      partySize: type == RestaurantDealType.group
          ? _detailQuantity('party_size')
          : 0,
    );
  }

  PartnerQrDealQuote? _quoteFor(Discount? deal) {
    if (deal == null) return null;
    return PartnerQrRedemptionService.quote(
      deal: deal,
      billTotal: _autoBillTotal(deal),
      quantity: _quantity,
      manualUnitPrice: _number(_manualPriceController),
      restaurantInputs: _restaurantInputs(deal),
    );
  }

  /// Whether the partner has provided enough input for an error to be
  /// meaningful (avoids showing validation errors before any typing).
  bool _hasRequiredInput(Discount deal) {
    if (deal.restaurantConfig != null) {
      return _billController.text.trim().isNotEmpty;
    }
    if (deal.isBillDiscount) {
      return _eligibleAmountController.text.trim().isNotEmpty;
    }
    if (deal.requiresPartnerPrice) {
      return _manualPriceController.text.trim().isNotEmpty;
    }
    return true;
  }

  void _selectDeal(Discount deal) {
    setState(() {
      _selectedDeal = deal;
      _quantity = deal.isWeightBased ? 100 : 1;
      _billController.clear();
      _eligibleAmountController.clear();
      _manualPriceController.clear();
      _notesController.clear();
      _showNotes = false;
      for (final controller in _detailControllers.values) {
        controller.clear();
      }
      final config = deal.restaurantConfig;
      if (config != null) {
        switch (config.type) {
          case RestaurantDealType.bogo:
            _detailController('item_qty').text =
                '${config.integer('buy_qty', 1) + config.integer('free_qty', 1)}';
            break;
          case RestaurantDealType.setMenu:
            _detailController('menu_qty').text = '1';
            break;
          case RestaurantDealType.kidsFree:
            _detailController('adult_qty').text = '1';
            _detailController('kid_qty').text = '1';
            break;
          case RestaurantDealType.freeItem:
            _detailController('qualifying_qty').text = '1';
            _detailController('free_qty').text = '1';
            break;
          case RestaurantDealType.group:
            _detailController('party_size').text = '${config.minPartySize}';
            break;
          case RestaurantDealType.foodPercent:
          case RestaurantDealType.happyHour:
          case RestaurantDealType.birthday:
            break;
        }
      }
    });
  }

  Future<void> _submit() async {
    final deal = _selectedDeal;
    final quote = _quoteFor(deal);
    if (deal == null || quote == null || !quote.isValid) return;
    setState(() => _submitting = true);
    try {
      // The computed total is submitted as the POS total, so the server's
      // consistency check passes without the partner typing the till total.
      await _service.completeRedemption(
        businessId: widget.businessId,
        redemptionSessionId: widget.redemptionSessionId,
        deal: deal,
        quote: quote,
        posTotal: quote.total,
        idempotencyKey: _idempotencyKey,
        extrasAmount: 0,
        checkoutNotes: _notesController.text,
      );
      if (!mounted) return;
      setState(() {
        _confirmation = _ConfirmedRedemption(
          memberName: _memberName,
          dealName: deal.name,
          quantity: deal.restaurantConfig == null && !deal.isBillDiscount
              ? _quantity
              : null,
          isWeightBased: deal.isWeightBased,
          isBillDiscount: deal.isBillDiscount,
          totalDealPrice: quote.total,
          savings: quote.discount,
          confirmedAt: DateTime.now(),
        );
        _submitting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_readableError(e)),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  String _readableError(Object error) {
    final text = error.toString();
    if (text.contains('DEAL_TERMS_CHANGED')) {
      return 'This deal has changed. Reopen it and try again.';
    }
    final marker = text.indexOf('QR_REDEMPTION_');
    if (marker >= 0) {
      final messageStart = text.indexOf(':', marker);
      if (messageStart >= 0) {
        final messageEnd = text.indexOf(RegExp(r', code:|\)$'), messageStart);
        return text
            .substring(
              messageStart + 1,
              messageEnd < 0 ? text.length : messageEnd,
            )
            .trim();
      }
    }
    return text.replaceFirst('Exception: ', '').trim();
  }

  String _money(double amount) =>
      '${amount < 0 ? '-' : ''}R ${amount.abs().toStringAsFixed(2)}';

  // ---------------------------------------------------------------------
  // Member header (combined verification step)
  // ---------------------------------------------------------------------

  Widget _memberHeader() {
    final photoUrl = widget.member['profile_photo_url'] as String?;
    final name = _memberName;
    final displayId = _memberDisplayId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            CircleAvatar(
              radius: 36,
              backgroundColor: _lightGreen,
              backgroundImage: photoUrl?.isNotEmpty == true
                  ? NetworkImage(photoUrl!)
                  : null,
              child: photoUrl?.isNotEmpty == true
                  ? null
                  : const Icon(Icons.person, size: 36, color: _green),
            ),
            const SizedBox(height: 10),
            Text(
              name.isEmpty ? 'Verified member' : name,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            if (displayId != null) ...[
              const SizedBox(height: 2),
              Text(
                'Member ID: $displayId',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
              ),
            ],
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: _lightGreen,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle, color: _green, size: 18),
                  SizedBox(width: 6),
                  Text(
                    'Valid Local Lekker Member',
                    style: TextStyle(
                      color: _green,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Deal selection
  // ---------------------------------------------------------------------

  String _dealPriceLine(Discount deal) {
    final dealPrice = deal.dealPrice;
    if (!deal.isBillDiscount &&
        deal.restaurantConfig == null &&
        deal.itemPrice > 0 &&
        dealPrice > 0 &&
        dealPrice < deal.itemPrice) {
      return 'R${dealPrice.toStringAsFixed(2)} (was R${deal.itemPrice.toStringAsFixed(2)})';
    }
    return deal.discountDisplay;
  }

  Widget _dealImage(Discount deal) {
    final url = deal.imageUrl;
    final fallback = Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: _lightGreen,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        deal.isRestaurantDeal
            ? Icons.restaurant_menu
            : Icons.local_offer_outlined,
        color: _green,
      ),
    );
    if (url == null || url.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        url,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  Widget _dealSelection() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Select a deal to redeem',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 2),
          Text(
            'Showing deals for your business',
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 8),
          if (_deals.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('There are no active deals to redeem.'),
              ),
            ),
          ..._deals.map((deal) {
            final selected = _selectedDeal?.id == deal.id;
            return Card(
              color: selected ? _lightGreen : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: selected
                    ? const BorderSide(color: _green, width: 1.5)
                    : BorderSide(color: Colors.grey.shade200),
              ),
              child: ListTile(
                leading: _dealImage(deal),
                title: Text(
                  deal.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${_dealPriceLine(deal)}\n${selected ? 'Selected' : 'Tap to select'}',
                ),
                trailing: selected
                    ? const Icon(Icons.check_circle, color: _green)
                    : const Icon(Icons.chevron_right),
                onTap: () => _selectDeal(deal),
              ),
            );
          }),
        ],
      );

  // ---------------------------------------------------------------------
  // Simplified inputs
  // ---------------------------------------------------------------------

  Widget _moneyField(String label, TextEditingController controller,
          {String? hint}) =>
      TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          prefixText: 'R ',
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) => _refreshQuote(),
      );

  Widget _quantityField(String label, String key) {
    final controller = _detailController(key);
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => _refreshQuote(),
    );
  }

  Widget _quantityStepper(Discount deal) {
    final step = deal.isWeightBased ? 100 : 1;
    final minimum = deal.isWeightBased ? 100 : 1;
    final maximum = deal.isWeightBased ? 200000 : 200;
    final lockedToOne = (deal.isOnceOff && !deal.isWeightBased) ||
        (deal.isQualifyingGift && deal.minimumSpend != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          deal.isWeightBased
              ? 'Weight (grams)'
              : deal.isBuyGet
                  ? 'Number of deal bundles'
                  : 'Quantity',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: !lockedToOne && _quantity > minimum
                    ? () => setState(() => _quantity -= step)
                    : null,
                icon: const Icon(Icons.remove),
              ),
              Text(
                '$_quantity',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              IconButton(
                onPressed: !lockedToOne && _quantity + step <= maximum
                    ? () => setState(
                          () => _quantity =
                              math.min(_quantity + step, maximum).toInt(),
                        )
                    : null,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
        ),
        if (lockedToOne) ...[
          const SizedBox(height: 4),
          Text(
            deal.minimumSpend != null
                ? 'Enter the total for one qualifying purchase.'
                : 'This one-time deal can only be redeemed once.',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
        ],
      ],
    );
  }

  Widget _restaurantFields(Discount deal) {
    final config = deal.restaurantConfig;
    if (config == null) return const SizedBox.shrink();
    switch (config.type) {
      case RestaurantDealType.foodPercent:
        return _moneyField(
          'Excluded items (e.g. drinks)',
          _detailController('excluded_amount'),
        );
      case RestaurantDealType.happyHour:
        return _moneyField(
          'Total price of happy-hour items',
          _detailController('qualifying_amount'),
        );
      case RestaurantDealType.bogo:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(config.bogoPricingDescription),
            const SizedBox(height: 12),
            _quantityField(
              'Number of qualifying items (including free items)',
              'item_qty',
            ),
            if (config.bogoPriceAtCheckout)
              for (var index = 0;
                  index < _detailQuantity('item_qty').clamp(0, 200);
                  index++) ...[
                const SizedBox(height: 12),
                _moneyField(
                  'Qualifying item ${index + 1} - normal price',
                  _detailController('bogo_price_$index'),
                ),
              ],
          ],
        );
      case RestaurantDealType.setMenu:
        return _quantityField('Number of set menus', 'menu_qty');
      case RestaurantDealType.kidsFree:
        return Row(
          children: [
            Expanded(child: _quantityField('Paying adults', 'adult_qty')),
            const SizedBox(width: 12),
            Expanded(child: _quantityField('Children', 'kid_qty')),
          ],
        );
      case RestaurantDealType.freeItem:
        return Row(
          children: [
            Expanded(
              child: _quantityField('Qualifying items', 'qualifying_qty'),
            ),
            const SizedBox(width: 12),
            Expanded(child: _quantityField('Free items claimed', 'free_qty')),
          ],
        );
      case RestaurantDealType.group:
        return _quantityField(
          'Number of people at the table (minimum ${config.minPartySize})',
          'party_size',
        );
      case RestaurantDealType.birthday:
        return const Text(
          'The server will verify the member’s birthday and whether this treat was already redeemed.',
        );
    }
  }

  Widget _dealInputs(Discount deal) {
    final isManualPrice = deal.requiresPartnerPrice;
    final isRestaurant = deal.restaurantConfig != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        if (isRestaurant) ...[
          _moneyField('Bill total (before deal)', _billController),
          const SizedBox(height: 12),
          _restaurantFields(deal),
        ] else if (deal.isBillDiscount) ...[
          _moneyField(
            'Eligible amount',
            _eligibleAmountController,
            hint: 'Amount the discount applies to',
          ),
          const SizedBox(height: 4),
          const Text('Other purchases are not included in this total.'),
        ] else ...[
          _quantityStepper(deal),
          if (isManualPrice) ...[
            const SizedBox(height: 12),
            _moneyField(
              deal.minimumSpend != null
                  ? 'Total qualifying purchase'
                  : 'Regular price per item',
              _manualPriceController,
            ),
          ],
        ],
        const SizedBox(height: 12),
        if (_showNotes)
          TextField(
            controller: _notesController,
            maxLines: 2,
            maxLength: 500,
            decoration: const InputDecoration(
              labelText: 'Notes / adjustments (optional)',
              hintText: 'For example, hash brown excluded',
              border: OutlineInputBorder(),
            ),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _showNotes = true),
              icon: const Icon(Icons.note_add_outlined, size: 18),
              label: const Text('Add note (optional)'),
              style: TextButton.styleFrom(foregroundColor: _green),
            ),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------
  // Automatic price breakdown
  // ---------------------------------------------------------------------

  Widget _breakdown(Discount deal, PartnerQrDealQuote quote) {
    final isItemDeal =
        deal.restaurantConfig == null && !deal.isBillDiscount;
    final showPerItem = isItemDeal && !deal.isWeightBased && _quantity > 0;
    final unitRegular = _unitRegularPrice(deal);
    final unitDeal = showPerItem ? unitRegular - quote.discount / _quantity : 0.0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showPerItem && quote.discount > 0) ...[
              _breakdownRow(
                deal.isBuyGet
                    ? 'Regular price per bundle'
                    : 'Regular price per item',
                _money(unitRegular),
              ),
              _breakdownRow(
                deal.isBuyGet ? 'Deal price per bundle' : 'Deal price per item',
                _money(unitDeal),
              ),
              const Divider(height: 16),
            ],
            if (quote.summary.isNotEmpty) ...[
              Text(
                quote.summary,
                style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
              ),
              const SizedBox(height: 8),
            ],
            if (quote.discount > 0)
              _breakdownRow(
                deal.isBillDiscount ? 'Eligible amount' : 'Total regular price',
                _money(quote.billTotal),
              ),
            _breakdownRow(
              deal.isBillDiscount
                  ? 'Discounted eligible amount'
                  : 'Total deal price',
              _money(quote.total),
              bold: true,
            ),
            if (quote.discount > 0) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _lightGreen,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Member savings',
                      style: TextStyle(
                        color: _green,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      _money(quote.discount),
                      style: const TextStyle(
                        color: _green,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _breakdownRow(String label, String value, {bool bold = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
            Text(
              value,
              style: TextStyle(
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      );

  // ---------------------------------------------------------------------
  // Confirmation screen
  // ---------------------------------------------------------------------

  Widget _confirmationView(_ConfirmedRedemption confirmation) {
    final dateText =
        DateFormat('d MMM yyyy, HH:mm').format(confirmation.confirmedAt);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Local Lekker'),
        backgroundColor: _green,
        foregroundColor: Colors.white,
        automaticallyImplyLeading: false,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 16),
            const Icon(Icons.check_circle, color: _green, size: 80),
            const SizedBox(height: 16),
            const Text(
              'Redemption Confirmed!',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'The deal has been successfully redeemed.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600),
            ),
            const SizedBox(height: 24),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _breakdownRow('Member', confirmation.memberName),
                    _breakdownRow('Deal', confirmation.dealName),
                    if (confirmation.quantity != null)
                      _breakdownRow(
                        confirmation.isWeightBased ? 'Weight' : 'Quantity',
                        '${confirmation.quantity}${confirmation.isWeightBased ? ' g' : ''}',
                      ),
                    _breakdownRow(
                      confirmation.isBillDiscount
                          ? 'Discounted eligible amount'
                          : 'Total deal price',
                      _money(confirmation.totalDealPrice),
                    ),
                    if (confirmation.savings > 0) Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _lightGreen,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Member savings',
                              style: TextStyle(
                                color: _green,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          Text(
                            _money(confirmation.savings),
                            style: const TextStyle(
                              color: _green,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _breakdownRow('Date & time', dateText),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () =>
                    Navigator.of(context).pop(kScanAnotherQrResult),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan Another QR Code'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const DealAuthorizationDashboard(),
                    ),
                  );
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: _green,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('View Recent Redemptions'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final confirmation = _confirmation;
    if (confirmation != null) return _confirmationView(confirmation);

    final deal = _selectedDeal;
    final quote = _quoteFor(deal);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Deal redemption'),
        backgroundColor: _green,
        foregroundColor: Colors.white,
      ),
      body: _loadingDeals
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _loadError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _memberHeader(),
                    const SizedBox(height: 12),
                    _dealSelection(),
                    if (deal != null) ...[
                      const SizedBox(height: 12),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Selected deal',
                                style: TextStyle(
                                  color: _green,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                deal.name,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (deal.description.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(deal.description),
                              ],
                              _dealInputs(deal),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (quote != null && quote.isValid) ...[
                        _breakdown(deal, quote),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: _submitting ? null : _submit,
                            icon: _submitting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.verified_outlined),
                            label: Text(
                              _submitting ? 'Saving…' : 'Confirm Redemption',
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _green,
                              foregroundColor: Colors.white,
                              padding:
                                  const EdgeInsets.symmetric(vertical: 14),
                            ),
                          ),
                        ),
                      ] else if (quote != null &&
                          quote.error != null &&
                          _hasRequiredInput(deal))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            quote.error!,
                            style: TextStyle(color: Colors.red.shade700),
                          ),
                        ),
                    ],
                  ],
                ),
    );
  }
}
