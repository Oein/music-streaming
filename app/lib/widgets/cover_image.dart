import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class CoverImage extends StatelessWidget {
  const CoverImage({
    super.key,
    required this.imageUrl,
    this.fallback,
    this.placeholder,
    this.fadeInDuration = const Duration(milliseconds: 500),
  });

  final String imageUrl;
  final Widget? fallback;
  final Widget? placeholder;
  final Duration fadeInDuration;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      // Decode from bytes on the Flutter canvas. Retaining the browser image
      // element through CachedNetworkImage can blank covers on route changes.
      return Image.network(
        imageUrl,
        fit: BoxFit.cover,
        frameBuilder: placeholder == null
            ? null
            : (_, child, frame, __) => frame == null ? placeholder! : child,
        errorBuilder: (_, __, ___) => fallback ?? const SizedBox.shrink(),
      );
    }
    return CachedNetworkImage(
      imageUrl: imageUrl,
      fit: BoxFit.cover,
      fadeInDuration: fadeInDuration,
      placeholder: placeholder == null ? null : (_, __) => placeholder!,
      errorWidget: fallback == null ? null : (_, __, ___) => fallback!,
    );
  }
}
