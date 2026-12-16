import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../../widgets/common.dart';

/// Picks a photo (camera/gallery), lets the user move/zoom it inside a
/// circle, and returns a square JPEG (512×512) — for profile and group photos.
Future<Uint8List?> pickAndCropPhoto(BuildContext context, {required ImageSource source, String title = 'Move and scale'}) async {
  final x = await ImagePicker().pickImage(source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 92);
  if (x == null || !context.mounted) return null;
  return Navigator.of(context).push<Uint8List>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => CropScreen(path: x.path, title: title)),
  );
}

class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.path, this.title = 'Move and scale'});
  final String path;
  final String title;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  Size? _imageSize; // as displayed (EXIF orientation applied)
  double _k = 1; // user zoom, >= 1
  Offset _offset = Offset.zero; // image top-left inside the viewport
  double _startK = 1;
  Offset _startFocal = Offset.zero;
  Offset _startOffset = Offset.zero;
  double _viewport = 300;
  int _quarterTurns = 0;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _readSize();
  }

  Future<void> _readSize() async {
    try {
      final bytes = await File(widget.path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = Size(frame.image.width.toDouble(), frame.image.height.toDouble());
      frame.image.dispose();
      if (mounted) setState(() => _imageSize = size);
    } catch (e) {
      if (mounted) {
        showSnack(context, 'Couldn\'t open this photo', error: true);
        Navigator.pop(context);
      }
    }
  }

  Size get _rotated {
    final s = _imageSize!;
    return _quarterTurns.isOdd ? Size(s.height, s.width) : s;
  }

  double get _baseScale => math.max(_viewport / _rotated.width, _viewport / _rotated.height);
  double get _scale => _baseScale * _k;

  Offset _clamp(Offset o) {
    final w = _rotated.width * _scale;
    final h = _rotated.height * _scale;
    return Offset(o.dx.clamp(_viewport - w, 0.0).toDouble(), o.dy.clamp(_viewport - h, 0.0).toDouble());
  }

  void _center() {
    final w = _rotated.width * _scale;
    final h = _rotated.height * _scale;
    _offset = _clamp(Offset((_viewport - w) / 2, (_viewport - h) / 2));
  }

  Future<void> _done() async {
    if (_imageSize == null || _saving) return;
    setState(() => _saving = true);
    final s = _scale;
    // Crop rectangle in rotated-image pixels.
    final rect = [-_offset.dx / s, -_offset.dy / s, _viewport / s];
    try {
      final out = await compute(_cropJob, _CropArgs(widget.path, _quarterTurns, rect[0], rect[1], rect[2]));
      if (mounted) Navigator.pop(context, out);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showSnack(context, 'Couldn\'t crop: $e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: 'Rotate',
            icon: const Icon(Icons.rotate_90_degrees_ccw_outlined),
            onPressed: _imageSize == null
                ? null
                : () => setState(() {
                      _quarterTurns = (_quarterTurns + 3) % 4;
                      _k = 1;
                      _center();
                    }),
          ),
        ],
      ),
      body: _imageSize == null
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(builder: (context, c) {
              final v = math.min(c.maxWidth, c.maxHeight - 140) - 24;
              if ((v - _viewport).abs() > 0.5) {
                _viewport = v;
                _center();
              }
              final w = _rotated.width * _scale;
              final h = _rotated.height * _scale;
              return Column(children: [
                const Spacer(),
                Center(
                  child: GestureDetector(
                    onScaleStart: (d) {
                      _startK = _k;
                      _startFocal = d.localFocalPoint;
                      _startOffset = _offset;
                    },
                    onScaleUpdate: (d) {
                      setState(() {
                        final newK = (_startK * d.scale).clamp(1.0, 6.0).toDouble();
                        // Keep the point under the fingers in place while zooming.
                        final ratio = newK / _startK;
                        final o = d.localFocalPoint - (_startFocal - _startOffset) * ratio;
                        _k = newK;
                        _offset = _clamp(o);
                      });
                    },
                    child: SizedBox(
                      width: _viewport,
                      height: _viewport,
                      child: ClipRect(
                        child: Stack(children: [
                          Positioned(
                            left: _offset.dx,
                            top: _offset.dy,
                            width: w,
                            height: h,
                            child: RotatedBox(
                              quarterTurns: _quarterTurns,
                              child: Image.file(File(widget.path), fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                            ),
                          ),
                          const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _CircleMask()))),
                        ]),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text('Pinch to zoom · drag to move', style: TextStyle(color: Colors.white70)),
                const Spacer(),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Row(children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white, minimumSize: const Size.fromHeight(50)),
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: _saving ? null : _done,
                          child: _saving
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Text('Done'),
                        ),
                      ),
                    ]),
                  ),
                ),
              ]);
            }),
    );
  }
}

class _CircleMask extends CustomPainter {
  const _CircleMask();

  @override
  void paint(Canvas canvas, Size size) {
    final full = Path()..addRect(Offset.zero & size);
    final circle = Path()..addOval(Rect.fromCircle(center: size.center(Offset.zero), radius: size.width / 2));
    canvas.drawPath(Path.combine(PathOperation.difference, full, circle), Paint()..color = const Color(0x99000000));
    canvas.drawCircle(
      size.center(Offset.zero),
      size.width / 2 - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white70,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CropArgs {
  const _CropArgs(this.path, this.quarterTurns, this.x, this.y, this.size);
  final String path;
  final int quarterTurns;
  final double x;
  final double y;
  final double size;
}

/// Runs in a background isolate: decode, fix orientation, rotate, crop,
/// resize to 512 px and encode as JPEG.
Uint8List _cropJob(_CropArgs a) {
  final decoded = img.decodeImage(File(a.path).readAsBytesSync());
  if (decoded == null) throw StateError('Unsupported image');
  var image = img.bakeOrientation(decoded);
  if (a.quarterTurns != 0) image = img.copyRotate(image, angle: 90 * a.quarterTurns);
  final int size = a.size.round().clamp(1, math.min(image.width, image.height)).toInt();
  final int x = a.x.round().clamp(0, image.width - size).toInt();
  final int y = a.y.round().clamp(0, image.height - size).toInt();
  var square = img.copyCrop(image, x: x, y: y, width: size, height: size);
  if (square.width > 512) square = img.copyResize(square, width: 512, height: 512, interpolation: img.Interpolation.average);
  return Uint8List.fromList(img.encodeJpg(square, quality: 82));
}
