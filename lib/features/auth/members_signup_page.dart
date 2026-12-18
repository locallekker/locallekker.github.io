import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:local_lekker/widgets/branded_app_bar.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:async';
import '../../services/supabase_service.dart';
import '../../services/deep_link_service.dart';
import '../../services/discount_service.dart';
import '../../services/navigation_service.dart';
import '../../services/promotion_campaign_service.dart';
import '../../services/referral_service.dart';
import '../member/member_terms_content.dart';
import '../member/member_terms_page.dart';
import 'widgets/otp_verification_dialog.dart';
import 'welcome_page.dart';

class MembersSignupPage extends StatefulWidget {
  const MembersSignupPage({super.key});

  @override
  State<MembersSignupPage> createState() => _MembersSignupPageState();
}

class _MembersSignupPageState extends State<MembersSignupPage> {
  final Logger _logger = Logger();
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _surnameController = TextEditingController();
  String? _selectedCity;
  final _contactController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _referralCodeController = TextEditingController();

  // Referral code state: pre-filled from the Play Store install referrer
  // when the member arrived via a sales rep QR code.
  String? _prefilledReferralCode;
  Timer? _referralDebounce;
  bool? _referralCodeValid;
  bool _checkingReferralCode = false;

  bool _termsAccepted = false;
  bool _marketingEmailConsent = false;
  bool _marketingWhatsappConsent = false;
  bool _hasExistingMarketingConsent = false;
  String? _selectedProvince;


  // Flag to trigger navigation to payment screen
  bool _shouldNavigateToPayment = false;

  // Email check state
  Timer? _emailDebounce;
  bool _checkingEmail = false;
  bool _emailIsActive = false;
  bool _emailIsDeactivated = false;
  String? _resumingProfileUserId;
  // True when an existing profile was found but signup never completed
  // (no active subscription / not a TP member). We let the user resume
  // signup (re-verify OTP + pay) instead of forcing them to sign in,
  // which would require a password they never finished setting.
  bool _isResumingSignup = false;
  StreamSubscription<SignupOtpLink>? _signupOtpSubscription;
  bool _otpDialogOpen = false;
  bool _linkedOtpAvailable = false;

  // Promo eligibility detected from the entered email
  Map<String, dynamic>? _promoEligibility;

  // Store reference to ScaffoldMessenger to avoid context issues
  late ScaffoldMessengerState _scaffoldMessenger;

  List<String> _provinces = [];
  Map<String, List<String>> _activeCitiesByProvince = {};
  List<String> get _availableCities =>
      _activeCitiesByProvince[_selectedProvince] ?? const <String>[];
  bool _loadingProvinces = true;
  String? _provinceLoadError;

  final Map<String, List<String>> _citiesByProvince = {
    'Eastern Cape': [
      'Bhisho',
      'Butterworth',
      'Cradock',
      'East London',
      'Fort Beaufort',
      'Graaff-Reinet',
      'Grahamstown (Makhanda)',
      'Jeffreys Bay',
      'King William\'s Town',
      'Komani (Queenstown)',
      'Mthatha',
      'Port Alfred',
      'Port Elizabeth (Gqeberha)',
      'Queenstown',
      'Uitenhage',
    ],
    'Free State': [
      'Bethlehem',
      'Bloemfontein',
      'Botshabelo',
      'Harrismith',
      'Kroonstad',
      'Parys',
      'Phuthaditjhaba',
      'Sasolburg',
      'Thaba Nchu',
      'Virginia',
      'Welkom',
      'Zastron',
    ],
    'Gauteng': [
      'Alberton',
      'Benoni',
      'Boksburg',
      'Brakpan',
      'Bronkhorstspruit',
      'Carletonville',
      'Centurion',
      'Edenvale',
      'Germiston',
      'Johannesburg',
      'Kempton Park',
      'Krugersdorp',
      'Midrand',
      'Muldersdrif',
      'Pretoria',
      'Randburg',
      'Randfontein',
      'Roodepoort',
      'Sandton',
      'Soweto',
      'Springs',
      'Tembisa',
      'Vanderbijlpark',
      'Vereeniging',
      'Westonaria',
    ],
    'KwaZulu-Natal': [
      'Amanzimtoti',
      'Ballito',
      'Durban',
      'Empangeni',
      'Eshowe',
      'Howick',
      'Kokstad',
      'KwaDukuza (Stanger)',
      'Ladysmith',
      'Margate',
      'Newcastle',
      'Pietermaritzburg',
      'Pinetown',
      'Port Shepstone',
      'Richards Bay',
      'Tongaat',
      'Ulundi',
      'Umhlanga',
      'Umlazi',
      'Vryheid',
    ],
    'Limpopo': [
      'Bela-Bela',
      'Burgersfort',
      'Giyani',
      'Lephalale',
      'Louis Trichardt (Makhado)',
      'Mokopane',
      'Musina',
      'Phalaborwa',
      'Polokwane',
      'Thohoyandou',
      'Tzaneen',
    ],
    'Mpumalanga': [
      'Barberton',
      'Bethal',
      'Ermelo',
      'Evander',
      'Lydenburg (Mashishing)',
      'Middelburg',
      'Nelspruit (Mbombela)',
      'Secunda',
      'Standerton',
      'White River',
      'Witbank (Emalahleni)',
    ],
    'Northern Cape': [
      'De Aar',
      'Colesberg',
      'Douglas',
      'Kathu',
      'Kimberley',
      'Kuruman',
      'Prieska',
      'Springbok',
      'Upington',
    ],
    'North West': [
      'Brits',
      'Hartbeespoort',
      'Klerksdorp',
      'Lichtenburg',
      'Mahikeng',
      'Potchefstroom',
      'Rustenburg',
      'Vryburg',
    ],
    'Western Cape': [
      'Beaufort West',
      'Bellville',
      'Brackenfell',
      'Cape Town',
      'Claremont',
      'Constantia',
      'Fish Hoek',
      'George',
      'Goodwood',
      'Hermanus',
      'Knysna',
      'Lansdowne',
      'Mitchells Plain',
      'Mossel Bay',
      'Oudtshoorn',
      'Paarl',
      'Plettenberg Bay',
      'Saldanha',
      'Somerset West',
      'Stellenbosch',
      'Strand',
      'Swellendam',
      'Tokai',
      'Vredenburg',
      'Wellington',
      'Worcester',
    ],
  };

  bool _hasAllRequiredFields() {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;
    final name = _nameController.text.trim();
    final surname = _surnameController.text.trim();
    final contact = _contactController.text.trim();

    return email.isNotEmpty &&
        RegExp(r'^[^@]+@[^@]+\.[^@]+').hasMatch(email) &&
        password.trim().isNotEmpty &&
        confirmPassword.trim().isNotEmpty &&
        password == confirmPassword &&
        name.isNotEmpty &&
        surname.isNotEmpty &&
        !_loadingProvinces &&
        _provinceLoadError == null &&
        _provinces.contains(_selectedProvince) &&
        _availableCities.contains(_selectedCity) &&
        contact.isNotEmpty;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Store reference to ScaffoldMessenger to avoid context issues in callbacks
    _scaffoldMessenger = ScaffoldMessenger.of(context);
  }

  @override
  void initState() {
    super.initState();
    _loadProvinces();
    final links = DeepLinkService();
    links.signupPageOpen = true;
    _signupOtpSubscription = links.signupOtpStream.listen(_onSignupOtpLink);
    final pending = links.pendingSignupOtp;
    if (pending != null) {
      _emailController.text = pending.email;
      _linkedOtpAvailable = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _onEmailChanged(pending.email);
      });
    }
    _prefillReferralCode();
  }

  Future<void> _loadProvinces() async {
    setState(() {
      _loadingProvinces = true;
      _provinceLoadError = null;
    });
    try {
      final cities = await DiscountService().getAvailableCities(
        activeDealsOnly: true,
        rethrowErrors: true,
      );
      final activeCities = cities.map((city) => city.trim().toLowerCase()).toSet();
      final citiesByProvince = <String, List<String>>{};
      for (final entry in _citiesByProvince.entries) {
        final matchingCities = entry.value
            .where((city) => activeCities.contains(city.toLowerCase()))
            .toList();
        if (matchingCities.isNotEmpty) {
          citiesByProvince[entry.key] = matchingCities;
        }
      }
      final provinces = citiesByProvince.keys.toList()..sort();
      if (!mounted) return;
      setState(() {
        _activeCitiesByProvince = citiesByProvince;
        _provinces = provinces;
        _loadingProvinces = false;
        if (!_provinces.contains(_selectedProvince)) {
          _selectedProvince = null;
        }
        if (!_availableCities.contains(_selectedCity)) {
          _selectedCity = null;
        }
      });
    } catch (error) {
      _logger.e('Failed to load signup provinces: $error');
      if (!mounted) return;
      setState(() {
        _loadingProvinces = false;
        _provinceLoadError = 'Could not load provinces with deals. Please retry.';
      });
    }
  }

  void _onSignupOtpLink(SignupOtpLink link) {
    if (!mounted || _otpDialogOpen) return;
    final currentEmail = _emailController.text.trim().toLowerCase();
    if (currentEmail.isEmpty) {
      _emailController.text = link.email;
      _onEmailChanged(link.email);
    }
    if (currentEmail.isEmpty || currentEmail == link.email) {
      setState(() => _linkedOtpAvailable = true);
    } else {
      DeepLinkService().takeSignupOtp(link.email);
      _scaffoldMessenger.showSnackBar(
        const SnackBar(content: Text(
          'The verification link is for a different email address.',
        )),
      );
    }
  }

  Future<void> _prefillReferralCode() async {
    final code = await ReferralService().getPendingCode();
    if (!mounted || code == null || code.isEmpty) return;
    setState(() {
      _prefilledReferralCode = code;
      _referralCodeController.text = code;
    });
    _validateReferralCodeDebounced(immediate: true);
  }

  void _validateReferralCodeDebounced({bool immediate = false}) {
    _referralDebounce?.cancel();
    final code = _referralCodeController.text.trim();
    if (code.isEmpty) {
      setState(() {
        _referralCodeValid = null;
        _checkingReferralCode = false;
      });
      return;
    }
    setState(() => _checkingReferralCode = true);
    _referralDebounce = Timer(
      Duration(milliseconds: immediate ? 0 : 600),
      () async {
        final repName = await ReferralService().validateCode(code);
        if (!mounted) return;
        setState(() {
          _checkingReferralCode = false;
          _referralCodeValid = repName != null;
        });
      },
    );
  }

  /// Persists and records the referral code once the new account has an
  /// authenticated session. Failures are non-fatal: the pending code stays
  /// in SharedPreferences and is retried on the next home-page load.
  Future<void> _attachReferralIfAny() async {
    final code = _referralCodeController.text.trim();
    if (code.isEmpty) return;
    final source = _prefilledReferralCode != null &&
            code.toUpperCase() == _prefilledReferralCode!.toUpperCase()
        ? 'qr_install'
        : 'manual';
    try {
      await ReferralService().savePendingCode(code, source: source);
      await ReferralService().recordPendingReferral();
    } catch (e) {
      _logger.w('Referral attachment failed (will retry after login): $e');
    }
  }

  @override
  void dispose() {
    DeepLinkService().signupPageOpen = false;
    _signupOtpSubscription?.cancel();
    _emailDebounce?.cancel();
    _referralDebounce?.cancel();
    _nameController.dispose();
    _surnameController.dispose();

    _contactController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _referralCodeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Handle navigation to payment screen after OTP verification
    if (_shouldNavigateToPayment) {
      _shouldNavigateToPayment = false; // Reset flag
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _proceedToPayment();
      });
    }

    return Scaffold(
      appBar: BrandedAppBar(title: const Text('Member Sign Up')),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Form(
          key: _formKey,
          child: ListView(
            children: [
              if (_linkedOtpAvailable)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Complete your signup details to use the code from your email.',
                  ),
                ),
              TextFormField(
                controller: _emailController,
                decoration: InputDecoration(
                  labelText: 'Email',
                  helperText: _emailIsDeactivated
                      ? 'We found your deactivated account and prefilled your details.'
                      : _emailIsActive
                      ? 'Existing active account detected. Redirecting to sign in.'
                      : null,
                  suffixIcon: _checkingEmail
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : _emailIsActive
                      ? const Icon(Icons.login, color: Colors.green)
                      : _emailIsDeactivated
                      ? const Icon(Icons.restart_alt, color: Colors.orange)
                      : null,
                ),
                keyboardType: TextInputType.emailAddress,
                onChanged: _onEmailChanged,
                validator: (value) {
                  final email = value?.trim() ?? '';
                  if (email.isEmpty) return 'Please enter your email';
                  if (!RegExp(r'^[^@]+@[^@]+\.[^@]+').hasMatch(email)) {
                    return 'Please enter a valid email';
                  }
                  if (_emailIsActive) {
                    return 'This email already has an active account. Please sign in instead.';
                  }
                  return null;
                },
              ),
              _buildPromoBanner(),
              const SizedBox(height: 12),
              TextFormField(
                controller: _passwordController,
                decoration: InputDecoration(
                  labelText: 'Create Password',
                  helperText: '${_passwordController.text.length}/8 characters',
                  helperStyle: TextStyle(
                    color: _passwordController.text.length >= 8
                        ? Colors.green
                        : null,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(
                      color: _passwordController.text.length >= 8
                          ? Colors.green
                          : Colors.grey,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: BorderSide(
                      color: _passwordController.text.length >= 8
                          ? Colors.green
                          : Theme.of(context).colorScheme.primary,
                      width: 2,
                    ),
                  ),
                ),
                obscureText: true,
                onChanged: (_) => setState(() {}),
                validator: (value) {
                  final password = value ?? '';
                  if (password.trim().isEmpty) {
                    return 'Please enter a password';
                  }
                  if (password.length < 8) {
                    return 'Password must be at least 8 characters';
                  }
                  return null;
                },
              ),
              TextFormField(
                controller: _confirmPasswordController,
                decoration: const InputDecoration(
                  labelText: 'Confirm Password',
                ),
                obscureText: true,
                validator: (value) {
                  if (value?.trim().isEmpty ?? true) {
                    return 'Please confirm your password';
                  }
                  if (value != _passwordController.text) {
                    return 'Passwords do not match';
                  }
                  return null;
                },
              ),
              const Divider(height: 32),
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (value) => value?.trim().isEmpty ?? true
                    ? 'Please enter your name'
                    : null,
              ),
              TextFormField(
                controller: _surnameController,
                decoration: const InputDecoration(labelText: 'Surname'),
                validator: (value) => value?.trim().isEmpty ?? true
                    ? 'Please enter your surname'
                    : null,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _selectedProvince,
                decoration: InputDecoration(
                  labelText: 'Province',
                  helperText: _loadingProvinces
                      ? 'Loading provinces with deals...'
                      : _provinceLoadError == null && _provinces.isEmpty
                      ? 'No provinces with active deals are available yet.'
                      : null,
                  errorText: _provinceLoadError,
                ),
                items: _provinces.map((province) {
                  return DropdownMenuItem(
                    value: province,
                    child: Text(province),
                  );
                }).toList(),
                onChanged: _loadingProvinces || _provinceLoadError != null
                    ? null
                    : (value) {
                  setState(() {
                    _selectedProvince = value;
                    _selectedCity = null;
                  });
                },
                validator: (value) => !_provinces.contains(value)
                    ? 'Please select a province with deals'
                    : null,
              ),
              if (_provinceLoadError != null)
                TextButton(
                  onPressed: _loadProvinces,
                  child: const Text('Retry loading provinces'),
                ),
              DropdownButtonFormField<String>(
                key: ValueKey('city:$_selectedProvince'),
                value: _selectedCity,
                decoration: const InputDecoration(labelText: 'City'),
                items: _availableCities.map((city) {
                  return DropdownMenuItem(value: city, child: Text(city));
                }).toList(),
                onChanged: _loadingProvinces ||
                        _provinceLoadError != null ||
                        _availableCities.isEmpty
                    ? null
                    : (value) {
                        setState(() {
                          _selectedCity = value;
                        });
                      },
                validator: (value) => !_availableCities.contains(value)
                    ? 'Please select a city with deals'
                    : null,
              ),
              TextFormField(
                controller: _contactController,
                decoration: const InputDecoration(labelText: 'Contact Number'),
                keyboardType: TextInputType.phone,
                validator: (value) => value?.trim().isEmpty ?? true
                    ? 'Please enter your contact number'
                    : null,
              ),
              TextFormField(
                controller: _referralCodeController,
                decoration: InputDecoration(
                  labelText: 'Referral Code (optional)',
                  helperText:
                      'Entered automatically if you scanned a rep\'s QR code',
                  suffixIcon: _checkingReferralCode
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : _referralCodeValid == true
                          ? const Icon(Icons.check_circle, color: Colors.green)
                          : _referralCodeValid == false
                              ? const Icon(Icons.error, color: Colors.red)
                              : null,
                ),
                textCapitalization: TextCapitalization.characters,
                onChanged: (_) => _validateReferralCodeDebounced(),
                validator: (value) {
                  if ((value ?? '').trim().isEmpty) return null;
                  return _referralCodeValid == false
                      ? 'This referral code is not valid'
                      : null;
                },
              ),
              const SizedBox(height: 16),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _termsAccepted,
                onChanged: (value) =>
                    setState(() => _termsAccepted = value ?? false),
                title: const Text(
                  'I have read and agree to the Local Lekker Club Terms and Conditions and acknowledge the Privacy Notice.',
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _openTermsPreview,
                      child: const Text('Read Terms and Conditions'),
                    ),
                    TextButton(
                      onPressed: _showPrivacyNotice,
                      child: const Text('Read Privacy Notice'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 28),
              const Text(
                'Optional: Marketing Communications',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'I would like to receive news about local deals, special offers, new Trusted Partners and membership promotions from Local Lekker Club via:',
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _marketingEmailConsent,
                onChanged: (value) =>
                    setState(() => _marketingEmailConsent = value ?? false),
                title: const Text('Email'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _marketingWhatsappConsent,
                onChanged: (value) =>
                    setState(() => _marketingWhatsappConsent = value ?? false),
                title: const Text('WhatsApp'),
              ),
              const Padding(
                padding: EdgeInsets.only(left: 12, bottom: 8),
                child: Text(
                  'Leave both unchecked to receive no marketing communications. '
                  'You can still create an account and unsubscribe at any time.',
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: _createAccount,
                child: const Text('Create Account'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onEmailChanged(String value) {
    _emailDebounce?.cancel();
    final trimmed = value.trim();
    final hasLinkedOtp =
        DeepLinkService().pendingSignupOtp?.email == trimmed.toLowerCase();
    if (_linkedOtpAvailable != hasLinkedOtp) {
      setState(() => _linkedOtpAvailable = hasLinkedOtp);
    }

    if (trimmed.isEmpty) {
      setState(() {
        _checkingEmail = false;
        _emailIsActive = false;
        _emailIsDeactivated = false;
        _resumingProfileUserId = null;
      });
      return;
    }

    _emailDebounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() {
        _checkingEmail = true;
        _emailIsActive = false;
        _emailIsDeactivated = false;
        _isResumingSignup = false;
        _resumingProfileUserId = null;
      });

      // Check if there's a profile (active or deactivated)
      final profile = await SupabaseService.instance.getProfileByEmail(trimmed);
      if (!mounted ||
          _emailController.text.trim().toLowerCase() != trimmed.toLowerCase()) {
        return;
      }

      if (profile != null) {
        final isDeactivated = profile['is_deactivated'] == true;

        if (!isDeactivated) {
          // Use the auth-account check, not subscription state, to decide
          // whether this is an existing account. Members can have pending or
          // inactive subscriptions and still be valid returning users.
          final authExists = await SupabaseService.instance.checkEmailExists(
            trimmed,
          );
          if (!mounted ||
              _emailController.text.trim().toLowerCase() !=
                  trimmed.toLowerCase()) {
            return;
          }

          if (authExists) {
            // Allow likely abandoned signups to resume in the signup flow.
            // This avoids forcing users to sign in when they never finished
            // payment/subscription activation after OTP.
            final role = (profile['role'] as String?)?.trim().toLowerCase();
            final subscription = (profile['subscription'] as String?)
                ?.trim()
                .toLowerCase();
            final isTpMember = profile['is_tp_member'] == true;

            final isLikelyAbandonedMemberSignup =
                role == 'member' &&
                !isTpMember &&
                (subscription == null ||
                    subscription.isEmpty ||
                    subscription == 'pending' ||
                    subscription == 'inactive');

            if (!isLikelyAbandonedMemberSignup) {
              // Existing active/reactivating account - redirect to sign in.
              setState(() {
                _checkingEmail = false;
                _emailIsActive = true;
              });
              await _redirectToSignIn(trimmed);
              return;
            }
          }

          // Abandoned signup - prefill the form and let the member
          // resume (re-verify OTP, then pay). The auth user already
          // exists, so OtpVerificationDialog will be told to re-send
          // the OTP without creating a duplicate account.
          _logger.i(
            'Found abandoned signup for email: $trimmed. Resuming signup.',
          );
          _prefillFromProfile(profile);
          setState(() {
            _checkingEmail = false;
            _emailIsActive = false;
            _isResumingSignup = true;
            _resumingProfileUserId = profile['id'] as String?;
          });

          final linkedEmail = DeepLinkService().pendingSignupOtp?.email;
          if (linkedEmail != trimmed.toLowerCase()) {
            await _showResumeSignupPaymentDialog();
          }
          return;
        }

        // Deactivated account - autofill from profile
        _logger.i('Found deactivated member for email: $trimmed. Autofilling.');
        _prefillFromProfile(profile);
        setState(() {
          _checkingEmail = false;
          _emailIsDeactivated = true;
        });

        // Show welcome back message for deactivated members
        _scaffoldMessenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Welcome back! We found your previous details and autofilled the form.',
            ),
            duration: Duration(seconds: 4),
            backgroundColor: Colors.green,
          ),
        );
        return;
      }

      // No profile found - new member
      setState(() {
        _checkingEmail = false;
        _emailIsActive = false;
        _emailIsDeactivated = false;
        _isResumingSignup = false;
        _resumingProfileUserId = null;
      });

      // Instantly check if this email is on an admin-created promo list
      final promo = await PromotionCampaignService().checkEligibilityForEmail(
        email: trimmed,
      );
      if (!mounted) return;
      setState(() {
        _promoEligibility = promo;
      });
    });
  }

  Widget _buildPromoBanner() {
    final promo = _promoEligibility;
    if (promo == null) return const SizedBox.shrink();

    final name = (promo['name'] as String?) ?? 'Special Offer';
    final freeMonths = (promo['free_months'] as int?) ?? 0;
    final initialCents = (promo['initial_charge_cents'] as int?) ?? 100;
    final renewalCents = (promo['renewal_charge_cents'] as int?) ?? 9900;

    final initialStr = (initialCents / 100).toStringAsFixed(2);
    final renewalStr = (renewalCents / 100).toStringAsFixed(2);

    return Container(
      margin: const EdgeInsets.only(top: 12, bottom: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.green.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.green.shade300),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.celebration, color: Colors.green.shade700),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'You qualify for the $name promo!',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(
                  freeMonths > 0
                      ? 'Pay R$initialStr signup and enjoy $freeMonths month(s) free. After that, your subscription auto-renews at R$renewalStr/month using the card you save during signup.'
                      : 'Pay R$initialStr signup and enjoy a free lifetime membership.',
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _prefillFromProfile(Map<String, dynamic> profile) {
    _nameController.text = (profile['name'] ?? '') as String;
    _surnameController.text = (profile['surname'] ?? '') as String;
    _contactController.text = (profile['contact'] ?? '') as String;
    final profileProvince = profile['province'] as String?;
    _selectedProvince =
        _provinces.contains(profileProvince) ? profileProvince : null;
    _selectedCity = null;
    final profileCity = profile['city'] as String?;
    if (_selectedProvince != null && profileCity != null) {
      _selectedCity = _availableCities.contains(profileCity) ? profileCity : null;
    }
    _marketingEmailConsent = profile['marketing_email_consent'] == true;
    _marketingWhatsappConsent = profile['marketing_whatsapp_consent'] == true;
    _hasExistingMarketingConsent =
        _marketingEmailConsent || _marketingWhatsappConsent;

    // Keep email controller as-is (user input), but ensure trimmed casing
    if (profile['email'] is String) {
      _emailController.text = (profile['email'] as String).trim();
    }
  }

  Future<void> _redirectToSignIn(String email) async {
    _scaffoldMessenger.showSnackBar(
      const SnackBar(
        content: Text(
          'This email already has an active account. Redirecting to sign in.',
        ),
        duration: Duration(seconds: 3),
      ),
    );

    await Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(
        builder: (context) =>
            WelcomePage(openSignInOnLoad: true, prefillEmail: email.trim()),
      ),
      (route) => false,
    );
  }

  Future<void> _showResumeSignupPaymentDialog() async {
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Signup Found'),
          content: const Text(
            'Welcome back! 👋 It looks like you started signing up before. '
            'We\'ve restored your details — just proceed to complete your registration.',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
              },
              child: const Text('Stay Here'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                // Route through sign-in so terms are shown/enforced after auth,
                // then post-login navigation handles terms → payment automatically.
                final email = _emailController.text.trim();
                Navigator.pushAndRemoveUntil(
                  context,
                  MaterialPageRoute(
                    builder: (context) => WelcomePage(
                      openSignInOnLoad: true,
                      prefillEmail: email.isNotEmpty ? email : null,
                    ),
                  ),
                  (route) => false,
                );
              },
              child: const Text('Proceed'),
            ),
          ],
        );
      },
    );
  }

  void _createAccount() async {
    if (_emailIsActive) {
      await _redirectToSignIn(_emailController.text);
      return;
    }

    if (!_termsAccepted) {
      _scaffoldMessenger.showSnackBar(
        const SnackBar(
          content: Text('Please accept the Terms and Conditions to continue.'),
        ),
      );
      return;
    }

    final hasAllRequiredFields = _hasAllRequiredFields();
    final isFormValid = _formKey.currentState?.validate() ?? false;

    if (!hasAllRequiredFields || !isFormValid) {
      _logger.w('Signup blocked: Required fields are incomplete');
      if (mounted) {
        _scaffoldMessenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Please complete all required fields before continuing.',
            ),
          ),
        );
      }
      return;
    }

    if (_formKey.currentState?.validate() ?? false) {
      _logger.i('User signup initiated - sending email verification');
      _showOtpVerificationDialog();
    } else {
      _logger.w('Form validation failed');
    }
  }

  Future<void> _openTermsPreview() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const MemberTermsPage(readOnly: true),
      ),
    );
  }

  void _showPrivacyNotice() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Privacy Notice'),
        content: const SingleChildScrollView(
          child: Text(
            'Local Lekker processes personal information to create and manage accounts, process subscriptions and payments, verify memberships and redemptions, provide support, maintain security, improve services and meet legal obligations. Information may be shared with authorised service providers where needed to operate the platform. We do not sell members\' personal information. You may request access to, correction of or deletion of your information by contacting locallekkerclub@gmail.com, subject to applicable legal requirements.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _showOtpVerificationDialog() {
    final pending = DeepLinkService().pendingSignupOtp;
    final hasLinkedOtp =
        pending?.email == _emailController.text.trim().toLowerCase();
    _otpDialogOpen = true;
    if (_linkedOtpAvailable) setState(() => _linkedOtpAvailable = false);

    showDialog(
      context: context,
      barrierDismissible: false, // Prevent dismissing by tapping outside
      builder: (context) => OtpVerificationDialog(
        email: _emailController.text,
        phoneNumber: _contactController.text,
        isResumeSignup: _isResumingSignup,
        autoSend: !hasLinkedOtp,
        otpAlreadySent: hasLinkedOtp,
        useMemberSignupLink: true,
        userMetadata: {
          'user_type': 'member',
          'name': _nameController.text,
          'surname': _surnameController.text,
          'city': _selectedCity,
          'province': _selectedProvince,
          'contact': _contactController.text,
        },
        onVerificationSuccess: (String? verifiedUserId) async {
          _logger.i('OTP verification successful, userId: $verifiedUserId');

          final uid =
              verifiedUserId ??
              SupabaseService.instance.client.auth.currentUser?.id;

          _logger.i('Final user ID for profile creation: $uid');
          if (uid == null ||
              SupabaseService.instance.client.auth.currentUser?.id != uid) {
            _logger.e('Could not confirm the verified user session');
            if (mounted) {
              _scaffoldMessenger.showSnackBar(
                const SnackBar(
                  content: Text(
                    'Could not confirm your verified session. Please try again.',
                  ),
                ),
              );
            }
            return;
          }

          // Set the password after OTP verification
          try {
            try {
              await SupabaseService.instance.updatePassword(
                newPassword: _passwordController.text,
              );
            } on AuthApiException catch (error) {
              if (error.code != 'same_password' ||
                  error.statusCode != '422') {
                rethrow;
              }
              _logger.i('Verified account already has the requested password');
            }
            _logger.i('Password set successfully after OTP verification');
          } catch (passwordError) {
            _logger.e('Failed to set password after OTP: $passwordError');
            if (mounted) {
              _scaffoldMessenger.clearSnackBars();
              _scaffoldMessenger.showSnackBar(
                const SnackBar(
                  content: Text(
                    'Your email is verified, but your password could not be saved. Please try again or contact support.',
                  ),
                ),
              );
            }
            return;
          }

          // Create user profile after successful verification
          var signupConsentsRecorded = false;
          try {
            await SupabaseService.instance.createUserProfile(
              userId: uid,
              userData: {
                'name': _nameController.text,
                'surname': _surnameController.text,
                'city': _selectedCity,
                'province': _selectedProvince,
                'contact': _contactController.text,
                'email': _emailController.text,
              },
            );
            _logger.i('User profile created successfully');

            final termsSaved = await SupabaseService.instance.acceptMemberTerms(
              userId: uid,
              version: MemberTermsContent.termsVersion,
            );
            if (!termsSaved) {
              _scaffoldMessenger.showSnackBar(
                const SnackBar(
                  content: Text(
                    'Could not save your terms acceptance. Please try again.',
                  ),
                ),
              );
              return;
            }

            // New profiles default to no marketing consent. Only write an
            // opt-in or a change to an existing opt-in.
            if (_marketingEmailConsent ||
                _marketingWhatsappConsent ||
                _hasExistingMarketingConsent) {
              final preferencesSaved = await SupabaseService.instance
                  .saveMemberMarketingPreferences(
                    emailConsent: _marketingEmailConsent,
                    whatsappConsent: _marketingWhatsappConsent,
                    wording: MemberTermsContent.marketingConsentWording,
                    version: MemberTermsContent.marketingConsentVersion,
                  );
              if (!preferencesSaved) {
                _scaffoldMessenger.showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Could not save your communication preferences. Please try again.',
                    ),
                  ),
                );
                return;
              }
            }
            signupConsentsRecorded = true;

            // Membership record is now created by the createUserProfile function

            // Attach the sales rep referral (if a code was entered/scanned).
            await _attachReferralIfAny();

            _logger.i('About to trigger payment navigation');

            // Set flag to trigger navigation to payment in build method
            setState(() {
              _shouldNavigateToPayment = true;
            });
          } catch (profileError) {
            _logger.e('Profile creation failed: $profileError');

            // OTP verification already succeeded. If a profile row exists,
            // continue instead of showing a false "verification failed" error.
            try {
              final existingProfile = await SupabaseService.instance.client
                  .from('profiles')
                  .select('id')
                  .eq('id', uid)
                  .maybeSingle();

              if (existingProfile != null && signupConsentsRecorded) {
                _logger.w(
                  'Profile write failed but profile exists for $uid. Continuing to payment flow.',
                );
                await _attachReferralIfAny();
                if (mounted) {
                  _scaffoldMessenger.showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Account verified. Continuing to payment setup.',
                      ),
                      backgroundColor: Colors.orange,
                      duration: Duration(seconds: 3),
                    ),
                  );
                }
                setState(() {
                  _shouldNavigateToPayment = true;
                });
                return;
              } else if (existingProfile != null) {
                _scaffoldMessenger.showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Your account exists, but we could not save your terms and communication preferences. Please try again.',
                    ),
                    backgroundColor: Colors.red,
                    duration: Duration(seconds: 4),
                  ),
                );
                return;
              }
            } catch (profileLookupError) {
              _logger.w(
                'Could not confirm profile existence after write failure: $profileLookupError',
              );
            }

            if (mounted) {
              _scaffoldMessenger.showSnackBar(
                const SnackBar(
                  content: Text(
                    'Account verified, but profile setup failed. Please contact support if this persists.',
                  ),
                  backgroundColor: Colors.red,
                  duration: Duration(seconds: 4),
                ),
              );
            }
            return;
          }
        },
        userType: 'member', // Specify this is for member signup
      ),
    ).whenComplete(() => _otpDialogOpen = false);
  }

  void _proceedToPayment() {
    _logger.i(
      'Proceeding to terms acceptance and payment flow after OTP verification',
    );

    final userId = SupabaseService.instance.client.auth.currentUser?.id;
    _logger.i('Current user ID: $userId');

    // Use a very short delay to ensure dialog is fully closed
    Future.delayed(const Duration(milliseconds: 100), () {
      if (!mounted) {
        _logger.e(
          'MembersSignupPage context is not mounted after delay, cannot navigate',
        );
        return;
      }

      _logger.i(
        'Context is still mounted after delay, proceeding with navigation',
      );

      // CRITICAL: Use centralized navigation to enforce terms acceptance before payment
      // This ensures member must accept terms & conditions before reaching payment screen
      NavigationService().navigateToHomeAfterAuth(
        context,
        continueToPayment: true,
      );
    });
  }
}

class PaymentSuccessScreen extends StatelessWidget {
  const PaymentSuccessScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrandedAppBar(title: const Text('Payment Successful')),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.check_circle, color: Colors.green, size: 80),
            const SizedBox(height: 20),
            const Text(
              'Welcome to Local Lekker!',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            const Text(
              'Your subscription has been activated successfully.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 30),
            ElevatedButton(
              onPressed: () {
                // Navigate to appropriate home screen based on user role
                NavigationService().navigateToHomeAfterAuth(context);
              },
              child: const Text('Get Started'),
            ),
          ],
        ),
      ),
    );
  }
}
