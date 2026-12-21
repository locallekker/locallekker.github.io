import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_lekker/services/member_activation_service.dart';
import 'package:local_lekker/widgets/activate_membership_banner.dart';

void main() {
  Future<void> pumpBanner(
    WidgetTester tester, {
    required MembershipPromptKind? kind,
    bool compact = false,
    Future<void> Function(MembershipPromptKind)? onTap,
    VoidCallback? onReturn,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ActivateMembershipBanner(
            compact: compact,
            promptLoader: () async => kind,
            onActivateTap: onTap,
            onReturn: onReturn,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('hidden for active, TP and guest members', (tester) async {
    await pumpBanner(tester, kind: null);
    expect(find.byType(InkWell), findsNothing);
    expect(find.textContaining('membership'), findsNothing);
  });

  testWidgets('unpaid member sees activation prompt and tap opens payment',
      (tester) async {
    MembershipPromptKind? tapped;
    var returned = 0;
    await pumpBanner(
      tester,
      kind: MembershipPromptKind.activate,
      onTap: (kind) async => tapped = kind,
      onReturn: () => returned++,
    );
    expect(find.text('Activate your membership'), findsOneWidget);
    expect(
      find.textContaining('Complete your subscription to activate'),
      findsOneWidget,
    );
    await tester.tap(find.text('Activate'));
    await tester.pumpAndSettle();
    expect(tapped, MembershipPromptKind.activate);
    expect(returned, 1);
  });

  testWidgets('expired member sees renewal wording; compact is one line',
      (tester) async {
    await pumpBanner(tester, kind: MembershipPromptKind.renew, compact: true);
    expect(
      find.text('Renew subscription to reactivate'),
      findsOneWidget,
    );
    expect(find.text('Renew your membership'), findsOneWidget);
    expect(find.text('Activate'), findsNothing);
  });
}
