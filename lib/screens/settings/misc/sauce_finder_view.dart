import 'dart:async';
import 'dart:io';

import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/models/sauce/sauce_result.dart';
import 'package:anymex/screens/anime/details_page.dart';
import 'package:anymex/screens/browser/privacy_browser_page.dart';
import 'package:anymex/screens/manga/details_page.dart';
import 'package:anymex/screens/search/search_view.dart';
import 'package:anymex/services/image_search/image_search_service.dart';
import 'package:anymex/services/image_search/native_image_search_bridge.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/sauce_finder.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:iconsax/iconsax.dart';
import 'package:url_launcher/url_launcher.dart';

enum _ImageSearchMode { mangaCover, animeScene }

class SauceFinderView extends StatefulWidget {
  final String? initialImageUrl;
  final Map<String, String>? initialImageHeaders;
  final String? sourceBaseUrl;
  final Uint8List? initialImageBytes;
  final File? initialImageFile;
  final String? seriesTitle;
  final ItemType? initialMediaType;
  final ValueChanged<String>? onTitleSelected;

  const SauceFinderView({
    super.key,
    this.initialImageUrl,
    this.initialImageHeaders,
    this.sourceBaseUrl,
    this.initialImageBytes,
    this.initialImageFile,
    this.seriesTitle,
    this.initialMediaType,
    this.onTitleSelected,
  });

  @override
  State<SauceFinderView> createState() => _SauceFinderViewState();
}

class _SauceFinderViewState extends State<SauceFinderView> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _lookupController = TextEditingController();
  final FocusNode _shortcutFocusNode = FocusNode(debugLabel: 'ImageSearchRoot');

  late _ImageSearchMode _mode;
  bool _openInBuiltInBrowser = true;
  bool _preferDirectUpload = false;
  bool _showUrlInput = false;
  bool _includeAdult = false;

  Uint8List? _imageBytes;
  String? _imageUrl;
  String _imageFilename = 'image.jpg';
  bool _isLoadingImage = false;

  bool _isScanning = false;
  bool _isRunningOcr = false;
  bool _isLookingUpSeries = false;

  List<String> _ocrCandidates = const [];
  List<SauceResult> _traceMoeResults = const [];
  List<SauceNaoMatch> _sauceNaoResults = const [];
  List<SeriesLookupMatch> _seriesMatches = const [];
  String? _scanError;
  String? _sauceNaoError;
  int _lookupGeneration = 0;

  bool get _hasImage =>
      (_imageBytes != null && _imageBytes!.isNotEmpty) ||
      (_imageUrl != null && _imageUrl!.trim().isNotEmpty);

  bool get _isMangaMode => _mode == _ImageSearchMode.mangaCover;

  String get _sauceNaoApiKey =>
      General.sauceNaoApiKey.get<String>('').trim();

  bool get _canUseDirectUrl {
    if (_preferDirectUpload) return false;
    if (!ImageSearchService.isPublicHttpUrl(_imageUrl)) return false;
    final headers = widget.initialImageHeaders;
    if (headers != null && headers.isNotEmpty) {
      final hasProtected = headers.keys.any((k) {
        final lower = k.toLowerCase();
        return lower == 'cookie' ||
            lower == 'authorization' ||
            lower == 'referer';
      });
      if (hasProtected) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMediaType == ItemType.anime
        ? _ImageSearchMode.animeScene
        : _ImageSearchMode.mangaCover;
    _includeAdult = General.hideAdultContent.get<bool>(true)
        ? false
        : General.searchIsAdult.get<bool>(false);
    if (widget.seriesTitle != null && widget.seriesTitle!.trim().isNotEmpty) {
      _lookupController.text = widget.seriesTitle!.trim();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _hydrateInitialInputs();
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _lookupController.dispose();
    _shortcutFocusNode.dispose();
    super.dispose();
  }

  Future<void> _hydrateInitialInputs() async {
    if (widget.initialImageBytes != null &&
        widget.initialImageBytes!.isNotEmpty) {
      _setImage(
        bytes: widget.initialImageBytes,
        url: widget.initialImageUrl,
        filename: 'cover.png',
        autoScan: true,
      );
      return;
    }

    if (widget.initialImageFile != null &&
        await widget.initialImageFile!.exists()) {
      final bytes = await widget.initialImageFile!.readAsBytes();
      if (!mounted) return;
      _setImage(
        bytes: bytes,
        filename: widget.initialImageFile!.uri.pathSegments.isNotEmpty
            ? widget.initialImageFile!.uri.pathSegments.last
            : 'image.jpg',
        autoScan: true,
      );
      return;
    }

    final initialUrl = widget.initialImageUrl?.trim() ?? '';
    if (initialUrl.isNotEmpty) {
      setState(() {
        _imageUrl = initialUrl;
        _isLoadingImage = true;
      });
      final bytes = await ImageSearchService.fetchImageBytes(
        initialUrl,
        headers: widget.initialImageHeaders,
        sourceBaseUrl: widget.sourceBaseUrl,
      );
      if (!mounted) return;
      setState(() {
        _imageBytes = bytes;
        _isLoadingImage = false;
      });
      await _runAutomaticScan();
      return;
    }

    if (_lookupController.text.trim().isNotEmpty) {
      await _runSeriesLookup(_lookupController.text.trim());
    }
  }

  void _setImage({
    Uint8List? bytes,
    String? url,
    String filename = 'image.jpg',
    bool autoScan = true,
  }) {
    setState(() {
      _imageBytes = bytes;
      _imageUrl = url?.trim().isNotEmpty == true ? url!.trim() : null;
      _imageFilename = filename;
      _ocrCandidates = const [];
      _traceMoeResults = const [];
      _sauceNaoResults = const [];
      _scanError = null;
      _sauceNaoError = null;
      _showUrlInput = false;
    });
    if (autoScan) {
      unawaited(_runAutomaticScan());
    }
  }

  Future<void> _pickImageFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      Uint8List? bytes = file.bytes;
      if ((bytes == null || bytes.isEmpty) && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) return;
      if (!mounted) return;
      _setImage(
        bytes: bytes,
        filename: file.name.isNotEmpty ? file.name : 'image.jpg',
        autoScan: true,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanError = context.l10n.failedToPickImage(e.toString());
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    // 1. Try reading a raw image from the native clipboard (macOS screenshots / Copy Image).
    final clipImage = await NativeImageSearchBridge.readClipboardImage();
    if (clipImage != null && clipImage.isNotEmpty) {
      if (!mounted) return;
      _setImage(
        bytes: clipImage,
        filename: 'clipboard_${DateTime.now().millisecondsSinceEpoch}.png',
        autoScan: true,
      );
      snackBar('Pasted image from clipboard');
      return;
    }

    // 2. Fallback: check clipboard text for an image URL or local file path.
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      snackBar('No image or image URL found in clipboard');
      return;
    }

    if (text.startsWith('http://') ||
        text.startsWith('https://') ||
        text.startsWith('file://') ||
        File(text).existsSync()) {
      await _loadImageFromUrl(text);
    } else {
      // Plain text — treat as a series title lookup!
      _lookupController.text = text;
      await _runSeriesLookup(text);
      snackBar('Searching series for "$text"');
    }
  }

  Future<void> _loadImageFromUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return;
    setState(() {
      _isLoadingImage = true;
      _scanError = null;
      _showUrlInput = false;
    });
    final bytes = await ImageSearchService.fetchImageBytes(trimmed);
    if (!mounted) return;
    if (bytes == null && !ImageSearchService.isPublicHttpUrl(trimmed)) {
      setState(() {
        _isLoadingImage = false;
        _scanError = 'Could not load image from "$trimmed".';
      });
      return;
    }
    setState(() => _isLoadingImage = false);
    _setImage(
      bytes: bytes,
      url: ImageSearchService.isPublicHttpUrl(trimmed) ? trimmed : null,
      filename: 'url_image.jpg',
      autoScan: true,
    );
  }

  Future<void> _copyImageToClipboard() async {
    final bytes = _imageBytes;
    if (bytes != null && bytes.isNotEmpty && NativeImageSearchBridge.isSupported) {
      final ok = await NativeImageSearchBridge.writeClipboardImage(bytes);
      if (ok) {
        snackBar('Image copied to clipboard (⌘V to paste in any browser)');
        return;
      }
    }
    if (_imageUrl != null && _imageUrl!.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: _imageUrl!));
      snackBar('Image URL copied to clipboard');
      return;
    }
    snackBar('No image available to copy');
  }

  void _clearImage() {
    setState(() {
      _imageBytes = null;
      _imageUrl = null;
      _ocrCandidates = const [];
      _traceMoeResults = const [];
      _sauceNaoResults = const [];
      _scanError = null;
      _sauceNaoError = null;
      _urlController.clear();
    });
  }

  Future<void> _runAutomaticScan() async {
    if (!_hasImage) return;

    final tasks = <Future<void>>[];

    if (_imageBytes != null &&
        _imageBytes!.isNotEmpty &&
        NativeImageSearchBridge.isSupported) {
      tasks.add(_runOcrScan());
    }

    if (_mode == _ImageSearchMode.animeScene) {
      tasks.add(_runTraceMoeSearch());
    }

    if (_sauceNaoApiKey.isNotEmpty) {
      tasks.add(_runSauceNaoApiSearch());
    }

    await Future.wait(tasks);

    // If OCR found a title and user hasn't typed a manual lookup yet, auto-query databases!
    if (!mounted) return;
    final currentQuery = _lookupController.text.trim();
    if (_ocrCandidates.isNotEmpty &&
        (currentQuery.isEmpty || currentQuery == (widget.seriesTitle ?? '').trim())) {
      final best = _ocrCandidates.first;
      if (_seriesMatches.isEmpty) {
        _lookupController.text = best;
        await _runSeriesLookup(best);
      }
    } else if (currentQuery.isNotEmpty && _seriesMatches.isEmpty) {
      await _runSeriesLookup(currentQuery);
    }
  }

  Future<void> _runOcrScan() async {
    final bytes = _imageBytes;
    if (bytes == null || bytes.isEmpty || !NativeImageSearchBridge.isSupported) {
      return;
    }
    setState(() => _isRunningOcr = true);
    try {
      final blocks = await NativeImageSearchBridge.recognizeText(bytes);
      final candidates = ImageSearchService.extractTitleCandidates(blocks);
      if (!mounted) return;
      setState(() {
        _ocrCandidates = candidates;
        _isRunningOcr = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isRunningOcr = false);
    }
  }

  Future<void> _runTraceMoeSearch() async {
    if (!_hasImage) return;
    setState(() {
      _isScanning = true;
      _scanError = null;
    });
    try {
      final results = await SauceFinder.searchTraceMoe(
        imageBytes: _imageBytes,
        imageUrl: _imageBytes == null ? _imageUrl : null,
        filename: _imageFilename,
        limit: 8,
      );
      if (!mounted) return;
      setState(() {
        _traceMoeResults = results;
        _isScanning = false;
        if (results.isEmpty && _mode == _ImageSearchMode.animeScene) {
          _scanError =
              'No anime scene match found on trace.moe. Try Google Lens, Yandex, or SauceNAO for covers & manga.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isScanning = false;
        _scanError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _runSauceNaoApiSearch() async {
    final key = _sauceNaoApiKey;
    if (key.isEmpty || !_hasImage) return;
    setState(() => _sauceNaoError = null);
    try {
      final matches = await ImageSearchService.searchSauceNao(
        imageBytes: _imageBytes,
        imageUrl: _imageBytes == null ? _imageUrl : null,
        apiKey: key,
        filename: _imageFilename,
      );
      if (!mounted) return;
      setState(() => _sauceNaoResults = matches);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sauceNaoError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _runSeriesLookup(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      setState(() => _seriesMatches = const []);
      return;
    }
    final gen = ++_lookupGeneration;
    setState(() => _isLookingUpSeries = true);
    try {
      final matches = await ImageSearchService.searchAllDatabases(
        trimmed,
        isManga: _isMangaMode,
        includeAdult: _includeAdult,
      );
      if (!mounted || gen != _lookupGeneration) return;
      setState(() {
        _seriesMatches = matches;
        _isLookingUpSeries = false;
      });
    } catch (_) {
      if (mounted && gen == _lookupGeneration) {
        setState(() => _isLookingUpSeries = false);
      }
    }
  }

  Future<void> _launchReverseEngine(ReverseImageEngine engine) async {
    if (!_hasImage) {
      snackBar('Pick, paste, or enter an image first');
      return;
    }

    final useDirectUrl = _canUseDirectUrl && _imageUrl != null;

    if (useDirectUrl) {
      final targetUrl = engine.searchByUrl(_imageUrl!);
      if (_openInBuiltInBrowser) {
        navigate(() => PrivacyBrowserPage(initialUrl: targetUrl));
      } else {
        final uri = Uri.tryParse(targetUrl);
        if (uri != null) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      }
      return;
    }

    // Local file, clipboard screenshot, or hotlink-protected extension cover:
    Uint8List? bytes = _imageBytes;
    if ((bytes == null || bytes.isEmpty) && _imageUrl != null) {
      bytes = await ImageSearchService.fetchImageBytes(
        _imageUrl!,
        headers: widget.initialImageHeaders,
        sourceBaseUrl: widget.sourceBaseUrl,
      );
      if (mounted && bytes != null) {
        setState(() => _imageBytes = bytes);
      }
    }

    // Always mirror bytes onto clipboard on macOS so ⌘V works as an instant backup.
    if (bytes != null && bytes.isNotEmpty && NativeImageSearchBridge.isSupported) {
      unawaited(NativeImageSearchBridge.writeClipboardImage(bytes));
    }

    if (_openInBuiltInBrowser) {
      if (!mounted) return;
      navigate(
        () => PrivacyBrowserPage(
          initialUrl: engine.uploadPageUrl,
          uploadImageBytes: bytes,
          uploadImageName: _imageFilename,
          uploadEngine: engine,
        ),
      );
      if (NativeImageSearchBridge.isSupported && bytes != null) {
        snackBar(
          'Uploading image to ${engine.label} (also copied to clipboard — ⌘V if prompted)',
          duration: 3000,
        );
      }
      return;
    }

    // External browser with local bytes: copy image to clipboard and open upload page.
    final uri = Uri.tryParse(engine.uploadPageUrl);
    if (uri != null) {
      if (NativeImageSearchBridge.isSupported && bytes != null) {
        snackBar(
          'Image copied — press ⌘V in ${engine.label} to search',
          duration: 3500,
        );
      }
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _useOrSearchTitle(String title, {bool forceExtensions = false}) {
    final cleaned = title.trim();
    if (cleaned.isEmpty) return;

    if (!forceExtensions && widget.onTitleSelected != null) {
      Navigator.of(context).pop();
      widget.onTitleSelected!(cleaned);
      return;
    }

    final targetType = widget.initialMediaType ??
        (_isMangaMode ? ItemType.manga : ItemType.anime);
    navigate(
      () => SearchPage(
        searchTerm: cleaned,
        isManga: targetType == ItemType.manga,
        type: targetType,
        initialServiceType:
            forceExtensions ? ServicesType.extensions : null,
      ),
    );
  }

  void _openSeriesDetails(SeriesLookupMatch match) {
    if (match.anilistId != null && match.anilistId!.isNotEmpty) {
      final media = Media(
        id: match.anilistId!,
        idMal: match.malId ?? '0',
        title: match.title,
        romajiTitle: match.romajiTitle ?? match.title,
        poster: match.coverUrl,
        mediaType: match.isManga ? ItemType.manga : ItemType.anime,
        serviceType: ServicesType.anilist,
      );
      if (match.isManga) {
        navigate(() => MangaDetailsPage(media: media, tag: 'img_${media.id}'));
      } else {
        navigate(() => AnimeDetailsPage(media: media, tag: 'img_${media.id}'));
      }
      return;
    }

    if (match.malId != null && match.malId!.isNotEmpty) {
      final media = Media(
        id: match.malId!,
        idMal: match.malId!,
        title: match.title,
        romajiTitle: match.romajiTitle ?? match.title,
        poster: match.coverUrl,
        mediaType: match.isManga ? ItemType.manga : ItemType.anime,
        serviceType: ServicesType.mal,
      );
      if (match.isManga) {
        navigate(() => MangaDetailsPage(media: media, tag: 'img_mal_${media.id}'));
      } else {
        navigate(() => AnimeDetailsPage(media: media, tag: 'img_mal_${media.id}'));
      }
      return;
    }

    if (match.canonicalUrl != null && match.canonicalUrl!.isNotEmpty) {
      navigate(() => PrivacyBrowserPage(initialUrl: match.canonicalUrl));
    }
  }

  Future<void> _showSauceNaoKeyDialog() async {
    final keyCtrl = TextEditingController(text: _sauceNaoApiKey);
    final colors = context.colors;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const AnymeXText(
          'SauceNAO API Key (Optional)',
          size: 16,
          variant: TextVariant.bold,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnymeXText(
              'Optional: add a free SauceNAO API key to display MangaDex, Pixiv, MAL, and doujinshi matches directly in-app. Without a key, SauceNAO still works via the built-in browser.',
              size: 12.5,
              color: colors.onSurface.opaque(0.75),
              maxLines: 6,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: keyCtrl,
              decoration: InputDecoration(
                hintText: 'Paste SauceNAO API key',
                isDense: true,
                filled: true,
                fillColor: colors.surfaceContainerHighest.opaque(0.35),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              General.sauceNaoApiKey.set('');
              Navigator.of(dialogContext).pop();
              if (mounted) setState(() => _sauceNaoResults = const []);
              snackBar('SauceNAO API key cleared');
            },
            child: const AnymeXText('Clear'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const AnymeXText('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final next = keyCtrl.text.trim();
              General.sauceNaoApiKey.set(next);
              Navigator.of(dialogContext).pop();
              if (mounted) {
                setState(() {});
                if (next.isNotEmpty && _hasImage) {
                  unawaited(_runSauceNaoApiSearch());
                }
              }
              snackBar(next.isEmpty
                  ? 'SauceNAO API key cleared'
                  : 'SauceNAO API key saved');
            },
            child: const AnymeXText('Save'),
          ),
        ],
      ),
    );
    keyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isWide = MediaQuery.sizeOf(context).width >= 860;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true): () {
          final focused = FocusManager.instance.primaryFocus;
          if (focused?.context?.widget is EditableText) return;
          unawaited(_pasteFromClipboard());
        },
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): () {
          final focused = FocusManager.instance.primaryFocus;
          if (focused?.context?.widget is EditableText) return;
          unawaited(_pasteFromClipboard());
        },
      },
      child: Focus(
        focusNode: _shortcutFocusNode,
        autofocus: true,
        child: AnymeXScaffold(
          body: Column(
            children: [
              _buildAppBar(colors),
              Expanded(
                child: isWide
                    ? _buildDesktopLayout(colors)
                    : _buildCompactLayout(colors),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppBar(ColorScheme colors) {
    final topPad = MediaQuery.paddingOf(context).top;
    final effectiveTop = topPad > 0 ? topPad + 8 : 42.0;

    return Container(
      padding: EdgeInsets.fromLTRB(16, effectiveTop, 16, 12),
      decoration: BoxDecoration(
        color: colors.surface.opaque(0.55),
        border: Border(
          bottom: BorderSide(color: colors.outline.opaque(0.18)),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.arrow_back_ios_new_rounded,
                size: 18, color: colors.onSurface),
            style: IconButton.styleFrom(
              backgroundColor: colors.surfaceContainerHighest.opaque(0.35),
              padding: const EdgeInsets.all(10),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const AnymeXText(
                  'Image Search',
                  size: 19,
                  variant: TextVariant.bold,
                ),
                AnymeXText(
                  'Reverse-search obscure manga, covers & anime scenes',
                  size: 12,
                  color: colors.onSurface.opaque(0.65),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildModeSwitch(colors),
          const SizedBox(width: 6),
          IconButton(
            tooltip: _sauceNaoApiKey.isEmpty
                ? 'Configure optional SauceNAO API key'
                : 'SauceNAO API key configured',
            onPressed: _showSauceNaoKeyDialog,
            icon: Icon(
              Icons.key_rounded,
              size: 18,
              color: _sauceNaoApiKey.isNotEmpty
                  ? colors.primary
                  : colors.onSurface.opaque(0.65),
            ),
            style: IconButton.styleFrom(
              backgroundColor: colors.surfaceContainerHighest.opaque(0.3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModeSwitch(ColorScheme colors) {
    Widget chip(_ImageSearchMode value, IconData icon, String label) {
      final selected = _mode == value;
      return InkWell(
        onTap: () {
          if (_mode == value) return;
          setState(() => _mode = value);
          if (value == _ImageSearchMode.animeScene &&
              _hasImage &&
              _traceMoeResults.isEmpty) {
            unawaited(_runTraceMoeSearch());
          }
          if (_lookupController.text.trim().isNotEmpty) {
            unawaited(_runSeriesLookup(_lookupController.text.trim()));
          }
        },
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? colors.primary.opaque(0.18) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? colors.primary.opaque(0.45) : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected
                    ? colors.primary
                    : colors.onSurface.opaque(0.65),
              ),
              const SizedBox(width: 5),
              AnymeXText(
                label,
                size: 12,
                variant: selected ? TextVariant.bold : TextVariant.semiBold,
                color: selected
                    ? colors.primary
                    : colors.onSurface.opaque(0.7),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.opaque(0.3),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outline.opaque(0.15)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          chip(_ImageSearchMode.mangaCover, Icons.menu_book_rounded,
              'Manga / Cover'),
          chip(_ImageSearchMode.animeScene, Icons.movie_creation_outlined,
              'Anime Scene'),
        ],
      ),
    );
  }

  Widget _buildDesktopLayout(ColorScheme colors) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 410,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 32),
            child: _buildImageAndEnginesColumn(colors),
          ),
        ),
        VerticalDivider(
          width: 1,
          color: colors.outline.opaque(0.14),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 32),
            child: _buildResultsAndLookupColumn(colors),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactLayout(ColorScheme colors) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildImageAndEnginesColumn(colors),
          const SizedBox(height: 24),
          Divider(color: colors.outline.opaque(0.16)),
          const SizedBox(height: 16),
          _buildResultsAndLookupColumn(colors),
        ],
      ),
    );
  }

  Widget _buildImageAndEnginesColumn(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildImageSourceArea(colors),
        const SizedBox(height: 12),
        _buildInputToolbar(colors),
        if (_showUrlInput) ...[
          const SizedBox(height: 10),
          _buildUrlInputRow(colors),
        ],
        const SizedBox(height: 18),
        _buildReverseEnginesCard(colors),
        const SizedBox(height: 14),
        _buildInAppScanActions(colors),
      ],
    );
  }

  Widget _buildImageSourceArea(ColorScheme colors) {
    if (_isLoadingImage) {
      return Container(
        width: double.infinity,
        height: 230,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.opaque(0.22),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.outline.opaque(0.18)),
        ),
        child: const Center(
          child: SizedBox(
            width: 38,
            height: 38,
            child: ExpressiveLoadingIndicator(),
          ),
        ),
      );
    }

    if (!_hasImage) {
      return InkWell(
        onTap: _pickImageFile,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: double.infinity,
          height: 230,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.opaque(0.22),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: colors.outline.opaque(0.24),
              width: 1.5,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  Icons.add_photo_alternate_rounded,
                  size: 30,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 14),
              const AnymeXText(
                'Pick cover, manga page, or screenshot',
                size: 15,
                variant: TextVariant.bold,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              AnymeXText(
                NativeImageSearchBridge.isSupported
                    ? 'Click to browse files, paste with ⌘V, or enter an image URL'
                    : 'Click to browse files or enter an image URL',
                size: 12,
                color: colors.onSurface.opaque(0.6),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.opaque(0.2),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.outline.opaque(0.2)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: Stack(
          children: [
            SizedBox(
              width: double.infinity,
              height: 250,
              child: _imageBytes != null && _imageBytes!.isNotEmpty
                  ? Image.memory(
                      _imageBytes!,
                      fit: BoxFit.contain,
                      width: double.infinity,
                      height: 250,
                    )
                  : AnymeXImage(
                      imageUrl: _imageUrl ?? '',
                      fit: BoxFit.contain,
                      width: double.infinity,
                      height: 250,
                      radius: 0,
                    ),
            ),
            Positioned(
              top: 10,
              right: 10,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _overlayIconButton(
                    icon: Icons.copy_rounded,
                    tooltip: 'Copy image',
                    onTap: _copyImageToClipboard,
                  ),
                  const SizedBox(width: 6),
                  _overlayIconButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Clear image',
                    onTap: _clearImage,
                  ),
                ],
              ),
            ),
            if (widget.seriesTitle != null &&
                widget.seriesTitle!.trim().isNotEmpty)
              Positioned(
                left: 10,
                bottom: 10,
                right: 10,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.black.opaque(0.68),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: AnymeXText(
                      widget.seriesTitle!.trim(),
                      size: 11.5,
                      variant: TextVariant.semiBold,
                      color: Colors.white,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _overlayIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.opaque(0.62),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 17, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _buildInputToolbar(ColorScheme colors) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.tonalIcon(
          onPressed: _pickImageFile,
          icon: const Icon(Icons.folder_open_rounded, size: 16),
          label: const AnymeXText('Choose File', size: 12.5),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            visualDensity: VisualDensity.compact,
          ),
        ),
        FilledButton.tonalIcon(
          onPressed: _pasteFromClipboard,
          icon: const Icon(Icons.content_paste_rounded, size: 16),
          label: AnymeXText(
            NativeImageSearchBridge.isSupported ? 'Paste (⌘V)' : 'Paste',
            size: 12.5,
          ),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            visualDensity: VisualDensity.compact,
          ),
        ),
        OutlinedButton.icon(
          onPressed: () => setState(() => _showUrlInput = !_showUrlInput),
          icon: const Icon(Icons.link_rounded, size: 16),
          label: const AnymeXText('Image URL', size: 12.5),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ],
    );
  }

  Widget _buildUrlInputRow(ColorScheme colors) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _urlController,
            textInputAction: TextInputAction.go,
            onSubmitted: _loadImageFromUrl,
            decoration: InputDecoration(
              hintText: 'https://... image URL',
              isDense: true,
              filled: true,
              fillColor: colors.surfaceContainerHighest.opaque(0.32),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: () => _loadImageFromUrl(_urlController.text),
          child: const AnymeXText('Load', size: 12.5),
        ),
      ],
    );
  }

  Widget _buildReverseEnginesCard(ColorScheme colors) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainer.opaque(0.4),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outline.opaque(0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.image_search_rounded, size: 17, color: colors.primary),
              const SizedBox(width: 7),
              const Expanded(
                child: AnymeXText(
                  'Reverse Image Engines',
                  size: 14,
                  variant: TextVariant.bold,
                ),
              ),
              InkWell(
                onTap: () =>
                    setState(() => _openInBuiltInBrowser = !_openInBuiltInBrowser),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest.opaque(0.45),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _openInBuiltInBrowser
                            ? Icons.public_rounded
                            : Icons.open_in_new_rounded,
                        size: 13,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 4),
                      AnymeXText(
                        _openInBuiltInBrowser ? 'In-App Browser' : 'External',
                        size: 11,
                        variant: TextVariant.semiBold,
                        color: colors.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          AnymeXText(
            'Best for obscure manga, JP raws, alternate covers & one-shots.',
            size: 11.5,
            color: colors.onSurface.opaque(0.6),
          ),
          if (ImageSearchService.isPublicHttpUrl(_imageUrl) &&
              _imageBytes != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                FilterChip(
                  label: AnymeXText(
                    _preferDirectUpload
                        ? 'Upload image bytes directly'
                        : 'Send image URL (tap to switch to file upload)',
                    size: 11,
                  ),
                  selected: _preferDirectUpload,
                  onSelected: (v) => setState(() => _preferDirectUpload = v),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ReverseImageEngine.values
                .map((engine) => _buildEngineTile(colors, engine))
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildEngineTile(ColorScheme colors, ReverseImageEngine engine) {
    final (IconData icon, Color accent) = switch (engine) {
      ReverseImageEngine.googleLens => (
          Icons.center_focus_strong_rounded,
          const Color(0xFF4285F4),
        ),
      ReverseImageEngine.yandex => (
          Icons.travel_explore_rounded,
          const Color(0xFFFC3F1D),
        ),
      ReverseImageEngine.sauceNao => (
          Icons.auto_awesome_rounded,
          const Color(0xFFE6A23C),
        ),
      ReverseImageEngine.ascii2d => (
          Icons.palette_rounded,
          const Color(0xFF26A69A),
        ),
      ReverseImageEngine.bingVisual => (
          Icons.saved_search_rounded,
          const Color(0xFF00A4EF),
        ),
      ReverseImageEngine.iqdb => (
          Icons.grid_view_rounded,
          const Color(0xFF9C6ADE),
        ),
    };

    return Tooltip(
      message: engine.bestFor,
      child: Opacity(
        opacity: _hasImage ? 1.0 : 0.45,
        child: Material(
          color: accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: _hasImage ? () => _launchReverseEngine(engine) : null,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 116,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: accent.withValues(alpha: 0.3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: AnymeXText(
                      engine.label,
                      size: 12,
                      variant: TextVariant.bold,
                      color: colors.onSurface,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInAppScanActions(ColorScheme colors) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (NativeImageSearchBridge.isSupported)
          FilledButton.tonalIcon(
            onPressed: (_hasImage && !_isRunningOcr && _imageBytes != null)
                ? _runOcrScan
                : null,
            icon: _isRunningOcr
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.document_scanner_rounded, size: 16),
            label: const AnymeXText('Read Title Text (OCR)', size: 12.5),
          ),
        FilledButton.icon(
          onPressed: (_hasImage && !_isScanning) ? _runTraceMoeSearch : null,
          icon: _isScanning
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Iconsax.search_normal, size: 15),
          label: const AnymeXText('Scan Anime (trace.moe)', size: 12.5),
        ),
        if (_sauceNaoApiKey.isNotEmpty)
          FilledButton.tonalIcon(
            onPressed: _hasImage ? _runSauceNaoApiSearch : null,
            icon: const Icon(Icons.auto_awesome_rounded, size: 15),
            label: const AnymeXText('Scan SauceNAO API', size: 12.5),
          ),
      ],
    );
  }

  Widget _buildResultsAndLookupColumn(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_ocrCandidates.isNotEmpty || _isRunningOcr) ...[
          _buildOcrSection(colors),
          const SizedBox(height: 18),
        ],
        if (_traceMoeResults.isNotEmpty || _isScanning || _scanError != null) ...[
          _buildTraceMoeSection(colors),
          const SizedBox(height: 18),
        ],
        if (_sauceNaoResults.isNotEmpty || _sauceNaoError != null) ...[
          _buildSauceNaoSection(colors),
          const SizedBox(height: 18),
        ],
        _buildSeriesLookupSection(colors),
      ],
    );
  }

  Widget _buildOcrSection(ColorScheme colors) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainer.opaque(0.38),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outline.opaque(0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.translate_rounded, size: 16, color: colors.primary),
              const SizedBox(width: 7),
              const AnymeXText(
                'Detected Text on Image',
                size: 13.5,
                variant: TextVariant.bold,
              ),
              const Spacer(),
              if (_isRunningOcr)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 6),
          AnymeXText(
            'Tap any detected title/author to look it up on MangaBaka, AniList & MAL, or search extensions directly.',
            size: 11.5,
            color: colors.onSurface.opaque(0.6),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _ocrCandidates.map((text) {
              return InputChip(
                label: AnymeXText(text, size: 12, variant: TextVariant.semiBold),
                onPressed: () {
                  _lookupController.text = text;
                  unawaited(_runSeriesLookup(text));
                },
                deleteIcon: Tooltip(
                  message: widget.onTitleSelected != null
                      ? 'Use title'
                      : 'Search all extensions',
                  child: Icon(
                    widget.onTitleSelected != null
                        ? Icons.check_circle_outline_rounded
                        : Icons.extension_rounded,
                    size: 16,
                  ),
                ),
                onDeleted: () => _useOrSearchTitle(
                  text,
                  forceExtensions: widget.onTitleSelected == null,
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildTraceMoeSection(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.movie_filter_rounded, size: 17, color: colors.primary),
            const SizedBox(width: 7),
            AnymeXText(
              'Anime Scene Matches (${_traceMoeResults.length})',
              size: 15,
              variant: TextVariant.bold,
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_isScanning)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colors.surfaceContainer.opaque(0.35),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: ExpressiveLoadingIndicator(),
                ),
                const SizedBox(width: 12),
                AnymeXText(
                  context.l10n.searchingDatabase,
                  size: 13.5,
                  variant: TextVariant.semiBold,
                ),
              ],
            ),
          )
        else if (_scanError != null && _traceMoeResults.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.errorContainer.opaque(0.14),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.error.opaque(0.28)),
            ),
            child: AnymeXText(
              _scanError!,
              size: 12.5,
              color: colors.onSurface.opaque(0.82),
              maxLines: 4,
            ),
          )
        else
          Column(
            children: _traceMoeResults
                .map((r) => _buildTraceMoeCard(colors, r))
                .toList(),
          ),
      ],
    );
  }

  Widget _buildTraceMoeCard(ColorScheme colors, SauceResult r) {
    final pct = (r.similarity * 100).toStringAsFixed(1);
    final isStrong = r.similarity >= 0.85;
    final subParts = <String>[
      if (r.episode != null) 'Ep ${r.episode}',
      if (r.formattedTimestamp != null) r.formattedTimestamp!,
      '$pct% match',
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceContainer.opaque(0.4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isStrong
              ? colors.primary.opaque(0.35)
              : colors.outline.opaque(0.15),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 108,
              height: 64,
              child: r.previewImage.isNotEmpty
                  ? AnymeXImage(
                      imageUrl: r.previewImage,
                      fit: BoxFit.cover,
                      radius: 0,
                    )
                  : Container(
                      color: colors.surfaceContainerHighest,
                      child: const Icon(Icons.movie_outlined),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnymeXText(
                  r.displayTitle,
                  size: 13.5,
                  variant: TextVariant.bold,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (r.nativeTitle != null &&
                    r.nativeTitle!.isNotEmpty &&
                    r.nativeTitle != r.displayTitle)
                  AnymeXText(
                    r.nativeTitle!,
                    size: 11.5,
                    color: colors.onSurface.opaque(0.6),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 4),
                AnymeXText(
                  subParts.join(' · '),
                  size: 11.5,
                  variant: TextVariant.semiBold,
                  color: isStrong
                      ? colors.primary
                      : colors.onSurface.opaque(0.65),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (r.anilistId.isNotEmpty)
                      FilledButton.tonal(
                        onPressed: () {
                          navigate(
                            () => AnimeDetailsPage(
                              media: Media(
                                id: r.anilistId,
                                idMal: r.malId ?? '0',
                                title: r.displayTitle,
                                serviceType: ServicesType.anilist,
                              ),
                              tag: 'trace_${r.anilistId}',
                            ),
                          );
                        },
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const AnymeXText('Open Anime', size: 11.5),
                      ),
                    if (widget.onTitleSelected != null)
                      FilledButton(
                        onPressed: () => _useOrSearchTitle(r.displayTitle),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const AnymeXText('Use Title', size: 11.5),
                      ),
                    OutlinedButton(
                      onPressed: () => _useOrSearchTitle(
                        r.displayTitle,
                        forceExtensions: true,
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      child: const AnymeXText('Extensions', size: 11.5),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSauceNaoSection(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome_rounded, size: 17, color: colors.primary),
            const SizedBox(width: 7),
            AnymeXText(
              'SauceNAO Matches (${_sauceNaoResults.length})',
              size: 15,
              variant: TextVariant.bold,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_sauceNaoError != null)
          AnymeXText(
            _sauceNaoError!,
            size: 12,
            color: colors.error,
          ),
        for (final m in _sauceNaoResults)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceContainer.opaque(0.38),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.outline.opaque(0.15)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (m.thumbnail.isNotEmpty)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: AnymeXImage(
                      imageUrl: m.thumbnail,
                      width: 56,
                      height: 74,
                      fit: BoxFit.cover,
                      radius: 0,
                    ),
                  ),
                if (m.thumbnail.isNotEmpty) const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnymeXText(
                        m.title,
                        size: 13.5,
                        variant: TextVariant.bold,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      AnymeXText(
                        [
                          '${m.similarity.toStringAsFixed(1)}%',
                          if (m.author != null) m.author!,
                          m.indexName,
                        ].join(' · '),
                        size: 11.5,
                        color: colors.onSurface.opaque(0.65),
                        maxLines: 2,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          FilledButton.tonal(
                            onPressed: () {
                              _lookupController.text = m.title;
                              unawaited(_runSeriesLookup(m.title));
                            },
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            child: const AnymeXText('Lookup Series', size: 11.5),
                          ),
                          OutlinedButton(
                            onPressed: () => _useOrSearchTitle(
                              m.title,
                              forceExtensions: true,
                            ),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            child: const AnymeXText('Extensions', size: 11.5),
                          ),
                          if (m.primaryUrl != null)
                            OutlinedButton(
                              onPressed: () => navigate(
                                () => PrivacyBrowserPage(
                                  initialUrl: m.primaryUrl,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                              child: const AnymeXText('Open Source', size: 11.5),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildSeriesLookupSection(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.manage_search_rounded, size: 18, color: colors.primary),
            const SizedBox(width: 7),
            const Expanded(
              child: AnymeXText(
                'Find Series Across Databases & Extensions',
                size: 15,
                variant: TextVariant.bold,
              ),
            ),
            FilterChip(
              label: const AnymeXText('18+',
                  size: 11, variant: TextVariant.bold),
              selected: _includeAdult,
              onSelected: (v) {
                setState(() => _includeAdult = v);
                if (_lookupController.text.trim().isNotEmpty) {
                  unawaited(_runSeriesLookup(_lookupController.text.trim()));
                }
              },
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ],
        ),
        const SizedBox(height: 6),
        AnymeXText(
          'Found a title via Google Lens, Yandex, or OCR? Search MangaBaka, AniList & MAL to grab alt/JP titles and jump straight to extensions.',
          size: 12,
          color: colors.onSurface.opaque(0.62),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _lookupController,
                textInputAction: TextInputAction.search,
                onSubmitted: _runSeriesLookup,
                decoration: InputDecoration(
                  hintText: 'Title, romaji, Japanese/Korean name, or author...',
                  prefixIcon: Icon(Icons.search_rounded,
                      size: 19, color: colors.onSurface.opaque(0.55)),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_lookupController.text.isNotEmpty)
                        IconButton(
                          tooltip: 'Clear',
                          icon: const Icon(Icons.close_rounded, size: 17),
                          onPressed: () {
                            _lookupController.clear();
                            setState(() => _seriesMatches = const []);
                          },
                        ),
                      IconButton(
                        tooltip: 'Search all extensions directly',
                        icon: Icon(Icons.extension_rounded,
                            size: 18, color: colors.primary),
                        onPressed: () {
                          final q = _lookupController.text.trim();
                          if (q.isNotEmpty) {
                            _useOrSearchTitle(q, forceExtensions: true);
                          }
                        },
                      ),
                    ],
                  ),
                  isDense: true,
                  filled: true,
                  fillColor: colors.surfaceContainerHighest.opaque(0.32),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => _runSeriesLookup(_lookupController.text),
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const AnymeXText('Search', size: 12.5),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (_isLookingUpSeries)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: SizedBox(
                width: 32,
                height: 32,
                child: ExpressiveLoadingIndicator(),
              ),
            ),
          )
        else if (_seriesMatches.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
            decoration: BoxDecoration(
              color: colors.surfaceContainer.opaque(0.25),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.outline.opaque(0.12)),
            ),
            child: Column(
              children: [
                Icon(Icons.auto_stories_rounded,
                    size: 28, color: colors.onSurface.opaque(0.38)),
                const SizedBox(height: 10),
                AnymeXText(
                  _lookupController.text.trim().isEmpty
                      ? 'Use Reverse Image Engines on the left or search a title above'
                      : 'No database matches for "${_lookupController.text.trim()}"',
                  size: 13,
                  color: colors.onSurface.opaque(0.65),
                  textAlign: TextAlign.center,
                ),
                if (_lookupController.text.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: () => _useOrSearchTitle(
                      _lookupController.text.trim(),
                      forceExtensions: true,
                    ),
                    icon: const Icon(Icons.extension_rounded, size: 16),
                    label: AnymeXText(
                      'Search "${_lookupController.text.trim()}" in All Extensions',
                      size: 12,
                    ),
                  ),
                ],
              ],
            ),
          )
        else
          Column(
            children: _seriesMatches
                .map((m) => _buildSeriesMatchCard(colors, m))
                .toList(),
          ),
      ],
    );
  }

  Widget _buildSeriesMatchCard(ColorScheme colors, SeriesLookupMatch m) {
    final badgeColor = switch (m.provider) {
      'MangaBaka' => const Color(0xFFE91E63),
      'AniList' => const Color(0xFF02A9FF),
      'MAL' => const Color(0xFF2E51A2),
      _ => colors.primary,
    };

    final metaParts = <String>[
      if (m.format != null && m.format!.isNotEmpty) m.format!,
      if (m.status != null && m.status!.isNotEmpty) m.status!,
      if (m.year != null) '${m.year}',
      if (m.authors.isNotEmpty) m.authors.first,
    ];

    final altChips = m.searchableTitles.take(4).toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceContainer.opaque(0.38),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outline.opaque(0.16)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: m.coverUrl.isNotEmpty
                ? AnymeXImage(
                    imageUrl: m.coverUrl,
                    width: 62,
                    height: 88,
                    fit: BoxFit.cover,
                    radius: 0,
                  )
                : Container(
                    width: 62,
                    height: 88,
                    color: colors.surfaceContainerHighest.opaque(0.5),
                    child: Icon(
                      m.isManga
                          ? Icons.menu_book_rounded
                          : Icons.movie_outlined,
                      size: 22,
                      color: colors.onSurface.opaque(0.4),
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: badgeColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: AnymeXText(
                        m.provider,
                        size: 10,
                        variant: TextVariant.bold,
                        color: badgeColor,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (metaParts.isNotEmpty)
                      Expanded(
                        child: AnymeXText(
                          metaParts.join(' · '),
                          size: 11,
                          color: colors.onSurface.opaque(0.6),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                AnymeXText(
                  m.title,
                  size: 14,
                  variant: TextVariant.bold,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (altChips.length > 1) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: altChips.skip(1).map((alt) {
                      return InkWell(
                        onTap: () => _useOrSearchTitle(
                          alt,
                          forceExtensions: widget.onTitleSelected == null,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHighest.opaque(0.45),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: AnymeXText(
                            alt,
                            size: 10.5,
                            color: colors.onSurface.opaque(0.75),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (widget.onTitleSelected != null)
                      FilledButton(
                        onPressed: () => _useOrSearchTitle(m.title),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const AnymeXText('Use Title', size: 11.5),
                      ),
                    FilledButton.tonal(
                      onPressed: () => _useOrSearchTitle(
                        m.title,
                        forceExtensions: true,
                      ),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      child: const AnymeXText('Search Extensions', size: 11.5),
                    ),
                    if (m.anilistId != null || m.malId != null)
                      OutlinedButton(
                        onPressed: () => _openSeriesDetails(m),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const AnymeXText('Open Details', size: 11.5),
                      ),
                    if (m.canonicalUrl != null && m.canonicalUrl!.isNotEmpty)
                      OutlinedButton(
                        onPressed: () => navigate(
                          () => PrivacyBrowserPage(initialUrl: m.canonicalUrl),
                        ),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: AnymeXText(m.provider, size: 11.5),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
