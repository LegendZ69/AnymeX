import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/services/storage/anymex_cache_manager.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/utils/image_cropper.dart';
import 'package:anymex/utils/image_header_inspector.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_progress.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:extended_image/extended_image.dart' as ext;
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'ffi_image_decoder.dart';
import 'subsampling_scale_image_view.dart';

class _ResolvedPageImage {
  final File file;
  final ImageDimensions? dimensions;

  const _ResolvedPageImage({
    required this.file,
    required this.dimensions,
  });
}

class SubsamplingImageProvider extends StatefulWidget {
  final PageUrl page;
  final BoxFit fit;
  final Alignment alignment;
  final bool cropBorders;
  final bool isContinuousMode;
  final Widget? placeholder;
  final Function(double width, double height)? onImageLoaded;
  final double? width;
  final double? height;
  final Future<File?>? upscaledFileFuture;

  const SubsamplingImageProvider({
    super.key,
    required this.page,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    required this.cropBorders,
    this.isContinuousMode = false,
    this.placeholder,
    this.onImageLoaded,
    this.width,
    this.height,
    this.upscaledFileFuture,
  });

  @override
  State<SubsamplingImageProvider> createState() =>
      _SubsamplingImageProviderState();
}

class _SubsamplingImageProviderState extends State<SubsamplingImageProvider> {
  static const int _maxSingleTextureDim = 8192;

  Future<_ResolvedPageImage>? _loadFuture;
  File? _upscaledFile;
  bool _useNativeFallback = false;
  int _reloadToken = 0;

  @override
  void initState() {
    super.initState();
    _initLoad();
    _subscribeUpscale();
  }

  @override
  void didUpdateWidget(SubsamplingImageProvider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.url != widget.page.url) {
      _upscaledFile = null;
      _useNativeFallback = false;
      _initLoad();
      _subscribeUpscale();
    } else if (oldWidget.upscaledFileFuture != widget.upscaledFileFuture) {
      _subscribeUpscale();
    }
  }

  void _subscribeUpscale() {
    widget.upscaledFileFuture?.then((file) async {
      if (file != null && mounted) {
        final dims = await _inspectDimensions(file);
        if (!mounted) return;
        setState(() {
          _upscaledFile = file;
          _useNativeFallback = false;
          _loadFuture = Future.value(
            _ResolvedPageImage(file: file, dimensions: dims),
          );
        });
      }
    });
  }

  Future<ImageDimensions?> _inspectDimensions(File file) async {
    final headerDims = await ImageHeaderInspector.readDimensionsFromFile(file);
    if (headerDims != null) return headerDims;
    if (!Platform.isLinux) {
      try {
        final nativeDims =
            await ffiImageDecoder.getImageDimensionsAsync(file.path);
        if (nativeDims != null &&
            nativeDims.length >= 2 &&
            nativeDims[0] > 0 &&
            nativeDims[1] > 0) {
          return ImageDimensions(nativeDims[0], nativeDims[1]);
        }
      } catch (_) {}
    }
    return null;
  }

  void _initLoad({bool forceEvict = false}) {
    if (_upscaledFile != null) {
      _loadFuture = _inspectDimensions(_upscaledFile!).then(
        (dims) => _ResolvedPageImage(file: _upscaledFile!, dimensions: dims),
      );
      return;
    }
    final url = widget.page.url;
    if (url.startsWith('http')) {
      _loadFuture = _fetchCachedImage(url, forceEvict: forceEvict);
    } else {
      _loadFuture = _loadLocalImage(url);
    }
  }

  Future<_ResolvedPageImage> _loadLocalImage(String path) async {
    final file = File(path);
    if (!await ImageHeaderInspector.isValidImageFile(file)) {
      throw const FileSystemException('Local image file is missing or invalid');
    }
    final dims = await _inspectDimensions(file);
    return _ResolvedPageImage(file: file, dimensions: dims);
  }

  Future<_ResolvedPageImage> _fetchCachedImage(
    String url, {
    bool forceEvict = false,
  }) async {
    if (forceEvict) {
      await _syncCookiesForRetry(url);
      try {
        await AnymeXCacheManager.instance.removeFile(url);
      } catch (_) {}
      try {
        await ext.clearDiskCachedImage(url);
      } catch (_) {}
    }

    File file = await AnymeXCacheManager.instance.getSingleFile(
      url,
      headers: widget.page.headers,
    );

    if (!await ImageHeaderInspector.isValidImageFile(file)) {
      try {
        await AnymeXCacheManager.instance.removeFile(url);
      } catch (_) {}
      if (!forceEvict) {
        // Stale or corrupt cached entry: retry once fresh.
        file = await AnymeXCacheManager.instance.getSingleFile(
          url,
          headers: widget.page.headers,
        );
      }
      if (!await ImageHeaderInspector.isValidImageFile(file)) {
        try {
          await AnymeXCacheManager.instance.removeFile(url);
        } catch (_) {}
        throw const FileSystemException(
          'Downloaded image file is empty or not a valid image',
        );
      }
    }

    final dims = await _inspectDimensions(file);
    return _ResolvedPageImage(file: file, dimensions: dims);
  }

  Future<void> _syncCookiesForRetry(String url) async {
    if (!Get.isRegistered<NetworkManager>()) return;
    final nm = Get.find<NetworkManager>();
    if (Get.isRegistered<SourceController>()) {
      final baseUrl = sourceController.activeMangaSource.value?.baseUrl;
      if (baseUrl != null && baseUrl.isNotEmpty) {
        await nm.syncWebViewCookiesForUrl(baseUrl, force: true);
      }
    }
    final uri = Uri.tryParse(url);
    if (uri != null &&
        uri.hasScheme &&
        uri.host.isNotEmpty &&
        uri.host != '127.0.0.1' &&
        uri.host != 'localhost') {
      await nm.syncWebViewCookiesForUrl(url, force: true);
    }
  }

  void _triggerRetry() {
    if (!mounted) return;
    setState(() {
      _useNativeFallback = false;
      _reloadToken++;
      _initLoad(forceEvict: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final effectiveUrl = _upscaledFile?.path ?? widget.page.url;
    final effectiveHeaders =
        _upscaledFile != null ? null : widget.page.headers;

    if (widget.isContinuousMode) {
      return FutureBuilder<_ResolvedPageImage>(
        key: ValueKey('cont_${effectiveUrl}_$_reloadToken'),
        future: _loadFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return widget.placeholder ??
                const Center(child: AnymeXProgressIndicator());
          }
          final resolved = snapshot.data;
          if (resolved == null ||
              !resolved.file.existsSync() ||
              resolved.file.lengthSync() == 0) {
            return _buildErrorWidget(context, _triggerRetry);
          }

          final file = resolved.file;
          final dims = resolved.dimensions;
          final isOversized = dims != null &&
              (dims.height > _maxSingleTextureDim ||
                  dims.width > _maxSingleTextureDim);

          // Ultra-tall vertical strips (e.g. 800x30510 on Rawfree/RawLazy/Klmanga)
          // exceed Metal/OpenGL max texture dimensions (16384px) if uploaded as a
          // single GPU texture via ExtendedImage. Render them as crisp native-decoded
          // vertical tiles instead. Also fall back here if ExtendedImage fails to
          // decode an image (e.g. AVIF/HEIF) on platforms with native FFI decoding.
          if ((isOversized || _useNativeFallback) && !Platform.isLinux) {
            if (dims != null && dims.width > 0 && dims.height > 0) {
              return _TiledStripFileImage(
                key: ValueKey('tiled_${file.path}_$_reloadToken'),
                file: file,
                dimensions: dims,
                width: widget.width,
                onImageLoaded: widget.onImageLoaded,
                placeholder: widget.placeholder,
                errorBuilder: () => _buildErrorWidget(context, _triggerRetry),
              );
            }
          }

          return ext.ExtendedImage.file(
            file,
            key: ValueKey('extfile_${file.path}_$_reloadToken'),
            scale: 1.0,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            alignment: widget.alignment,
            cacheHeight: (Platform.isLinux && isOversized)
                ? _maxSingleTextureDim
                : null,
            isAntiAlias: false,
            enableLoadState: true,
            clearMemoryCacheWhenDispose: true,
            loadStateChanged: (ext.ExtendedImageState state) {
              if (state.extendedImageLoadState == ext.LoadState.loading) {
                return widget.placeholder;
              }
              if (state.extendedImageLoadState == ext.LoadState.completed &&
                  state.extendedImageInfo != null) {
                final img = state.extendedImageInfo!.image;
                widget.onImageLoaded
                    ?.call(img.width.toDouble(), img.height.toDouble());
              }
              if (state.extendedImageLoadState == ext.LoadState.failed) {
                if (!Platform.isLinux &&
                    !_useNativeFallback &&
                    dims != null &&
                    dims.width > 0 &&
                    dims.height > 0) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_useNativeFallback) {
                      setState(() {
                        _useNativeFallback = true;
                      });
                    }
                  });
                  return widget.placeholder ??
                      const Center(child: AnymeXProgressIndicator());
                }
                return _buildErrorWidget(context, _triggerRetry);
              }
              return null;
            },
          );
        },
      );
    }

    if (Platform.isLinux) {
      if (widget.cropBorders) {
        return CroppedNetworkImage(
          url: effectiveUrl,
          headers: effectiveHeaders,
          fit: widget.fit,
          alignment: widget.alignment,
          cropThreshold: 30,
          placeholder: widget.placeholder,
        );
      } else {
        final url = effectiveUrl;
        if (url.startsWith('http')) {
          return ext.ExtendedImage.network(
            url,
            headers: effectiveHeaders,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            alignment: widget.alignment,
            enableLoadState: true,
            loadStateChanged: (ext.ExtendedImageState state) {
              if (state.extendedImageLoadState == ext.LoadState.loading) {
                return widget.placeholder;
              }
              if (state.extendedImageLoadState == ext.LoadState.failed) {
                return _buildErrorWidget(context, () async {
                  try {
                    await ext.clearDiskCachedImage(url);
                  } catch (_) {}
                  if (mounted) state.reLoadImage();
                });
              }
              return null;
            },
          );
        } else {
          final file = File(url);
          if (file.existsSync()) {
            return ext.ExtendedImage.file(
              file,
              scale: 1.0,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              alignment: widget.alignment,
              enableLoadState: true,
              clearMemoryCacheWhenDispose: true,
              loadStateChanged: (ext.ExtendedImageState state) {
                if (state.extendedImageLoadState == ext.LoadState.loading) {
                  return widget.placeholder;
                }
                if (state.extendedImageLoadState == ext.LoadState.failed) {
                  return _buildErrorWidget(context, _triggerRetry);
                }
                return null;
              },
            );
          } else {
            return _buildErrorWidget(context, _triggerRetry);
          }
        }
      }
    }

    return FutureBuilder<_ResolvedPageImage>(
      key: ValueKey('paged_${effectiveUrl}_$_reloadToken'),
      future: _loadFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return widget.placeholder ??
              const Center(child: AnymeXProgressIndicator());
        }
        final resolved = snapshot.data;
        if (resolved != null) {
          final file = resolved.file;
          if (file.existsSync() && file.lengthSync() > 0) {
            final scaleType = widget.fit == BoxFit.fitWidth
                ? ScaleType.fitWidth
                : ScaleType.centerInside;
            Widget subsamplingView = SubsamplingScaleImageView(
              key: ValueKey('${file.path}_$_reloadToken'),
              image: FileImage(file, scale: 1.0),
              resolvedFilePath: file.path,
              cropBorders: widget.cropBorders,
              fit: widget.fit,
              minimumScaleType: scaleType,
              panEnabled: false,
              zoomEnabled: false,
              quickScaleEnabled: false,
              loadStateChanged: (SubsamplingImageState state) {
                if (state.loadState == LoadState.loading) {
                  return widget.placeholder ??
                      const Center(child: AnymeXProgressIndicator());
                }
                if (state.loadState == LoadState.failed) {
                  return _buildErrorWidget(context, _triggerRetry);
                }
                return null;
              },
            );
            if (widget.width != null) {
              subsamplingView = SizedBox(
                width: widget.width,
                child: subsamplingView,
              );
            }
            return subsamplingView;
          }
        }
        return _buildErrorWidget(context, _triggerRetry);
      },
    );
  }

  Widget _buildErrorWidget(BuildContext context, VoidCallback onRetry) {
    final colors = Theme.of(context).colorScheme;
    final content = Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.error.withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.broken_image_rounded,
                color: colors.error,
                size: 32,
              ),
            ),
            const SizedBox(height: 12),
            AnymeXText(
              context.l10n.failedToLoadPage,
              variant: TextVariant.bold,
              size: 14,
            ),
            const SizedBox(height: 6),
            AnymeXText(
              context.l10n.tapRetryToAttemptLoading,
              size: 12,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 14),
            InkWell(
              onTap: onRetry,
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.primary,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.refresh_rounded,
                      size: 16,
                      color: colors.onPrimary,
                    ),
                    const SizedBox(width: 8),
                    AnymeXText(
                      context.l10n.actionRetry,
                      variant: TextVariant.bold,
                      size: 13,
                      color: colors.onPrimary,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.height != null && widget.width != null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: content,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenHeight = MediaQuery.of(context).size.height;
        final targetHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : (constraints.hasBoundedWidth
                ? constraints.maxWidth * 1.4
                : screenHeight * 0.7);
        return SizedBox(
          width: constraints.hasBoundedWidth
              ? constraints.maxWidth
              : double.infinity,
          height: targetHeight > 0 ? targetHeight : screenHeight * 0.7,
          child: content,
        );
      },
    );
  }
}

/// Renders oversized/ultra-tall manga strips (e.g. 800x30510) or native-only
/// image formats (e.g. AVIF/HEIF) as a seamless vertical stack of native-decoded
/// tiles, staying safely below GPU max texture limits (16,384px on Metal).
class _TiledStripFileImage extends StatefulWidget {
  final File file;
  final ImageDimensions dimensions;
  final double? width;
  final Function(double width, double height)? onImageLoaded;
  final Widget? placeholder;
  final Widget Function() errorBuilder;

  const _TiledStripFileImage({
    super.key,
    required this.file,
    required this.dimensions,
    this.width,
    this.onImageLoaded,
    this.placeholder,
    required this.errorBuilder,
  });

  @override
  State<_TiledStripFileImage> createState() => _TiledStripFileImageState();
}

class _TiledStripFileImageState extends State<_TiledStripFileImage> {
  static const int _sliceHeightPx = 3072;

  late final int _sampleSize;
  late final List<({int top, int bottom})> _slices;
  late final List<ui.Image?> _sliceImages;
  final List<Object> _cancelTokens = [];
  bool _hasFatalError = false;
  bool _reportedLoaded = false;

  @override
  void initState() {
    super.initState();
    final w = widget.dimensions.width;
    final h = widget.dimensions.height;
    var sample = 1;
    while ((w ~/ sample) > 4096) {
      sample *= 2;
    }
    _sampleSize = sample;

    final slices = <({int top, int bottom})>[];
    for (var y = 0; y < h; y += _sliceHeightPx) {
      final bottom = (y + _sliceHeightPx < h) ? (y + _sliceHeightPx) : h;
      if ((bottom - y) >= _sampleSize) {
        slices.add((top: y, bottom: bottom));
      }
    }
    _slices = slices;
    _sliceImages = List<ui.Image?>.filled(slices.length, null);
    for (var i = 0; i < slices.length; i++) {
      _cancelTokens.add(Object());
    }
    _decodeSlicesSequentially();
  }

  Future<void> _decodeSlicesSequentially() async {
    final w = widget.dimensions.width;
    var succeeded = 0;
    for (var i = 0; i < _slices.length; i++) {
      if (!mounted) return;
      final slice = _slices[i];
      final destW = w ~/ _sampleSize;
      final destH = (slice.bottom - slice.top) ~/ _sampleSize;
      if (destW <= 0 || destH <= 0) continue;

      final result = await ffiImageDecoder.decodeRegionAsync(
        DecodeParams(
          filePath: widget.file.path,
          left: 0,
          top: slice.top,
          right: w,
          bottom: slice.bottom,
          sampleSize: _sampleSize,
          cropBorders: false,
        ),
        cancelToken: _cancelTokens[i],
      );
      if (!mounted) {
        if (result?.pointerAddress != null) {
          calloc.free(Pointer<Uint8>.fromAddress(result!.pointerAddress!));
        }
        return;
      }
      if (result == null || result.pointerAddress == null) {
        if (succeeded == 0 && mounted) {
          setState(() => _hasFatalError = true);
          return;
        }
        continue;
      }

      final pointer = Pointer<Uint8>.fromAddress(result.pointerAddress!);
      final bytes = pointer.asTypedList(destW * destH * 4);
      final completer = Completer<ui.Image?>();
      try {
        ui.decodeImageFromPixels(
          bytes,
          destW,
          destH,
          ui.PixelFormat.rgba8888,
          (ui.Image img) {
            calloc.free(pointer);
            if (!completer.isCompleted) completer.complete(img);
          },
        );
      } catch (_) {
        calloc.free(pointer);
        if (!completer.isCompleted) completer.complete(null);
      }

      final img = await completer.future;
      if (!mounted) {
        img?.dispose();
        return;
      }
      if (img != null) {
        succeeded++;
        setState(() {
          _sliceImages[i]?.dispose();
          _sliceImages[i] = img;
        });
        if (!_reportedLoaded) {
          _reportedLoaded = true;
          widget.onImageLoaded?.call(
            widget.dimensions.width.toDouble(),
            widget.dimensions.height.toDouble(),
          );
        }
      } else if (succeeded == 0) {
        setState(() => _hasFatalError = true);
        return;
      }
    }

    if (succeeded == 0 && mounted) {
      setState(() => _hasFatalError = true);
    }
  }

  @override
  void dispose() {
    for (final token in _cancelTokens) {
      ffiImageDecoder.cancel(token);
    }
    for (var i = 0; i < _sliceImages.length; i++) {
      _sliceImages[i]?.dispose();
      _sliceImages[i] = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_hasFatalError) {
      return widget.errorBuilder();
    }
    final totalW = widget.dimensions.width.toDouble();
    final targetW = widget.width ?? MediaQuery.sizeOf(context).width;
    return SizedBox(
      width: targetW,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(_slices.length, (i) {
          final slice = _slices[i];
          final sliceH = (slice.bottom - slice.top).toDouble();
          final displayH = targetW * (sliceH / totalW);
          final img = _sliceImages[i];
          if (img == null) {
            return SizedBox(
              width: targetW,
              height: displayH,
              child: i == 0
                  ? (widget.placeholder ??
                      const Center(child: AnymeXProgressIndicator()))
                  : const SizedBox.shrink(),
            );
          }
          return SizedBox(
            width: targetW,
            height: displayH,
            child: RawImage(
              image: img,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium,
            ),
          );
        }),
      ),
    );
  }
}
