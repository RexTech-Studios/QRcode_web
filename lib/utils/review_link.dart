import 'dart:convert';

/// What kind of link a sales person pasted, and so what the app will save.
enum ReviewLinkKind {
  /// Already a link that opens the review form (owner's g.page link, or a
  /// write-a-review link). Saved as it is.
  direct,

  /// Turned into a direct write-a-review link, from a Place ID or from the
  /// business id inside a long Google Maps link.
  converted,

  /// A short Maps share link (maps.app.goo.gl). It can't be read without
  /// opening it, so it is saved as it is, and opens the business page rather
  /// than the review form.
  shortMapsLink,

  /// Anything else; saved as typed and checked by the usual rules.
  other,
}

class ReviewLink {
  /// What gets saved.
  final String url;
  final ReviewLinkKind kind;
  const ReviewLink(this.url, this.kind);
}

/// The link that opens Google's "write a review" form for a business.
String writeReviewUrlForPlaceId(String placeId) =>
    'https://search.google.com/local/writereview?placeid=$placeId';

/// Where a sales person can look a business up and copy its Place ID. Works in
/// a phone browser.
const String placeIdFinderUrl =
    'https://geo-devrel-javascript-samples.web.app/samples/places-placeid-finder/app/dist/';

final RegExp _placeId = RegExp(r'^(ChIJ|GhIJ)[A-Za-z0-9_-]{16,200}$');

// The business id Google puts in a Maps link: "!1s0x3b080dee8994f15f:0x1c69...".
final RegExp _featureIdTagged = RegExp(
  r'(?:!1s|ftid=)0x([0-9a-fA-F]{1,16}):0x([0-9a-fA-F]{1,16})',
);
final RegExp _featureIdAny = RegExp(
  r'0x([0-9a-fA-F]{1,16}):0x([0-9a-fA-F]{1,16})',
);

/// The ChIJ Place ID that a Maps business id (two hex numbers) stands for.
/// A ChIJ Place ID is those two 64-bit numbers, packed and base64-encoded.
/// BigInt is used because plain integers lose precision in a web browser.
String? placeIdFromFeatureId(String firstHex, String secondHex) {
  final first = BigInt.parse(firstHex, radix: 16);
  final second = BigInt.parse(secondHex, radix: 16);
  // Without a first half this is not a place that has a ChIJ id.
  if (first == BigInt.zero) return null;

  List<int> littleEndian(BigInt v) => [
    for (var i = 0; i < 8; i++) ((v >> (8 * i)) & BigInt.from(0xff)).toInt(),
  ];

  final bytes = <int>[
    0x0a, 0x12, 0x09, // the packing Google uses for this kind of id
    ...littleEndian(first),
    0x11,
    ...littleEndian(second),
  ];
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// Works out the link to save from whatever was pasted: a Place ID, a long
/// Google Maps link, or a link that already opens the review form.
ReviewLink interpretReviewLink(String input) {
  final text = input.trim();

  if (_placeId.hasMatch(text)) {
    return ReviewLink(writeReviewUrlForPlaceId(text), ReviewLinkKind.converted);
  }

  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
    return ReviewLink(text, ReviewLinkKind.other);
  }
  final host = uri.host.toLowerCase();
  final path = uri.path.toLowerCase();

  if (host == 'search.google.com' && path.startsWith('/local/writereview')) {
    return ReviewLink(text, ReviewLinkKind.direct);
  }
  if (host == 'g.page' && path.endsWith('/review')) {
    return ReviewLink(text, ReviewLinkKind.direct);
  }
  if (host == 'maps.app.goo.gl' || (host == 'goo.gl' && path.startsWith('/maps'))) {
    return ReviewLink(text, ReviewLinkKind.shortMapsLink);
  }

  // A long Maps link carries the business id; build the review link from it.
  final isMapsPage =
      (host == 'google.com' || host.endsWith('.google.com')) &&
      path.contains('/maps');
  if (isMapsPage) {
    String decoded;
    try {
      decoded = Uri.decodeFull(text);
    } catch (_) {
      decoded = text;
    }
    final match =
        _featureIdTagged.firstMatch(decoded) ?? _featureIdAny.firstMatch(decoded);
    if (match != null) {
      final id = placeIdFromFeatureId(match.group(1)!, match.group(2)!);
      if (id != null) {
        return ReviewLink(writeReviewUrlForPlaceId(id), ReviewLinkKind.converted);
      }
    }
  }
  return ReviewLink(text, ReviewLinkKind.other);
}
