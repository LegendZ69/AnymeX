import 'package:anymex/services/browser/web_translator_service.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TranslateWebSheet extends StatefulWidget {
  const TranslateWebSheet({
    super.key,
    required this.currentHost,
    required this.targetLangCode,
    required this.bilingual,
    required this.translateEnabled,
    required this.autoTranslateHost,
    required this.isTranslated,
    required this.isTranslating,
    required this.detectedSourceLang,
    required this.translatedCount,
    required this.totalCount,
    required this.pureOledBlack,
    this.initialSelectedText = '',
    required this.onTranslatePage,
    required this.onRestoreOriginal,
    required this.onToggleBilingual,
    required this.onToggleAutoTranslateHost,
  });

  final String currentHost;
  final String targetLangCode;
  final bool bilingual;
  final bool translateEnabled;
  final bool autoTranslateHost;
  final bool isTranslated;
  final bool isTranslating;
  final String? detectedSourceLang;
  final int translatedCount;
  final int totalCount;
  final bool pureOledBlack;
  final String initialSelectedText;

  final Future<void> Function(String targetLangCode) onTranslatePage;
  final Future<void> Function() onRestoreOriginal;
  final Future<void> Function(bool bilingual) onToggleBilingual;
  final Future<void> Function(bool enabled) onToggleAutoTranslateHost;

  @override
  State<TranslateWebSheet> createState() => _TranslateWebSheetState();
}

class _TranslateWebSheetState extends State<TranslateWebSheet> {
  late String _targetLang = widget.targetLangCode;
  late bool _bilingual = widget.bilingual;
  late bool _autoTranslate = widget.autoTranslateHost;
  late final TextEditingController _quickTextCtrl =
      TextEditingController(text: widget.initialSelectedText);

  bool _translatingSnippet = false;
  String _snippetResult = '';
  String? _snippetDetectedLang;
  String? _snippetError;

  @override
  void initState() {
    super.initState();
    if (widget.initialSelectedText.trim().isNotEmpty) {
      _translateSnippet();
    }
  }

  @override
  void dispose() {
    _quickTextCtrl.dispose();
    super.dispose();
  }

  Future<void> _translateSnippet() async {
    final text = _quickTextCtrl.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _translatingSnippet = true;
      _snippetError = null;
    });
    final res = await WebTranslatorService.instance.translateText(
      text,
      targetLang: _targetLang,
    );
    if (!mounted) return;
    setState(() {
      _translatingSnippet = false;
      _snippetResult = res.translated;
      _snippetDetectedLang = res.detectedLang;
      _snippetError = res.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final oled = widget.pureOledBlack;
    final bg = oled ? Colors.black : cs.surface;
    final cardBg =
        oled ? const Color(0xFF0A0A0D) : cs.surfaceContainerHighest.withValues(alpha: 0.45);
    final borderColor = oled
        ? Colors.white.withValues(alpha: 0.14)
        : cs.outlineVariant.withValues(alpha: 0.35);
    final fg = oled ? Colors.white : cs.onSurface;
    final subFg = oled ? Colors.white70 : cs.onSurfaceVariant;
    final targetLangObj = WebTranslateLanguage.fromCode(_targetLang);

    return SafeArea(
      child: Container(
        constraints: const BoxConstraints(maxHeight: 640),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: oled
              ? Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.16)))
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.translate_rounded,
                      size: 18,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Translate Web',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: fg,
                          ),
                        ),
                        Text(
                          widget.translateEnabled
                              ? 'ON across pages until turned off · ${WebTranslateLanguage.displayNameForCode(widget.detectedSourceLang)} → ${targetLangObj.name}'
                              : (widget.isTranslated
                                  ? '${WebTranslateLanguage.displayNameForCode(widget.detectedSourceLang)} → ${targetLangObj.name}'
                                  : 'Privacy-safe in-page translation (zero cookies leaked)'),
                          style: TextStyle(fontSize: 11.5, color: subFg),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: fg),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: borderColor),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.all(16),
                children: [
                  // Action buttons
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () async {
                            Navigator.of(context).pop();
                            await widget.onTranslatePage(_targetLang);
                          },
                          icon: const Icon(Icons.g_translate_rounded, size: 18),
                          label: Text(
                            widget.translateEnabled || widget.isTranslated
                                ? 'Re-translate to ${targetLangObj.name}'
                                : 'Translate to ${targetLangObj.name} (Keep On)',
                          ),
                        ),
                      ),
                      if (widget.translateEnabled ||
                          widget.isTranslated ||
                          widget.isTranslating) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () async {
                            Navigator.of(context).pop();
                            await widget.onRestoreOriginal();
                          },
                          icon: const Icon(Icons.power_settings_new_rounded, size: 16),
                          label: const Text('Turn Off'),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Target language picker chips
                  Text(
                    'TARGET LANGUAGE',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: subFg,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final lang in WebTranslateLanguage.supported)
                        ChoiceChip(
                          selected: _targetLang == lang.code,
                          backgroundColor: cardBg,
                          selectedColor: cs.primary.withValues(alpha: 0.22),
                          side: BorderSide(
                            color: _targetLang == lang.code
                                ? cs.primary
                                : borderColor,
                          ),
                          labelStyle: TextStyle(
                            fontSize: 12,
                            color: _targetLang == lang.code ? cs.primary : fg,
                            fontWeight: _targetLang == lang.code
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                          label: Text(
                            lang.name == lang.nativeName
                                ? lang.name
                                : '${lang.name} (${lang.nativeName})',
                          ),
                          onSelected: (_) {
                            setState(() => _targetLang = lang.code);
                            if (_quickTextCtrl.text.trim().isNotEmpty) {
                              _translateSnippet();
                            }
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Options container
                  Container(
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: borderColor),
                    ),
                    child: Column(
                      children: [
                        SwitchListTile(
                          dense: true,
                          value: _bilingual,
                          title: Text(
                            'Bilingual Mode (Original + Translation)',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                          subtitle: Text(
                            'Keep original text visible alongside the translation',
                            style: TextStyle(fontSize: 11.5, color: subFg),
                          ),
                          onChanged: (v) async {
                            setState(() => _bilingual = v);
                            await widget.onToggleBilingual(v);
                          },
                        ),
                        if (widget.currentHost.isNotEmpty) ...[
                          Divider(height: 1, color: borderColor),
                          SwitchListTile(
                            dense: true,
                            value: _autoTranslate,
                            title: Text(
                              'Always translate ${widget.currentHost}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: fg,
                              ),
                            ),
                            subtitle: Text(
                              'Automatically translate pages loaded on this host',
                              style: TextStyle(fontSize: 11.5, color: subFg),
                            ),
                            onChanged: (v) async {
                              setState(() => _autoTranslate = v);
                              await widget.onToggleAutoTranslateHost(v);
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Quick / Selected Text Translator
                  Text(
                    'TRANSLATE SELECTION OR TEXT',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: subFg,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: borderColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _quickTextCtrl,
                          maxLines: 3,
                          minLines: 2,
                          style: TextStyle(fontSize: 13, color: fg),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText:
                                'Highlight text on the page or paste/type here to translate...',
                            hintStyle: TextStyle(fontSize: 12.5, color: subFg),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (_snippetDetectedLang != null)
                              Expanded(
                                child: Text(
                                  'Detected: ${WebTranslateLanguage.displayNameForCode(_snippetDetectedLang)}',
                                  style: TextStyle(fontSize: 11, color: subFg),
                                ),
                              ),
                            FilledButton.tonalIcon(
                              onPressed:
                                  _translatingSnippet ? null : _translateSnippet,
                              icon: _translatingSnippet
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.translate_rounded, size: 16),
                              label: const Text('Translate Text'),
                            ),
                          ],
                        ),
                        if (_snippetError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _snippetError!,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.redAccent,
                            ),
                          ),
                        ],
                        if (_snippetResult.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Divider(height: 1, color: borderColor),
                          const SizedBox(height: 10),
                          SelectableText(
                            _snippetResult,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.4,
                              color: fg,
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: _snippetResult),
                                );
                                snackBar('Copied translation to clipboard.');
                              },
                              icon: const Icon(Icons.copy_rounded, size: 15),
                              label: const Text('Copy'),
                            ),
                          ),
                        ],
                      ],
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
}
