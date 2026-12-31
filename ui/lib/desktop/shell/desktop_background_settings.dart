import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/app_background_widgets.dart';
import 'package:ui/widgets/omni_slider.dart';
import 'package:ui/widgets/settings_ui.dart';

typedef DesktopPickImagePathFn = Future<String?> Function();

/// Optional override used by widget tests to provide an image path without
/// invoking the native file picker sheet.
@visibleForTesting
DesktopPickImagePathFn? desktopBackgroundImagePickerOverride;

enum DesktopBackgroundCropAspect {
  window16x10('16:10', 16 / 10),
  wide16x9('16:9', 16 / 9),
  classic4x3('4:3', 4 / 3),
  square1x1('1:1', 1.0),
  original('原图', null);

  const DesktopBackgroundCropAspect(this.label, this.ratio);

  final String label;
  final double? ratio;

  double resolveRatio(ui.Image image) {
    final fixed = ratio;
    if (fixed != null) return fixed;
    if (image.height <= 0) return 16 / 10;
    return (image.width / image.height).clamp(0.4, 3.0).toDouble();
  }
}

/// Renders the cropped region of [image] matching the interactive crop viewport
/// (`cropFrameSize`, `scale`, `offset`) into high-quality PNG bytes.
Future<Uint8List> renderCroppedBackgroundImage({
  required ui.Image image,
  required Size cropFrameSize,
  required double scale,
  required Offset offset,
  int maxOutputDimension = 2560,
}) async {
  final cropW = cropFrameSize.width;
  final cropH = cropFrameSize.height;
  if (cropW <= 0 || cropH <= 0) {
    throw ArgumentError('cropFrameSize must be positive');
  }
  final clampedScale = scale.clamp(1.0, 3.0).toDouble();
  final baseScale = math.max(cropW / image.width, cropH / image.height);
  final effectiveScale = baseScale * clampedScale;
  final displayedW = image.width * effectiveScale;
  final displayedH = image.height * effectiveScale;
  final maxDx = math.max(0.0, (displayedW - cropW) / 2);
  final maxDy = math.max(0.0, (displayedH - cropH) / 2);
  final clampedOffset = Offset(
    offset.dx.clamp(-maxDx, maxDx).toDouble(),
    offset.dy.clamp(-maxDy, maxDy).toDouble(),
  );

  final imageLeft = cropW / 2 + clampedOffset.dx - displayedW / 2;
  final imageTop = cropH / 2 + clampedOffset.dy - displayedH / 2;
  final sourceW = math.min(cropW / effectiveScale, image.width.toDouble());
  final sourceH = math.min(cropH / effectiveScale, image.height.toDouble());
  final maxSourceLeft = math.max(0.0, image.width - sourceW);
  final maxSourceTop = math.max(0.0, image.height - sourceH);
  final sourceLeft = (-imageLeft / effectiveScale)
      .clamp(0.0, maxSourceLeft)
      .toDouble();
  final sourceTop = (-imageTop / effectiveScale)
      .clamp(0.0, maxSourceTop)
      .toDouble();

  final sourceRect = Rect.fromLTWH(sourceLeft, sourceTop, sourceW, sourceH);
  final longest = math.max(sourceW, sourceH);
  final outputScale = longest > maxOutputDimension
      ? maxOutputDimension / longest
      : 1.0;
  final outW = math.max(1, (sourceW * outputScale).round());
  final outH = math.max(1, (sourceH * outputScale).round());
  final destinationRect = Rect.fromLTWH(
    0,
    0,
    outW.toDouble(),
    outH.toDouble(),
  );

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()
    ..isAntiAlias = true
    ..filterQuality = FilterQuality.high;
  canvas.drawImageRect(image, sourceRect, destinationRect, paint);
  final picture = recorder.endRecording();
  ui.Image? croppedImage;
  try {
    croppedImage = await picture.toImage(outW, outH);
    final byteData = await croppedImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    if (byteData == null) {
      throw StateError('裁剪结果编码失败');
    }
    return byteData.buffer.asUint8List();
  } finally {
    croppedImage?.dispose();
    picture.dispose();
  }
}

/// Opens an interactive desktop image cropper dialog for the image at
/// [imagePath] and returns the cropped PNG bytes, or `null` if cancelled.
Future<Uint8List?> showDesktopBackgroundCropDialog(
  BuildContext context, {
  required String imagePath,
  DesktopBackgroundCropAspect initialAspect =
      DesktopBackgroundCropAspect.window16x10,
}) {
  return showDialog<Uint8List>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => DesktopBackgroundCropDialog(
      imagePath: imagePath,
      initialAspect: initialAspect,
    ),
  );
}

class DesktopBackgroundCropDialog extends StatefulWidget {
  const DesktopBackgroundCropDialog({
    super.key,
    required this.imagePath,
    this.initialAspect = DesktopBackgroundCropAspect.window16x10,
  });

  final String imagePath;
  final DesktopBackgroundCropAspect initialAspect;

  @override
  State<DesktopBackgroundCropDialog> createState() =>
      _DesktopBackgroundCropDialogState();
}

class _DesktopBackgroundCropDialogState
    extends State<DesktopBackgroundCropDialog> {
  static const double _maxScale = 3.0;

  ui.Image? _image;
  Object? _loadError;
  bool _saving = false;
  late DesktopBackgroundCropAspect _aspect = widget.initialAspect;
  double _scale = 1.0;
  double _startScale = 1.0;
  Offset _offset = Offset.zero;
  Offset _startOffset = Offset.zero;
  Offset _startFocalPoint = Offset.zero;
  Size _lastFrameSize = const Size(480, 300);

  @override
  void initState() {
    super.initState();
    unawaited(_loadImage());
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    try {
      final bytes = await File(widget.imagePath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        setState(() {
          _image = frame.image;
        });
      } finally {
        codec.dispose();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadError = error);
    }
  }

  Size _resolveFrameSize(BoxConstraints constraints, ui.Image image) {
    final maxW = constraints.maxWidth.clamp(160.0, 560.0).toDouble();
    const maxH = 310.0;
    final ratio = _aspect.resolveRatio(image);
    double w = maxW;
    double h = w / ratio;
    if (h > maxH) {
      h = maxH;
      w = h * ratio;
    }
    return Size(w, h);
  }

  double _baseScale(Size frameSize, ui.Image image) {
    return math.max(
      frameSize.width / image.width,
      frameSize.height / image.height,
    );
  }

  Offset _clampOffset(
    Offset proposed,
    double scale,
    Size frameSize,
    ui.Image image,
  ) {
    final base = _baseScale(frameSize, image);
    final displayedW = image.width * base * scale;
    final displayedH = image.height * base * scale;
    final maxDx = math.max(0.0, (displayedW - frameSize.width) / 2);
    final maxDy = math.max(0.0, (displayedH - frameSize.height) / 2);
    return Offset(
      proposed.dx.clamp(-maxDx, maxDx).toDouble(),
      proposed.dy.clamp(-maxDy, maxDy).toDouble(),
    );
  }

  void _setScale(double nextScale) {
    final image = _image;
    if (image == null) return;
    final clamped = nextScale.clamp(1.0, _maxScale).toDouble();
    setState(() {
      _scale = clamped;
      _offset = _clampOffset(_offset, clamped, _lastFrameSize, image);
    });
  }

  void _resetTransform() {
    setState(() {
      _scale = 1.0;
      _offset = Offset.zero;
    });
  }

  Future<void> _confirm() async {
    final image = _image;
    if (_saving || image == null) return;
    setState(() => _saving = true);
    try {
      final bytes = await renderCroppedBackgroundImage(
        image: image,
        cropFrameSize: _lastFrameSize,
        scale: _scale,
        offset: _offset,
      );
      if (!mounted) return;
      Navigator.of(context).pop(bytes);
    } catch (error) {
      if (!mounted) return;
      showDesktopNotification(
        context,
        '裁剪失败：$error',
        tone: DesktopNotificationTone.error,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final image = _image;
    return Dialog(
      key: const ValueKey('desktop-background-crop-dialog'),
      backgroundColor: palette.surfacePrimary,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.borderSubtle),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(LucideIcons.crop, size: 17),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '裁剪背景图片',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    visualDensity: VisualDensity.compact,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: Icon(
                      LucideIcons.x,
                      size: 16,
                      color: palette.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final aspect in DesktopBackgroundCropAspect.values)
                    _CropAspectChip(
                      key: ValueKey('bg-crop-aspect-${aspect.name}'),
                      label: aspect.label,
                      selected: aspect == _aspect,
                      onTap: _saving
                          ? null
                          : () {
                              setState(() {
                                _aspect = aspect;
                                _offset = Offset.zero;
                              });
                            },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                height: 334,
                decoration: BoxDecoration(
                  color: const Color(0xFF0E1014),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: palette.borderSubtle),
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.all(12),
                child: _loadError != null
                    ? Text(
                        '图片加载失败，请重新选择图片',
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.78),
                        ),
                      )
                    : image == null
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final frameSize = _resolveFrameSize(
                            constraints,
                            image,
                          );
                          _lastFrameSize = frameSize;
                          final clampedOffset = _clampOffset(
                            _offset,
                            _scale,
                            frameSize,
                            image,
                          );
                          final baseScale = _baseScale(frameSize, image);
                          final imageW = image.width * baseScale;
                          final imageH = image.height * baseScale;
                          return Listener(
                            onPointerSignal: (event) {
                              if (event is PointerScrollEvent) {
                                final delta = -event.scrollDelta.dy * 0.0025;
                                _setScale(_scale + delta);
                              }
                            },
                            child: GestureDetector(
                              key: const ValueKey('bg-crop-stage'),
                              behavior: HitTestBehavior.opaque,
                              onScaleStart: (details) {
                                _startScale = _scale;
                                _startOffset = clampedOffset;
                                _startFocalPoint = details.focalPoint;
                              },
                              onScaleUpdate: (details) {
                                final nextScale = (_startScale * details.scale)
                                    .clamp(1.0, _maxScale)
                                    .toDouble();
                                final nextOffset =
                                    _startOffset +
                                    (details.focalPoint - _startFocalPoint);
                                setState(() {
                                  _scale = nextScale;
                                  _offset = _clampOffset(
                                    nextOffset,
                                    nextScale,
                                    frameSize,
                                    image,
                                  );
                                });
                              },
                              child: SizedBox(
                                width: frameSize.width,
                                height: frameSize.height,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: ColoredBox(
                                        color: const Color(0xFF171A20),
                                        child: Center(
                                          child: Transform.translate(
                                            offset: clampedOffset,
                                            child: Transform.scale(
                                              scale: _scale,
                                              child: OverflowBox(
                                                minWidth: 0,
                                                minHeight: 0,
                                                maxWidth: double.infinity,
                                                maxHeight: double.infinity,
                                                child: RawImage(
                                                  image: image,
                                                  width: imageW,
                                                  height: imageH,
                                                  fit: BoxFit.fill,
                                                  filterQuality:
                                                      FilterQuality.medium,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      child: CustomPaint(
                                        painter: _CropGridPainter(),
                                      ),
                                    ),
                                    Positioned(
                                      left: 8,
                                      bottom: 8,
                                      child: IgnorePointer(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black.withValues(
                                              alpha: 0.52,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                          ),
                                          child: const Text(
                                            '拖动调整构图 · 滚轮或滑块缩放',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  IconButton(
                    tooltip: '缩小',
                    visualDensity: VisualDensity.compact,
                    onPressed: image == null || _saving
                        ? null
                        : () => _setScale(_scale - 0.15),
                    icon: Icon(
                      LucideIcons.zoomOut,
                      size: 16,
                      color: palette.textSecondary,
                    ),
                  ),
                  Expanded(
                    child: OmniSlider(
                      key: const ValueKey('bg-crop-zoom-slider'),
                      value: _scale.clamp(1.0, _maxScale).toDouble(),
                      min: 1.0,
                      max: _maxScale,
                      divisions: 40,
                      label: '${(_scale * 100).round()}%',
                      semanticLabel: '缩放比例',
                      onChanged: image == null || _saving ? null : _setScale,
                    ),
                  ),
                  IconButton(
                    tooltip: '放大',
                    visualDensity: VisualDensity.compact,
                    onPressed: image == null || _saving
                        ? null
                        : () => _setScale(_scale + 0.15),
                    icon: Icon(
                      LucideIcons.zoomIn,
                      size: 16,
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${(_scale * 100).round()}%',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    key: const ValueKey('bg-crop-reset-button'),
                    onPressed:
                        image == null ||
                            _saving ||
                            (_scale == 1.0 && _offset == Offset.zero)
                        ? null
                        : _resetTransform,
                    child: const Text('重置', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const ValueKey('bg-crop-cancel-button'),
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('bg-crop-confirm-button'),
                    onPressed: image == null || _saving ? null : _confirm,
                    child: _saving
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('应用裁剪'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CropAspectChip extends StatelessWidget {
  const _CropAspectChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? palette.accentPrimary.withValues(alpha: 0.14)
              : palette.surfaceSecondary,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? palette.accentPrimary : palette.borderSubtle,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? palette.accentPrimary : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _CropGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.34)
      ..strokeWidth = 0.75;
    for (var i = 1; i <= 2; i++) {
      final x = size.width * i / 3;
      final y = size.height * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        const Radius.circular(4),
      ),
      borderPaint,
    );

    final cornerPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    const arm = 14.0;
    final corners = [
      (Offset.zero, const Offset(arm, 0), const Offset(0, arm)),
      (
        Offset(size.width, 0),
        Offset(size.width - arm, 0),
        Offset(size.width, arm),
      ),
      (
        Offset(0, size.height),
        Offset(arm, size.height),
        Offset(0, size.height - arm),
      ),
      (
        Offset(size.width, size.height),
        Offset(size.width - arm, size.height),
        Offset(size.width, size.height - arm),
      ),
    ];
    for (final (origin, horiz, vert) in corners) {
      canvas.drawLine(origin, horiz, cornerPaint);
      canvas.drawLine(origin, vert, cornerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Appearance settings block for managing the desktop custom background:
/// image picker, interactive cropping, opacity, blur, and frost controls.
class DesktopBackgroundSettingsSection extends StatefulWidget {
  const DesktopBackgroundSettingsSection({
    super.key,
    required this.sidebarTranslucent,
    this.pickImagePath,
  });

  final bool sidebarTranslucent;
  final DesktopPickImagePathFn? pickImagePath;

  @override
  State<DesktopBackgroundSettingsSection> createState() =>
      _DesktopBackgroundSettingsSectionState();
}

class _DesktopBackgroundSettingsSectionState
    extends State<DesktopBackgroundSettingsSection> {
  Timer? _saveDebounceTimer;
  AppBackgroundConfig? _pendingSaveConfig;
  bool _picking = false;

  @override
  void dispose() {
    _saveDebounceTimer?.cancel();
    final pending = _pendingSaveConfig;
    _pendingSaveConfig = null;
    if (pending != null) {
      unawaited(AppBackgroundService.save(pending));
    }
    super.dispose();
  }

  Future<String?> _pickImageFilePath() async {
    final custom = widget.pickImagePath ?? desktopBackgroundImagePickerOverride;
    if (custom != null) return custom();
    final file = await FilePicker.pickFile(type: FileType.image);
    final path = file?.path?.trim() ?? '';
    return path.isEmpty ? null : path;
  }

  void _updateBackground(
    AppBackgroundConfig Function(AppBackgroundConfig current) update, {
    bool commit = false,
  }) {
    final next = update(AppBackgroundService.current);
    _saveDebounceTimer?.cancel();
    AppBackgroundService.applyTransient(next);
    if (commit) {
      _pendingSaveConfig = null;
      unawaited(AppBackgroundService.save(next));
      return;
    }
    _pendingSaveConfig = next;
    _saveDebounceTimer = Timer(const Duration(milliseconds: 140), () {
      final snapshot = _pendingSaveConfig;
      _pendingSaveConfig = null;
      if (snapshot != null) {
        unawaited(AppBackgroundService.save(snapshot));
      }
    });
  }

  Future<void> _pickAndCropImage() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final pickedPath = await _pickImageFilePath();
      if (!mounted || pickedPath == null || pickedPath.trim().isEmpty) return;
      final file = File(pickedPath);
      if (!await file.exists()) {
        if (mounted) {
          showDesktopNotification(
            context,
            '所选图片文件不存在',
            tone: DesktopNotificationTone.error,
          );
        }
        return;
      }
      if (!mounted) return;
      final croppedBytes = await showDesktopBackgroundCropDialog(
        context,
        imagePath: pickedPath,
      );
      if (!mounted || croppedBytes == null) return;

      final previous = AppBackgroundService.current;
      final managedSourcePath = await AppBackgroundService.importLocalImage(
        pickedPath,
      );
      final croppedPath = await AppBackgroundService.saveLocalImageBytes(
        croppedBytes,
        extension: '.png',
      );
      final next = previous.copyWith(
        enabled: true,
        sourceType: AppBackgroundSourceType.local,
        localImagePath: croppedPath,
        sourceLocalImagePath: managedSourcePath,
        remoteImageUrl: '',
        focalX: 0,
        focalY: 0,
        imageScale: 1,
      );
      await AppBackgroundService.save(next);
      if (previous.sourceType == AppBackgroundSourceType.local) {
        if (previous.localImagePath.isNotEmpty &&
            previous.localImagePath != croppedPath &&
            previous.localImagePath != managedSourcePath) {
          unawaited(
            AppBackgroundService.deleteManagedLocalImage(
              previous.localImagePath,
            ),
          );
        }
        if (previous.sourceLocalImagePath.isNotEmpty &&
            previous.sourceLocalImagePath != managedSourcePath &&
            previous.sourceLocalImagePath != croppedPath) {
          unawaited(
            AppBackgroundService.deleteManagedLocalImage(
              previous.sourceLocalImagePath,
            ),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        showDesktopNotification(
          context,
          '设置背景失败：$error',
          tone: DesktopNotificationTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _recropCurrentImage(AppBackgroundConfig config) async {
    if (_picking) return;
    final candidateSource = config.sourceLocalImagePath.trim().isNotEmpty &&
            File(config.sourceLocalImagePath).existsSync()
        ? config.sourceLocalImagePath
        : config.localImagePath;
    if (candidateSource.trim().isEmpty ||
        !File(candidateSource).existsSync()) {
      await _pickAndCropImage();
      return;
    }
    setState(() => _picking = true);
    try {
      final croppedBytes = await showDesktopBackgroundCropDialog(
        context,
        imagePath: candidateSource,
      );
      if (!mounted || croppedBytes == null) return;
      final croppedPath = await AppBackgroundService.saveLocalImageBytes(
        croppedBytes,
        extension: '.png',
      );
      final oldCropped = config.localImagePath;
      final next = config.copyWith(
        enabled: true,
        sourceType: AppBackgroundSourceType.local,
        localImagePath: croppedPath,
        sourceLocalImagePath: candidateSource,
        focalX: 0,
        focalY: 0,
        imageScale: 1,
      );
      await AppBackgroundService.save(next);
      if (oldCropped.isNotEmpty &&
          oldCropped != croppedPath &&
          oldCropped != candidateSource) {
        unawaited(AppBackgroundService.deleteManagedLocalImage(oldCropped));
      }
    } catch (error) {
      if (mounted) {
        showDesktopNotification(
          context,
          '裁剪背景失败：$error',
          tone: DesktopNotificationTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _clearBackground(AppBackgroundConfig config) async {
    _saveDebounceTimer?.cancel();
    _pendingSaveConfig = null;
    final oldLocal = config.localImagePath;
    final oldSource = config.sourceLocalImagePath;
    final next = config.copyWith(
      enabled: false,
      sourceType: AppBackgroundSourceType.none,
      localImagePath: '',
      sourceLocalImagePath: '',
      remoteImageUrl: '',
      focalX: 0,
      focalY: 0,
      imageScale: 1,
    );
    await AppBackgroundService.save(next);
    if (oldLocal.isNotEmpty) {
      unawaited(AppBackgroundService.deleteManagedLocalImage(oldLocal));
    }
    if (oldSource.isNotEmpty && oldSource != oldLocal) {
      unawaited(AppBackgroundService.deleteManagedLocalImage(oldSource));
    }
  }

  @override
  Widget build(BuildContext context) {
    const tilePadding = EdgeInsets.symmetric(horizontal: 1, vertical: 14);
    return ListenableBuilder(
      listenable: Listenable.merge([
        AppBackgroundService.notifier,
        AppBackgroundService.visualProfileNotifier,
      ]),
      builder: (context, _) {
        final config = AppBackgroundService.current;
        final palette = context.omniPalette;
        final hasLocalImage =
            config.sourceType == AppBackgroundSourceType.local &&
            config.localImagePath.trim().isNotEmpty;
        final visualProfile = AppBackgroundVisualProfile.derive(
          config: config,
          sampledImageLuminance:
              AppBackgroundService.currentVisualProfile.sampledImageLuminance,
          surfaceBrightness: Theme.of(context).brightness,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OmniSettingsTile(
              title: '启用自定义背景',
              subtitle: '为聊天与工作区设置本地图片背景，支持裁剪、透明度和磨砂效果调节。',
              translateText: false,
              padding: tilePadding,
              onTap: () {
                if (!config.enabled && !config.hasResolvedImage) {
                  unawaited(_pickAndCropImage());
                } else {
                  _updateBackground(
                    (cur) => cur.copyWith(enabled: !cur.enabled),
                    commit: true,
                  );
                }
              },
              trailing: OmniSettingsSwitch(
                key: const ValueKey('appearance-background-enabled-switch'),
                compact: true,
                value: config.isActive,
                onToggle: (next) {
                  if (next && !config.hasResolvedImage) {
                    unawaited(_pickAndCropImage());
                  } else {
                    _updateBackground(
                      (cur) => cur.copyWith(enabled: next),
                      commit: true,
                    );
                  }
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _DesktopBackgroundPreviewCard(
                    key: const ValueKey('appearance-background-preview'),
                    config: config,
                    visualProfile: visualProfile,
                    sidebarTranslucent: widget.sidebarTranslucent,
                    onPickImage: _picking ? null : _pickAndCropImage,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('appearance-background-pick-button'),
                        onPressed: _picking ? null : _pickAndCropImage,
                        icon: const Icon(LucideIcons.imagePlus, size: 15),
                        label: Text(
                          config.hasResolvedImage ? '更换图片' : '选择图片',
                        ),
                      ),
                      if (hasLocalImage)
                        OutlinedButton.icon(
                          key: const ValueKey(
                            'appearance-background-crop-button',
                          ),
                          onPressed: _picking
                              ? null
                              : () => _recropCurrentImage(config),
                          icon: const Icon(LucideIcons.crop, size: 15),
                          label: const Text('重新裁剪'),
                        ),
                      if (config.hasResolvedImage)
                        TextButton.icon(
                          key: const ValueKey(
                            'appearance-background-clear-button',
                          ),
                          onPressed: _picking
                              ? null
                              : () => _clearBackground(config),
                          style: TextButton.styleFrom(
                            foregroundColor: palette.textSecondary,
                          ),
                          icon: const Icon(LucideIcons.trash2, size: 15),
                          label: const Text('清除背景'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (config.hasResolvedImage) ...[
              Divider(height: 1, thickness: .65, color: palette.borderSubtle),
              _BackgroundSliderControl(
                sliderKey: const ValueKey('appearance-bg-opacity-slider'),
                resetKey: const ValueKey('appearance-bg-opacity-reset'),
                title: '背景透明度',
                subtitle: '调节背景图片的不透明度，调低后将更柔和地融入主题底色。',
                value: config.imageOpacity,
                defaultValue: AppBackgroundConfig.defaults.imageOpacity,
                min: 0.05,
                max: 1.0,
                divisions: 19,
                valueLabel: '${(config.imageOpacity * 100).round()}%',
                minLabel: '5%',
                maxLabel: '100%',
                onChanged: (value) => _updateBackground(
                  (cur) => cur.copyWith(imageOpacity: value),
                ),
                onChangeEnd: (value) => _updateBackground(
                  (cur) => cur.copyWith(imageOpacity: value),
                  commit: true,
                ),
                onReset: () => _updateBackground(
                  (cur) => cur.copyWith(
                    imageOpacity: AppBackgroundConfig.defaults.imageOpacity,
                  ),
                  commit: true,
                ),
              ),
              Divider(height: 1, thickness: .65, color: palette.borderSubtle),
              _BackgroundSliderControl(
                sliderKey: const ValueKey('appearance-bg-blur-slider'),
                resetKey: const ValueKey('appearance-bg-blur-reset'),
                title: '磨砂模糊',
                subtitle: '调节背景高斯模糊半径，营造毛玻璃质感。',
                value: config.blurSigma,
                defaultValue: AppBackgroundConfig.defaults.blurSigma,
                min: 0,
                max: 24,
                divisions: 24,
                valueLabel: '${config.blurSigma.round()} px',
                minLabel: '0 px',
                maxLabel: '24 px',
                onChanged: (value) => _updateBackground(
                  (cur) => cur.copyWith(blurSigma: value.roundToDouble()),
                ),
                onChangeEnd: (value) => _updateBackground(
                  (cur) => cur.copyWith(blurSigma: value.roundToDouble()),
                  commit: true,
                ),
                onReset: () => _updateBackground(
                  (cur) => cur.copyWith(
                    blurSigma: AppBackgroundConfig.defaults.blurSigma,
                  ),
                  commit: true,
                ),
              ),
              Divider(height: 1, thickness: .65, color: palette.borderSubtle),
              _BackgroundSliderControl(
                sliderKey: const ValueKey('appearance-bg-frost-slider'),
                resetKey: const ValueKey('appearance-bg-frost-reset'),
                title: '磨砂强度',
                subtitle: '调节叠加在背景上的磨砂遮罩浓度，增强文字可读性。',
                value: config.frostOpacity,
                defaultValue: AppBackgroundConfig.defaults.frostOpacity,
                min: 0,
                max: 0.75,
                divisions: 15,
                valueLabel: '${(config.frostOpacity * 100).round()}%',
                minLabel: '0%',
                maxLabel: '75%',
                onChanged: (value) => _updateBackground(
                  (cur) => cur.copyWith(frostOpacity: value),
                ),
                onChangeEnd: (value) => _updateBackground(
                  (cur) => cur.copyWith(frostOpacity: value),
                  commit: true,
                ),
                onReset: () => _updateBackground(
                  (cur) => cur.copyWith(
                    frostOpacity: AppBackgroundConfig.defaults.frostOpacity,
                  ),
                  commit: true,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _DesktopBackgroundPreviewCard extends StatelessWidget {
  const _DesktopBackgroundPreviewCard({
    super.key,
    required this.config,
    required this.visualProfile,
    required this.sidebarTranslucent,
    required this.onPickImage,
  });

  final AppBackgroundConfig config;
  final AppBackgroundVisualProfile visualProfile;
  final bool sidebarTranslucent;
  final VoidCallback? onPickImage;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final previewTextPrimary = config.isActive
        ? visualProfile.primaryTextColor
        : palette.textPrimary;
    final previewTextSecondary = config.isActive
        ? visualProfile.secondaryTextColor
        : palette.textSecondary;
    final userBubbleBg = config.isActive
        ? visualProfile.userBubbleColor
        : palette.surfaceElevated;

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 184,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: palette.borderSubtle),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Miniature macOS sidebar preview.
            Container(
              width: 96,
              decoration: BoxDecoration(
                color: sidebarTranslucent
                    ? null
                    : desktopSidebarColor(
                        context,
                        backgroundActive: config.isActive,
                      ),
                gradient: sidebarTranslucent
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: isDark
                            ? [
                                const Color(0xFF2B3442).withValues(alpha: 0.72),
                                const Color(0xFF1D2430).withValues(alpha: 0.78),
                              ]
                            : [
                                const Color(0xFFDCE6F4).withValues(alpha: 0.72),
                                const Color(0xFFEBEFF6).withValues(alpha: 0.78),
                              ],
                      )
                    : null,
                border: Border(
                  right: BorderSide(color: palette.borderSubtle, width: 0.75),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: const [
                      _TrafficDot(Color(0xFFFF5F57)),
                      SizedBox(width: 4),
                      _TrafficDot(Color(0xFFFEBC2E)),
                      SizedBox(width: 4),
                      _TrafficDot(Color(0xFF28C840)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _PreviewLine(
                    width: 58,
                    color: palette.textSecondary.withValues(alpha: 0.45),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 18,
                    decoration: BoxDecoration(
                      color: palette.textPrimary.withValues(
                        alpha: isDark ? 0.12 : 0.08,
                      ),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    alignment: Alignment.centerLeft,
                    child: _PreviewLine(
                      width: 46,
                      color: palette.textPrimary.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(height: 7),
                  _PreviewLine(
                    width: 50,
                    color: palette.textSecondary.withValues(alpha: 0.35),
                  ),
                  const Spacer(),
                  if (sidebarTranslucent)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: palette.textPrimary.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        'macOS 透明',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w500,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // Miniature main chat surface backed by the real AppBackgroundLayer.
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AppBackgroundLayer(
                    config: config,
                    fallbackColor: palette.pageBackground,
                    layerKey: const ValueKey(
                      'desktop-appearance-bg-preview-layer',
                    ),
                  ),
                  if (!config.hasResolvedImage)
                    InkWell(
                      onTap: onPickImage,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.image,
                              size: 24,
                              color: palette.textTertiary,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '未设置自定义背景',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: palette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '点击选择图片并进行裁剪',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textTertiary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: userBubbleBg,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '帮我优化一下工作台背景预览',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: previewTextPrimary,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '已开启实时预览，拖动下方滑块可观察透明度与磨砂效果变化。',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.45,
                              color: previewTextPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '不透明度 ${(config.imageOpacity * 100).round()}% · 模糊 ${config.blurSigma.round()} px · 磨砂 ${(config.frostOpacity * 100).round()}%',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: previewTextSecondary,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            height: 28,
                            decoration: BoxDecoration(
                              color: palette.surfacePrimary.withValues(
                                alpha: isDark ? 0.72 : 0.78,
                              ),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: palette.borderSubtle,
                                width: 0.75,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '输入消息…',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textTertiary,
                              ),
                            ),
                          ),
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

class _TrafficDot extends StatelessWidget {
  const _TrafficDot(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _PreviewLine extends StatelessWidget {
  const _PreviewLine({required this.width, required this.color});
  final double width;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: 5,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(999),
      ),
    );
  }
}

class _BackgroundSliderControl extends StatelessWidget {
  const _BackgroundSliderControl({
    required this.sliderKey,
    required this.resetKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.defaultValue,
    required this.min,
    required this.max,
    required this.divisions,
    required this.valueLabel,
    required this.minLabel,
    required this.maxLabel,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onReset,
  });

  final Key sliderKey;
  final Key resetKey;
  final String title;
  final String subtitle;
  final double value;
  final double defaultValue;
  final double min;
  final double max;
  final int divisions;
  final String valueLabel;
  final String minLabel;
  final String maxLabel;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final customized = (value - defaultValue).abs() >= 0.005;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (customized) ...[
                TextButton(
                  key: resetKey,
                  onPressed: onReset,
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: palette.textSecondary,
                  ),
                  child: const Text('恢复默认', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                valueLabel,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: palette.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OmniSlider(
            key: sliderKey,
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            label: valueLabel,
            semanticLabel: title,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                minLabel,
                style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
              ),
              Text(
                maxLabel,
                style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
