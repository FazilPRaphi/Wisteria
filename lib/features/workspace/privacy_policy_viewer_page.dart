import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdfrx/pdfrx.dart';

import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_tooltip.dart';

/// Dedicated offline in-app viewer for Wisteria's bundled Privacy Policy PDF.
///
/// Uses the existing `pdfrx` dependency to render the local asset completely
/// offline without requiring network access or an external browser.
class PrivacyPolicyViewerPage extends StatefulWidget {
  static const String defaultAssetPath =
      'assets/policy/Wisteria_Privacy_Policy.pdf';

  final String assetPath;

  const PrivacyPolicyViewerPage({
    super.key,
    this.assetPath = defaultAssetPath,
  });

  @override
  State<PrivacyPolicyViewerPage> createState() =>
      _PrivacyPolicyViewerPageState();
}

class _PrivacyPolicyViewerPageState extends State<PrivacyPolicyViewerPage> {
  final PdfViewerController _pdfController = PdfViewerController();

  bool _isCheckingAsset = true;
  bool _assetAvailable = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _pdfController.addListener(_onControllerChanged);
    _checkAsset();
  }

  @override
  void dispose() {
    _pdfController.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _checkAsset() async {
    try {
      final data = await rootBundle.load(widget.assetPath);
      if (!mounted) return;
      if (data.lengthInBytes == 0) {
        setState(() {
          _assetAvailable = false;
          _loadError = 'The bundled Privacy Policy document is empty.';
          _isCheckingAsset = false;
        });
        return;
      }
      setState(() {
        _assetAvailable = true;
        _loadError = null;
        _isCheckingAsset = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _assetAvailable = false;
        _loadError =
            'The Privacy Policy document could not be loaded from the bundled '
            'application assets.\n\nExpected location: ${widget.assetPath}';
        _isCheckingAsset = false;
      });
    }
  }

  int get _currentPage =>
      _pdfController.isReady ? (_pdfController.pageNumber ?? 1) : 1;

  int get _totalPages => _pdfController.isReady ? _pdfController.pageCount : 0;

  double get _fitScale => _pdfController.isReady
      ? (_pdfController.alternativeFitScale ?? _pdfController.coverScale)
      : 1.0;

  int get _relativePercent =>
      _pdfController.isReady && _fitScale > 0
          ? (_pdfController.currentZoom / _fitScale * 100).round()
          : 100;

  void _goToPage(int page) {
    if (!_pdfController.isReady || _pdfController.layout.pageLayouts.isEmpty) {
      return;
    }
    final target = page.clamp(1, _totalPages);
    final pageRect = _pdfController.layout.pageLayouts[target - 1];
    if ((_pdfController.currentZoom - _fitScale).abs() < 0.02) {
      _pdfController.setZoom(pageRect.center, _fitScale);
    } else {
      _pdfController.goToPage(pageNumber: target, anchor: PdfPageAnchor.all);
    }
  }

  void _fitToPage() {
    if (!_pdfController.isReady || _pdfController.layout.pageLayouts.isEmpty) {
      return;
    }
    final page = _currentPage.clamp(1, _pdfController.layout.pageLayouts.length);
    final pageRect = _pdfController.layout.pageLayouts[page - 1];
    _pdfController.setZoom(pageRect.center, _fitScale);
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final isDark = colors.brightness == Brightness.dark;
    final canvasColor =
        isDark ? const Color(0xFF1F1F1F) : const Color(0xFFE5EAEE);

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(colors),
            Expanded(child: _buildBody(colors, canvasColor)),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(WisteriaColorPalette colors) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showControls = _assetAvailable && !_isCheckingAsset;
          final compact = constraints.maxWidth < 760;

          final titleBlock = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              WisteriaBackButton(
                label: compact ? 'Settings' : 'Back to Settings',
                onTap: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Privacy Policy',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                        letterSpacing: -0.1,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.picture_as_pdf_outlined,
                          size: 12,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Bundled Offline Document',
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.textMuted,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );

          if (!showControls) {
            return Align(alignment: Alignment.centerLeft, child: titleBlock);
          }

          final controls = _buildControls(colors);
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                titleBlock,
                const SizedBox(height: 10),
                Divider(height: 1, color: colors.borderSubtle),
                const SizedBox(height: 6),
                Center(child: controls),
              ],
            );
          }

          return Row(
            children: [
              Expanded(child: titleBlock),
              const SizedBox(width: 12),
              controls,
            ],
          );
        },
      ),
    );
  }

  Widget _buildControls(WisteriaColorPalette colors) {
    final ready = _pdfController.isReady;
    final page = _currentPage;
    final total = _totalPages;

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 2,
      runSpacing: 4,
      children: [
        _ViewerIconButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Previous page',
          enabled: ready && page > 1,
          onTap: () => _goToPage(page - 1),
          colors: colors,
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: colors.surfaceLowest,
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Text(
            ready ? '$page / $total' : '— / —',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        _ViewerIconButton(
          icon: Icons.chevron_right_rounded,
          tooltip: 'Next page',
          enabled: ready && page < total,
          onTap: () => _goToPage(page + 1),
          colors: colors,
        ),
        Container(
          width: 1,
          height: 20,
          color: colors.border,
          margin: const EdgeInsets.symmetric(horizontal: 8),
        ),
        _ViewerIconButton(
          icon: Icons.remove_rounded,
          tooltip: 'Zoom out',
          enabled: ready && _relativePercent > 100,
          onTap: () => _pdfController.zoomDown(),
          colors: colors,
        ),
        SizedBox(
          width: 48,
          child: Text(
            '$_relativePercent%',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        _ViewerIconButton(
          icon: Icons.add_rounded,
          tooltip: 'Zoom in',
          enabled: ready,
          onTap: () => _pdfController.zoomUp(),
          colors: colors,
        ),
        _ViewerIconButton(
          icon: Icons.fit_screen_rounded,
          tooltip: 'Fit to page',
          enabled: ready,
          onTap: _fitToPage,
          colors: colors,
        ),
      ],
    );
  }

  Widget _buildBody(WisteriaColorPalette colors, Color canvasColor) {
    if (_isCheckingAsset) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: colors.primary),
            const SizedBox(height: 14),
            Text(
              'Loading Privacy Policy…',
              style: TextStyle(fontSize: 13, color: colors.textSecondary),
            ),
          ],
        ),
      );
    }

    if (!_assetAvailable) {
      return _buildErrorState(
        colors,
        title: 'Privacy Policy Unavailable',
        message:
            _loadError ??
            'The bundled Privacy Policy PDF could not be opened.',
      );
    }

    return ColoredBox(
      color: canvasColor,
      child: PdfViewer.asset(
        widget.assetPath,
        controller: _pdfController,
        params: PdfViewerParams(
          margin: 16,
          backgroundColor: canvasColor,
          pageAnchor: PdfPageAnchor.all,
          sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(
            useAlternativeFitScaleAsMinScale: true,
            calculateInitialZoom:
                (document, controller, fitZoom, coverZoom) => fitZoom,
          ),
          onViewerReady: (document, controller) {
            if (controller.layout.pageLayouts.isEmpty) return;
            final fitScale =
                controller.alternativeFitScale ?? controller.coverScale;
            controller.setZoom(
              controller.layout.pageLayouts.first.center,
              fitScale,
              duration: Duration.zero,
            );
          },
          loadingBannerBuilder: (context, bytesDownloaded, totalBytes) {
            final palette = WisteriaColors.of(context);
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: palette.primary),
                  const SizedBox(height: 14),
                  Text(
                    totalBytes != null
                        ? 'Loading Privacy Policy… ${(bytesDownloaded / totalBytes * 100).toStringAsFixed(0)}%'
                        : 'Loading Privacy Policy…',
                    style: TextStyle(
                      fontSize: 13,
                      color: palette.textSecondary,
                    ),
                  ),
                ],
              ),
            );
          },
          errorBannerBuilder: (context, error, stackTrace, documentRef) {
            return _buildErrorState(
              WisteriaColors.of(context),
              title: 'Unable to Render Document',
              message:
                  'An error occurred while reading the bundled Privacy Policy PDF.\n\n'
                  'Path: ${widget.assetPath}',
            );
          },
        ),
      ),
    );
  }

  Widget _buildErrorState(
    WisteriaColorPalette colors, {
    required String title,
    required String message,
  }) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: colors.surfaceLow,
          border: Border.all(color: colors.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: colors.error.withValues(alpha: 0.10),
              ),
              child: Icon(
                Icons.description_outlined,
                size: 26,
                color: colors.error,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            Text(
              message,
              style: TextStyle(
                fontSize: 13,
                color: colors.textSecondary,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: const Text('Back to Settings'),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.primary,
                side: BorderSide(color: colors.primary.withValues(alpha: 0.45)),
                shape: const RoundedRectangleBorder(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewerIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;
  final WisteriaColorPalette colors;

  const _ViewerIconButton({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return WisteriaTooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: Icon(
              icon,
              size: 18,
              color: enabled ? colors.textPrimary : colors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
