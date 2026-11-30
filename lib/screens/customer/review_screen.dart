import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/shop_model.dart';
import '../../services/google_sheets_service.dart';
import '../../services/firebase_service.dart';
import '../../services/hive_service.dart';
import '../../services/browser_nav_service.dart';
import '../../utils/validators.dart';

/// Public, unauthenticated page opened when a customer scans a shop's QR
/// code. Collects a star rating + optional comment and saves feedback to
/// Firestore. High ratings (4–5) redirect to the Google review link so the
/// customer can leave a public review.
///
/// This screen owns a self-contained "premium" visual language that is kept
/// separate from the admin dashboard palette so it can evolve independently.
class ReviewScreen extends StatefulWidget {
  final String shopId;

  const ReviewScreen({super.key, required this.shopId});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

// ---------------------------------------------------------------------------
// Design system (scoped to the customer review experience)
// ---------------------------------------------------------------------------
class _Brand {
  _Brand._();

  // Palette and type follow the landing page (landing/index.html).
  static const Color background = Color(0xFFFFFFFF);
  static const Color textPrimary = Color(0xFF1B1816);
  static const Color textSecondary = Color(0xFF70675D);
  static const Color hint = Color(0xFF9E978E);
  static const Color gold = Color(0xFFC69C5D);
  static const Color goldDark = Color(0xFF8B6A3A);
  static const Color brandStar = Color(0xFF7A5200);
  static const Color shopBadge = Color(0xFFBC8D3C);
  static const Color rule = Color(0xFFEFE8D8);
  static const Color starInactive = Color(0xFFD9D9D9);
  static const Color inputBorder = Color(0xFFDCDCDC);
  static const Color inputBorderActive = Color(0xFFE3C48F);
  static const Color noticeFill = Color(0xFFFFF4E0);
  static const Color buttonDisabled = Color(0xFFB4B1AA);

  static const LinearGradient starGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFF6C15C), Color(0xFFE39A30)],
  );

  static const LinearGradient buttonGradient = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [
      Color(0xFFD8AA66),
      Color(0xFFC69654),
      Color(0xFFBA883E),
      Color(0xFFD6A760),
    ],
    stops: [0.0, 0.38, 0.68, 1.0],
  );

  static const LinearGradient badgeGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFD8AA66), Color(0xFFB9883C)],
  );

  static TextStyle serif(double size) => GoogleFonts.playfairDisplay(
    fontSize: size,
    fontWeight: FontWeight.w700,
    color: textPrimary,
  );
}

class _ReviewScreenState extends State<ReviewScreen> {
  ShopModel? _shop;
  bool _loading = true;
  int _rating = 0;
  int _hoverRating = 0;
  final _commentController = TextEditingController();
  bool _submitted = false;
  bool _submitting = false;
  bool _wasLowRating = false;
  bool _openedGoogleReview = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _commentController.addListener(() => setState(() {}));
    _submitted = HiveService.isReviewSubmitted(widget.shopId);
    _loadShop();

    // Guard against the browser back button (and Android/swipe back) leaving
    // this page for whatever was open before the QR scan, and detect the
    // customer returning from the external Google Maps redirect.
    pushHistoryGuard();
    onPopState(_handleBackAttempt);
    onReturnVisible(_handleReturnVisible);
  }

  /// A back navigation consumed our history guard entry. Immediately re-push
  /// it so the customer is held on the current screen (review or thank-you)
  /// rather than leaving for the previous site/page or closing the tab.
  void _handleBackAttempt() {
    pushHistoryGuard();
  }

  void _handleReturnVisible() {
    final submitted = HiveService.isReviewSubmitted(widget.shopId);
    if (submitted && !_submitted) {
      setState(() => _submitted = true);
    }
    pushHistoryGuard();
  }

  Future<void> _loadShop() async {
    // Network-first, so a customer is never redirected using a stale review
    // link. The Hive copy is only the offline fallback.
    final remote = await FirebaseService.fetchShop(widget.shopId);
    if (remote != null) {
      await HiveService.saveShop(remote);
    }
    if (!mounted) return;
    setState(() {
      _shop = remote ?? HiveService.getShop(widget.shopId);
      _loading = false;
    });
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_rating == 0 || _shop == null) return;

    // Fire the Google Maps redirect synchronously, inside the original tap's
    // user-gesture, for a perfect rating. Many mobile browsers (iOS Safari,
    // in-app WebViews like Instagram/Facebook) only allow opening an
    // external URL while still inside the gesture that triggered it -- if we
    // wait until after the Firestore `await` below, the browser has already
    // lost that "user activation" and silently drops the navigation.
    //
    // The link comes from the shop doc, so it's checked first. A bad one just
    // skips the redirect: the feedback is still saved and thanked for below.
    _openedGoogleReview =
        _rating >= 4 && Validators.isSafeReviewRedirect(_shop!.googleReviewUrl);
    if (_openedGoogleReview) {
      unawaited(
        launchUrl(
          Uri.parse(_shop!.googleReviewUrl.trim()),
          mode: LaunchMode.externalApplication,
        ),
      );
    }

    setState(() {
      _submitting = true;
      _submitError = null;
    });

    final comment = _commentController.text.trim().isEmpty
        ? null
        : _commentController.text.trim();

    // Save feedback to Firestore regardless of rating. If this write fails
    // (offline, Firestore unreachable, etc.) the customer must see an error
    // and be able to retry -- never show Thank You / mark submitted for
    // feedback that was never actually saved.
    final saved = await FirebaseService.submitFeedback(
      shopId: _shop!.shopId,
      rating: _rating,
      comment: comment,
    );

    if (!saved) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submitError = "We couldn't send your feedback. Please check your connection and try again.";
      });
      return;
    }

    if (_rating <= 3) {
      // 1–3 stars: save to the shop's Google Sheet tab
      await GoogleSheetsService.submitFeedback(
        shopName: _shop!.shopName,
        googleSheetsUrl: _shop!.googleSheetsUrl,
        rating: _rating,
        comment: comment,
        qrCode: _shop!.qrCode,
      );
      await HiveService.markReviewSubmitted(widget.shopId);
      setState(() {
        _submitting = false;
        _submitted = true;
        _wasLowRating = true;
      });
    } else {
      // High rating (4-5): any redirect was already launched synchronously
      // above, within the original tap's user gesture. Just mark submitted.
      await HiveService.markReviewSubmitted(widget.shopId);
      setState(() {
        _submitting = false;
        _submitted = true;
        _wasLowRating = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // canPop: false blocks Flutter route popping for both the review and
    // thank-you states; the browser History API guard (initState) handles
    // the browser/Android hardware back button on web.
    return PopScope(
      canPop: false,
      child: Theme(
        data: theme.copyWith(
          textTheme: GoogleFonts.poppinsTextTheme(theme.textTheme),
        ),
        child: Scaffold(
          backgroundColor: _Brand.background,
          // Let the body shrink when the keyboard opens; the scroll view below
          // keeps every field reachable instead of the layout overflowing.
          resizeToAvoidBottomInset: true,
          body: SafeArea(
            top: false,
            // LayoutBuilder reads the actual rendered constraint width rather
            // than MediaQuery's reported device size. On mobile browsers with
            // "Desktop site" / a forced desktop preview enabled, MediaQuery
            // can keep reporting a stale/virtual width while the real layout
            // constraint still reflects the physical viewport -- building off
            // constraints.maxWidth is what makes the layout snap back to the
            // true available width on a phone even when a desktop view was
            // requested.
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                // Breakpoints: phone < 600, tablet 600–1024, desktop > 1024.
                final maxWidth = width >= 1024
                    ? 560.0
                    : (width >= 600 ? 500.0 : width);

                return SingleChildScrollView(
                  // Dismiss the keyboard on scroll and leave room past the iOS
                  // Safari bottom toolbar / home indicator so nothing is
                  // clipped.
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(context).viewPadding.bottom,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: width),
                    child: _loading
                        ? const Padding(
                            padding: EdgeInsets.all(80),
                            child: Center(
                              child: CircularProgressIndicator(
                                color: _Brand.gold,
                              ),
                            ),
                          )
                        : _shop == null
                        ? Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: maxWidth),
                              child: Padding(
                                padding: const EdgeInsets.all(28),
                                child: _buildNotFound(),
                              ),
                            ),
                          )
                        : _buildContent(_shop!, width, maxWidth),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(ShopModel shop, double width, double maxWidth) {
    final isWide = width >= 600;
    final horizontalPadding = isWide ? 28.0 : (width * 0.06).clamp(16.0, 24.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(),
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                36,
                horizontalPadding,
                32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildShopIdentity(shop),
                  const SizedBox(height: 36),
                  _submitted ? _buildThankYou(isWide) : _buildForm(isWide),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // --- Top bar ----------------------------------------------------------------
  Widget _buildTopBar() {
    return Container(
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + 26,
        24,
        20,
      ),
      decoration: BoxDecoration(
        color: _Brand.background,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Text(
            'FULL STAR QR',
            style: _Brand.serif(17).copyWith(letterSpacing: 1.6),
          ),
          const SizedBox(height: 3),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _brandRule(),
              const SizedBox(width: 4),
              for (var i = 0; i < 5; i++)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 0.5),
                  child: Icon(
                    Icons.star_rounded,
                    size: 10,
                    color: _Brand.brandStar,
                  ),
                ),
              const SizedBox(width: 4),
              _brandRule(),
            ],
          ),
        ],
      ),
    );
  }

  Widget _brandRule() => Container(
    width: 14,
    height: 0.8,
    color: _Brand.gold.withValues(alpha: 0.7),
  );

  // --- Shop identity ----------------------------------------------------------
  Widget _buildShopIdentity(ShopModel shop) {
    return Column(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: _Brand.shopBadge,
            borderRadius: BorderRadius.circular(9),
          ),
          child: const Icon(
            Icons.storefront_rounded,
            color: Colors.white,
            size: 24,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          shop.shopName,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: _Brand.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          width: 96,
          height: 2,
          decoration: BoxDecoration(
            color: _Brand.gold,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
      ],
    );
  }

  // --- Review form ------------------------------------------------------------
  Widget _buildForm(bool isWide) {
    final count = _commentController.text.characters.length;
    final canSubmit = _rating > 0 && !_submitting;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'How was your experience?',
          textAlign: TextAlign.center,
          style: _Brand.serif(isWide ? 30 : 26),
        ),
        const SizedBox(height: 12),
        Center(
          child: Container(width: 240, height: 1, color: _Brand.rule),
        ),
        const SizedBox(height: 12),
        const Text(
          "We'd love to hear your feedback.",
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: _Brand.textPrimary),
        ),
        const SizedBox(height: 30),
        _buildStars(),
        const SizedBox(height: 34),
        _buildFeedbackLabel(),
        const SizedBox(height: 10),
        _buildFeedbackInput(),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Text(
            '$count/250 characters',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 11.5, color: _Brand.textSecondary),
          ),
        ),
        if (_rating >= 4) ...[
          const SizedBox(height: 24),
          _buildGoogleMapsNotice(),
        ],
        if (_submitError != null) ...[
          const SizedBox(height: 16),
          _buildSubmitError(_submitError!),
        ],
        const SizedBox(height: 32),
        _buildSubmitButton(canSubmit),
      ],
    );
  }

  Widget _buildStars() {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Size stars to the available width so all five always fit, even on a
        // 320px screen; the upper clamp keeps them from getting huge on wide
        // layouts.
        final gap = constraints.maxWidth < 340 ? 8.0 : 14.0;
        final size = ((constraints.maxWidth - gap * 4) / 5).clamp(30.0, 46.0);
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(5, (i) {
            final active = i < (_hoverRating > 0 ? _hoverRating : _rating);
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: gap / 2),
              child: _StarButton(
                size: size,
                active: active,
                onTap: () => setState(() => _rating = i + 1),
                onHover: (hovering) =>
                    setState(() => _hoverRating = hovering ? i + 1 : 0),
              ),
            );
          }),
        );
      },
    );
  }

  Widget _buildFeedbackLabel() {
    return Row(
      children: [
        const Expanded(
          child: Text(
            'Share your feedback',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: _Brand.textPrimary,
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: _Brand.gold),
          ),
          child: const Text(
            'OPTIONAL',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.8,
              color: _Brand.goldDark,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFeedbackInput() {
    final hasText = _commentController.text.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _Brand.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: hasText ? _Brand.inputBorderActive : _Brand.inputBorder,
        ),
      ),
      child: TextField(
        controller: _commentController,
        maxLength: 250,
        maxLines: 4,
        minLines: 4,
        cursorColor: _Brand.goldDark,
        style: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
          color: _Brand.textPrimary,
          height: 1.5,
        ),
        decoration: const InputDecoration(
          isDense: true,
          counterText: '',
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: 'Write your feedback here...',
          hintStyle: TextStyle(fontSize: 13, color: _Brand.hint),
        ),
      ),
    );
  }

  Widget _buildGoogleMapsNotice() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _Brand.noticeFill,
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Row(
        children: [
          SizedBox(
            width: 16,
            height: 22,
            child: CustomPaint(painter: _MapsPinPainter()),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your review is going to Google Maps',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _Brand.textPrimary,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Shared when you submit your feedback',
                  style: TextStyle(fontSize: 11, color: _Brand.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubmitError(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFDECEC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFF5C2C2)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Color(0xFFC0392B),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 13.5,
                color: Color(0xFFC0392B),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubmitButton(bool enabled) {
    final gold = enabled || _submitting;
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: gold ? null : _Brand.buttonDisabled,
          gradient: gold ? _Brand.buttonGradient : null,
          borderRadius: BorderRadius.circular(30),
          boxShadow: gold
              ? [
                  BoxShadow(
                    color: _Brand.goldDark.withValues(alpha: 0.25),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ]
              : const [],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(30),
            onTap: enabled ? _submit : null,
            child: Center(
              child: _submitting
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        color: _Brand.textPrimary,
                        strokeWidth: 2.4,
                      ),
                    )
                  : Text(
                      'Submit feedback',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: gold ? _Brand.textPrimary : Colors.white,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  // --- Thank-you state --------------------------------------------------------
  Widget _buildThankYou(bool isWide) {
    final isLow = _wasLowRating;
    final heading = isLow ? 'We hear you!' : 'Thank you for your review!';
    final body = isLow
        ? 'Thank you for sharing your experience. Your feedback has been sent directly to the team and we will work to make things right.'
        : _openedGoogleReview
        ? "We're glad you had a great experience! We've opened Google Maps so you can share it with others."
        : "We're glad you had a great experience! Your feedback has been sent to the team.";

    return Column(
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 500),
          curve: Curves.elasticOut,
          builder: (context, value, child) =>
              Transform.scale(scale: value, child: child),
          child: _buildThankYouBadge(isLow),
        ),
        const SizedBox(height: 26),
        Text(
          heading,
          textAlign: TextAlign.center,
          style: _Brand.serif(isWide ? 30 : 26),
        ),
        const SizedBox(height: 14),
        Text(
          body,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 14.5,
            color: _Brand.textSecondary,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 26),
        _buildSentPill(),
      ],
    );
  }

  /// Soft glowing badge: a heart for low ratings (empathy), a check for high.
  Widget _buildThankYouBadge(bool isLow) {
    return Container(
      width: 112,
      height: 112,
      decoration: BoxDecoration(
        color: _Brand.gold.withValues(alpha: 0.12),
        shape: BoxShape.circle,
      ),
      child: Center(
        child: Container(
          width: 82,
          height: 82,
          decoration: BoxDecoration(
            gradient: _Brand.badgeGradient,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: _Brand.goldDark.withValues(alpha: 0.3),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Icon(
            isLow ? Icons.favorite_rounded : Icons.check_rounded,
            color: Colors.white,
            size: 40,
          ),
        ),
      ),
    );
  }

  Widget _buildSentPill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: _Brand.noticeFill,
        borderRadius: BorderRadius.circular(30),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.send_rounded, color: _Brand.goldDark, size: 18),
          SizedBox(width: 10),
          Text(
            'Feedback Sent Successfully',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: _Brand.goldDark,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotFound() {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: _Brand.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _Brand.rule),
      ),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.storefront_outlined,
            color: _Brand.textSecondary,
            size: 44,
          ),
          SizedBox(height: 16),
          Text(
            "We couldn't find this shop. Please ask the business for a new QR code.",
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: _Brand.textSecondary),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Star button
// ---------------------------------------------------------------------------
class _StarButton extends StatelessWidget {
  final double size;
  final bool active;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;

  const _StarButton({
    required this.size,
    required this.active,
    required this.onTap,
    required this.onHover,
  });

  @override
  Widget build(BuildContext context) {
    final star = Icon(
      Icons.star_rounded,
      size: size,
      color: active ? Colors.white : _Brand.starInactive,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedScale(
          scale: active ? 1.0 : 0.94,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutBack,
          child: active
              ? ShaderMask(
                  shaderCallback: _Brand.starGradient.createShader,
                  child: star,
                )
              : star,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Google Maps pin (same shapes as the landing page's i-maps-color symbol)
// ---------------------------------------------------------------------------
class _MapsPinPainter extends CustomPainter {
  const _MapsPinPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 42, size.height / 58);
    Paint fill(int argb) => Paint()..color = Color(argb);

    canvas.drawPath(
      Path()
        ..moveTo(21, 2)
        ..cubicTo(10.5, 2, 3, 10, 3, 19.5)
        ..relativeCubicTo(0, 4.2, 1.6, 8, 4, 11.6)
        ..lineTo(21, 54)
        ..lineTo(35, 31.1)
        ..relativeCubicTo(2.4, -3.6, 4, -7.4, 4, -11.6)
        ..cubicTo(39, 10, 31.5, 2, 21, 2)
        ..close(),
      fill(0xFFEA4335),
    );
    canvas.drawPath(
      Path()
        ..moveTo(7, 31.1)
        ..cubicTo(4.6, 27.5, 3, 23.7, 3, 19.5)
        ..cubicTo(3, 14.6, 5, 10.2, 8.2, 7)
        ..relativeLineTo(9.6, 11.4)
        ..close(),
      fill(0xFFFBBC04),
    );
    canvas.drawPath(
      Path()
        ..moveTo(8.2, 7)
        ..cubicTo(11.3, 3.9, 15.8, 2, 21, 2)
        ..relativeCubicTo(4.4, 0, 8.3, 1.4, 11.3, 3.7)
        ..lineTo(21, 19)
        ..close(),
      fill(0xF24285F4),
    );
    canvas.drawPath(
      Path()
        ..moveTo(21, 54)
        ..lineTo(7, 31.1)
        ..relativeCubicTo(1.5, 2.3, 4.6, 4.3, 7.4, 4.8)
        ..close(),
      fill(0xFF34A853),
    );
    canvas.drawCircle(const Offset(21, 19.5), 7, fill(0xFFFFFFFF));
    canvas.drawCircle(const Offset(21, 19.5), 4.2, fill(0xE6B31412));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
