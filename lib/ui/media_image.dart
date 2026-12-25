import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/services.dart';

/// The longest side decoded when nothing smaller is asked for: the viewer's
/// bound, under common GPU texture limits.
const maxDecodeSide = 4096;

/// [provider] decoded to fit within [width] x [height] (each
/// [maxDecodeSide] when not given), keeping its aspect ratio and never
/// upscaling. Bounding both sides stops a preview with enormous or extreme
/// dimensions from allocating a huge bitmap; [BoxFit] and blurs only change
/// how the decoded image is drawn.
ImageProvider boundedImage(ImageProvider provider, {int? width, int? height}) =>
    ResizeImage(
      provider,
      width: width ?? maxDecodeSide,
      height: height ?? maxDecodeSide,
      policy: ResizeImagePolicy.fit,
    );

class MediaImage extends StatefulWidget {
  const MediaImage({
    super.key,
    required this.url,
    required this.board,
    this.savedUri,
    this.onSavedError,
    this.fit = BoxFit.contain,
    this.cacheWidth,
    this.cacheHeight,
    this.maxDimension,
    this.errorMessage = 'The original image is unavailable.',
    this.mediaService,
    this.errorWidget,
    this.loadingWidget,
    this.showProgress = false,
    this.progressBuilder,
  });

  final String url;
  final Board board;

  /// The downloaded copy (`AppState.downloadedFile`), shown instead of
  /// loading [url]. When it cannot be read or decoded, [onSavedError] is
  /// called and [url] loads as usual.
  final String? savedUri;
  final VoidCallback? onSavedError;
  final BoxFit fit;
  final int? cacheWidth;
  final int? cacheHeight;

  /// Caps the decoded size on the longest side, preserving aspect ratio.
  /// Overrides [cacheWidth] and [cacheHeight]; images are never upscaled.
  /// Without any of the three, [maxDecodeSide] applies, and a side not
  /// given is bounded by it too.
  final int? maxDimension;
  final String errorMessage;
  final MediaService? mediaService;
  final Widget? errorWidget;
  final Widget? loadingWidget;

  /// Shows a progress bar while loading instead of [loadingWidget]; it fills
  /// as bytes arrive when the size is known (network images).
  final bool showProgress;

  /// Builds the loading indicator from the fraction loaded, which is null
  /// when the size is unknown (natively fetched media reports no progress).
  /// Takes precedence over [showProgress] and [loadingWidget].
  final Widget Function(double? progress)? progressBuilder;

  /// Whether [url] is fetched and prepared natively rather than handed to
  /// [NetworkImage]: authenticated Gelbooru media, Sankaku AVIF previews,
  /// and Nozomi and Realbooru media (sent with the site as Referer).
  /// Flutter decodes AVIF through Android's ImageDecoder while blocking the
  /// UI thread for the whole decode, so a grid of them freezes the app; the
  /// native side converts them on a background thread instead.
  static bool fetchesNatively(Board board, String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    return switch (board) {
      Board.gelbooru =>
        (host == 'gelbooru.com' || host.endsWith('.gelbooru.com')) &&
            uri.queryParameters['api_key']?.isNotEmpty == true &&
            uri.queryParameters['user_id']?.isNotEmpty == true,
      Board.sankaku || Board.idolcomplex =>
        (host == 'sankakucomplex.com' ||
                host.endsWith('.sankakucomplex.com')) &&
            uri.path.toLowerCase().endsWith('.avif'),
      Board.nozomi => host.endsWith('.gold-usergeneratedcontent.net'),
      Board.realbooru =>
        host == 'realbooru.com' || host.endsWith('.realbooru.com'),
      _ => false,
    };
  }

  @override
  State<MediaImage> createState() => _MediaImageState();
}

class _MediaImageState extends State<MediaImage> {
  // Bytes read from the downloaded copy or fetched natively, started by the
  // first build that needs them.
  Future<Uint8List>? _mediaFuture;
  // The downloaded copy in use; null once it failed. One that appears while
  // the image already shows (it was just downloaded) is left for next time.
  String? _saved;

  bool get _hasUrl => widget.url.trim().isNotEmpty;
  bool get _useNativeFetch =>
      _hasUrl && MediaImage.fetchesNatively(widget.board, widget.url);
  MediaService get _service => widget.mediaService ?? MediaService();

  @override
  void initState() {
    super.initState();
    _saved = widget.savedUri;
  }

  @override
  void didUpdateWidget(covariant MediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url == widget.url && oldWidget.board == widget.board) return;
    // A refreshed link does not change the downloaded copy.
    if (_saved != null && _saved == widget.savedUri) return;
    _saved = widget.savedUri;
    _mediaFuture = null;
  }

  Future<Uint8List> _readSaved(String uri) {
    final read = _service.readDownload(uri);
    read.then<void>((_) {}, onError: (_) => _failSaved(read));
    return read;
  }

  void _failSaved(Future<Uint8List> read) {
    if (!mounted || !identical(read, _mediaFuture)) return;
    setState(() {
      _saved = null;
      _mediaFuture = null;
    });
    widget.onSavedError?.call();
  }

  ImageProvider _bounded(ImageProvider provider) {
    final max = widget.maxDimension;
    final width = widget.cacheWidth, height = widget.cacheHeight;
    if (max == null && width != null && height != null) {
      return ResizeImage(provider, width: width, height: height);
    }
    return boundedImage(provider, width: max ?? width, height: max ?? height);
  }

  Widget _error() =>
      widget.errorWidget ??
      Padding(
        padding: const EdgeInsets.all(24),
        child: Text(widget.errorMessage, textAlign: TextAlign.center),
      );

  Widget _loading([ImageChunkEvent? progress]) {
    final total = progress?.expectedTotalBytes;
    final value = total == null || total <= 0
        ? null
        : (progress!.cumulativeBytesLoaded / total).clamp(0.0, 1.0);
    final builder = widget.progressBuilder;
    if (builder != null) return builder(value);
    if (!widget.showProgress) {
      return widget.loadingWidget ??
          const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: SizedBox(
        width: 200,
        child: LinearProgressIndicator(
          key: const ValueKey('media_progress'),
          value: value,
          minHeight: 4,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    if (saved != null) {
      final read = _mediaFuture ??= _readSaved(saved);
      return FutureBuilder<Uint8List>(
        // Another copy starts over instead of showing the old bytes.
        key: ObjectKey(read),
        future: read,
        // Reading a file takes a moment at most: no loading indicator.
        builder: (_, snapshot) => snapshot.hasData
            ? Image(
                image: _bounded(MemoryImage(snapshot.data!)),
                fit: widget.fit,
                errorBuilder: (_, _, _) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _failSaved(read),
                  );
                  return const SizedBox.shrink();
                },
              )
            : const SizedBox.shrink(),
      );
    }
    if (!_hasUrl) return _error();
    if (!_useNativeFetch) {
      return Image(
        image: _bounded(NetworkImage(widget.url)),
        fit: widget.fit,
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : _loading(progress),
        errorBuilder: (_, _, _) => _error(),
      );
    }

    return FutureBuilder<Uint8List>(
      future: _mediaFuture ??= _service.fetchMedia(
        board: widget.board,
        url: widget.url,
      ),
      builder: (_, snapshot) {
        if (snapshot.hasError || !snapshot.hasData) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return _loading();
          }
          return _error();
        }
        return Image(
          image: _bounded(MemoryImage(snapshot.data!)),
          fit: widget.fit,
          errorBuilder: (_, _, _) => _error(),
        );
      },
    );
  }
}
