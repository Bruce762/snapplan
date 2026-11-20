import 'dart:ui';

import 'package:flutter/services.dart' show MethodChannel;

typedef OcrBlock = ({String text, Rect bounds});
typedef OcrStageTiming = ({
  int totalMs,
  int preprocessMs,
  int inferenceMs,
  int postprocessMs,
});
typedef OcrTiming = ({
  int loadMs,
  int ocrMs,
  int cropMs,
  int overheadMs,
  OcrStageTiming detection,
  OcrStageTiming recognition,
  String detectorSize,
});

class OcrDocument {
  const OcrDocument(this.text, {this.lines = const [], this.nativeTiming});

  final String text;
  final List<OcrBlock> lines;
  final OcrTiming? nativeTiming;
}

const _paddleOcr = MethodChannel('snapplan/paddle_ocr');

Future<OcrDocument> recognizePaddleImage(String path) async {
  final report = await _paddleOcr.invokeMapMethod<String, Object?>(
    'recognize',
    path,
  );
  if (report case {
    'lines': final List<Object?> entries,
    'loadMs': final int loadMs,
    'ocrMs': final int ocrMs,
    'cropMs': final int cropMs,
    'overheadMs': final int overheadMs,
    'detection': final Map<Object?, Object?> detection,
    'recognition': final Map<Object?, Object?> recognition,
    'detectorSize': final String detectorSize,
  }) {
    final lines = entries.map((entry) {
      if (entry case {
        'text': final String text,
        'bounds': [
          final num left,
          final num top,
          final num right,
          final num bottom,
        ],
      }) {
        return (
          text: text,
          bounds: Rect.fromLTRB(
            left.toDouble(),
            top.toDouble(),
            right.toDouble(),
            bottom.toDouble(),
          ),
        );
      }
      throw const FormatException('Invalid OCR line');
    }).toList();
    return OcrDocument(
      lines.map((line) => line.text).join('\n'),
      lines: lines,
      nativeTiming: (
        loadMs: loadMs,
        ocrMs: ocrMs,
        cropMs: cropMs,
        overheadMs: overheadMs,
        detection: _readStageTiming(detection),
        recognition: _readStageTiming(recognition),
        detectorSize: detectorSize,
      ),
    );
  }
  throw const FormatException('Invalid OCR report');
}

OcrStageTiming _readStageTiming(Map<Object?, Object?> stage) {
  if (stage case {
    'totalMs': final int totalMs,
    'preprocessMs': final int preprocessMs,
    'inferenceMs': final int inferenceMs,
    'postprocessMs': final int postprocessMs,
  }) {
    return (
      totalMs: totalMs,
      preprocessMs: preprocessMs,
      inferenceMs: inferenceMs,
      postprocessMs: postprocessMs,
    );
  }
  throw const FormatException('Invalid OCR stage timing');
}
