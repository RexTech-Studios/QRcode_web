import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:reviewqr_admin/providers/rep_provider.dart';
import 'package:reviewqr_admin/screens/sales/rep_home_screen.dart';
import 'package:reviewqr_admin/utils/review_link.dart';
import 'package:reviewqr_admin/utils/validators.dart';

import 'support/fake_sales_repository.dart';

// Rextech Studios. The Place ID is what Google's own Place ID Finder returned
// for it; the long Maps link is the one the business owner shared.
const rextechPlaceId = 'ChIJX_GUie4NCDsR4suud8a-aRw';
const rextechMapsLink =
    'https://www.google.com/maps/place/Rextech+Studios/@10.0088658,76.3651329,858m/data=!3m1!1e3!4m8!3m7!1s0x3b080dee8994f15f:0x1c69bec677aecbe2!8m2!3d10.0088658!4d76.3651329!9m1!1b1!16s%2Fg%2F11vzs536tj!5m1!1e2';
const rextechReviewUrl =
    'https://search.google.com/local/writereview?placeid=$rextechPlaceId';

void main() {
  group('placeIdFromFeatureId', () {
    test('gives exactly the Place ID Google reports for a real business', () {
      expect(
        placeIdFromFeatureId('3b080dee8994f15f', '1c69bec677aecbe2'),
        rextechPlaceId,
      );
    });

    test('keeps full 64-bit precision for large numbers', () {
      // Both halves above 2^53, where a plain integer would round in a browser.
      final id = placeIdFromFeatureId('ffffffffffffffff', 'fedcba9876543210');
      expect(id, startsWith('ChIJ'));
      expect(id, isNot(contains('=')));
      expect(id, isNot(contains('+')));
      expect(id, isNot(contains('/')));
    });

    test('a place with no first half has no ChIJ id', () {
      expect(placeIdFromFeatureId('0', '1c69bec677aecbe2'), isNull);
    });
  });

  group('interpretReviewLink', () {
    test('a Place ID becomes the direct review link', () {
      final r = interpretReviewLink('  $rextechPlaceId  ');
      expect(r.url, rextechReviewUrl);
      expect(r.kind, ReviewLinkKind.converted);
    });

    test('a long Google Maps link becomes the direct review link', () {
      final r = interpretReviewLink(rextechMapsLink);
      expect(r.url, rextechReviewUrl);
      expect(r.kind, ReviewLinkKind.converted);
    });

    test('a Maps link with the id tucked in a query parameter works too', () {
      final r = interpretReviewLink(
        'https://www.google.com/maps?ftid=0x3b080dee8994f15f:0x1c69bec677aecbe2',
      );
      expect(r.url, rextechReviewUrl);
    });

    test('a link that already opens the review form is kept as it is', () {
      for (final link in [
        'https://g.page/r/CcMyClient/review',
        rextechReviewUrl,
      ]) {
        final r = interpretReviewLink(link);
        expect(r.url, link);
        expect(r.kind, ReviewLinkKind.direct);
      }
    });

    test('a short Maps share link is kept, and flagged', () {
      final r = interpretReviewLink('https://maps.app.goo.gl/AbCdEf123');
      expect(r.url, 'https://maps.app.goo.gl/AbCdEf123');
      expect(r.kind, ReviewLinkKind.shortMapsLink);
    });

    test('a Maps page with no business id is kept as typed', () {
      final r = interpretReviewLink('https://www.google.com/maps/place/Some+Cafe');
      expect(r.url, 'https://www.google.com/maps/place/Some+Cafe');
      expect(r.kind, ReviewLinkKind.other);
    });

    test('text and links from other sites are never rewritten', () {
      for (final text in [
        '',
        'hello',
        'https://evil.example/maps/place/x/!1s0x3b080dee8994f15f:0x1c69bec677aecbe2',
        'https://google.com.evil.example/maps/!1s0x3b080dee8994f15f:0x1c69bec677aecbe2',
        'javascript:alert(1)',
      ]) {
        final r = interpretReviewLink(text);
        expect(r.url, text.trim(), reason: text);
        expect(r.kind, ReviewLinkKind.other, reason: text);
      }
    });

    test('every link it can produce is one the app and the rules accept', () {
      for (final input in [rextechPlaceId, rextechMapsLink]) {
        final url = interpretReviewLink(input).url;
        expect(Validators.isSafeReviewRedirect(url), isTrue);
        expect(url.length, lessThanOrEqualTo(2000));
        // The same pattern firestore.rules uses for a review link.
        expect(
          RegExp(r'^https://([a-z0-9-]+\.)*(g\.page|goo\.gl|google\.com)(/[^\s]*)?$')
              .hasMatch(url.toLowerCase()),
          isTrue,
        );
      }
    });
  });

  group('RepProvider.saveSetup', () {
    FakeSalesRepository repo() => FakeSalesRepository(
      users: [ravi],
      assignments: [assignmentFor(121)],
      shops: {'shop-121': shopFor(121)},
    );

    RepProvider provider(FakeSalesRepository r) => RepProvider(
      r,
      renameSheet: ({required googleSheetsUrl, required shopName}) async => true,
    );

    test('pasting a Place ID saves the direct review link', () async {
      final r = repo();
      final p = provider(r);
      await p.load(ravi);
      await p.saveSetup(p.items.single, shopName: 'Sunrise Bakery', reviewUrl: rextechPlaceId);

      expect(r.lastSetup?.url, rextechReviewUrl);
      expect(p.items.single.shop?.googleReviewUrl, rextechReviewUrl);
    });

    test('pasting a long Maps link saves the direct review link', () async {
      final r = repo();
      final p = provider(r);
      await p.load(ravi);
      await p.saveSetup(p.items.single, shopName: 'Sunrise Bakery', reviewUrl: rextechMapsLink);

      expect(r.lastSetup?.url, rextechReviewUrl);
    });

    test('a link that is not from Google is still refused', () async {
      final p = provider(repo());
      await p.load(ravi);
      expect(RepProvider.validateSetup('X', 'https://evil.example/review'), isNotNull);
      expect(RepProvider.validateSetup('X', 'ChIJ'), isNotNull);
      expect(RepProvider.validateSetup('X', rextechPlaceId), isNull);
    });
  });

  group('the set-up dialog', () {
    Future<(RepProvider, FakeSalesRepository)> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final r = FakeSalesRepository(
        users: [ravi],
        assignments: [assignmentFor(121)],
        shops: {'shop-121': shopFor(121)},
      );
      final p = RepProvider(
        r,
        renameSheet: ({required googleSheetsUrl, required shopName}) async => true,
      );
      await p.load(ravi);
      await tester.pumpWidget(
        ChangeNotifierProvider<RepProvider>.value(
          value: p,
          child: const MaterialApp(home: RepHomeScreen()),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Set up for client'));
      await tester.pumpAndSettle();
      return (p, r);
    }

    Finder fields() => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );

    String note(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const Key('link-note'))).data ?? '';

    testWidgets('explains what to paste, with phone steps to open', (tester) async {
      await pump(tester);

      expect(find.text('Google review link or Place ID'), findsOneWidget);
      // The box starts with the shop's existing link, so the note says how a
      // Place ID would be better.
      expect(note(tester), contains('Place ID'));
      await tester.tap(find.byKey(const Key('phone-help')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tap "Open Place ID Finder"'), findsOneWidget);
      expect(find.text('Open Place ID Finder'), findsOneWidget);
    });

    testWidgets('a Place ID shows the review link that will be saved', (tester) async {
      await pump(tester);
      await tester.enterText(fields().at(1), rextechPlaceId);
      await tester.pump();

      expect(note(tester), contains('We will save the direct review link'));
      expect(note(tester), contains(rextechReviewUrl));
    });

    testWidgets('a short Maps link gets a warning, not a block', (tester) async {
      await pump(tester);
      await tester.enterText(fields().at(1), 'https://maps.app.goo.gl/AbCdEf123');
      await tester.pump();

      expect(note(tester), contains('short Maps link'));
      expect(note(tester), contains('Place ID'));
    });

    testWidgets('saving with a Place ID stores the direct review link', (tester) async {
      final (_, repo) = await pump(tester);
      await tester.enterText(fields().at(0), 'Sunrise Bakery');
      await tester.enterText(fields().at(1), rextechPlaceId);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save and lock'));
      await tester.pumpAndSettle();

      expect(repo.lastSetup?.url, rextechReviewUrl);
    });

    testWidgets('fits a 320px phone', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final r = FakeSalesRepository(
        users: [ravi],
        assignments: [assignmentFor(121)],
        shops: {'shop-121': shopFor(121)},
      );
      final p = RepProvider(
        r,
        renameSheet: ({required googleSheetsUrl, required shopName}) async => true,
      );
      await p.load(ravi);
      await tester.pumpWidget(
        ChangeNotifierProvider<RepProvider>.value(
          value: p,
          child: const MaterialApp(home: RepHomeScreen()),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Set up for client'));
      await tester.pumpAndSettle();
      // The dialog scrolls on a small screen.
      await tester.ensureVisible(find.byKey(const Key('phone-help')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('phone-help')));
      await tester.pumpAndSettle();
      expect(find.text('Open Place ID Finder'), findsOneWidget);
      await tester.enterText(fields().at(1), rextechMapsLink);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
