import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';

import 'vector_utils.dart';

enum MobileClipResizeMode {
  // 画像全体を 256 x 256 に縮小する。
  // 場所認識では周辺情報を残せるので、まずはこちらを標準にする。
  resize,

  // 中央を正方形に切り抜いて 256 x 256 にする。
  // CLIP系では一般的だが、屋内ナビでは周辺情報を捨てる可能性がある。
  centerCrop,
}

class MobileClipService {
  static const String modelAssetPath = 'assets/mobileclip.onnx';
  static const int inputSize = 256;
  static const int embeddingSize = 512;

  // 重要:
  // 以前の centerCrop は同じ場所の別写真で情報を捨てすぎる可能性がある。
  // まずは画像全体を使う resize を標準にする。
  static const MobileClipResizeMode defaultResizeMode = MobileClipResizeMode.resize;

  OrtSession? _session;
  bool _isInitialized = false;

  // ONNX Runtime の同一 Session に対して複数推論が同時に走ると、
  // 環境によって結果が不安定になる可能性があるため直列化する。
  Future<void> _inferenceQueue = Future.value();

  void _log(String message) {
    debugPrint('[MobileCLIP] $message');
  }

  Future<void> init() async {
    if (_isInitialized) {
      _log('init skipped: already initialized');
      return;
    }

    _log('========== INIT START ==========');

    try {
      _log('1. OrtEnv.instance.init() start');
      OrtEnv.instance.init();
      _log('2. OrtEnv.instance.init() done');

      _log('3. load model asset start: $modelAssetPath');
      final modelBytes = await rootBundle.load(modelAssetPath);
      _log('4. load model asset done: ${modelBytes.lengthInBytes} bytes');

      _log('5. create session options');
      final sessionOptions = OrtSessionOptions();

      _log('6. create OrtSession.fromBuffer start');
      _session = OrtSession.fromBuffer(
        modelBytes.buffer.asUint8List(),
        sessionOptions,
      );
      _log('7. create OrtSession.fromBuffer done');

      final session = _session;
      if (session != null) {
        _log('8. inputNames = ${session.inputNames}');
        _log('9. outputNames = ${session.outputNames}');
      }

      _isInitialized = true;
      _log('========== INIT END ==========');
    } catch (e, stack) {
      _log('========== INIT ERROR ==========');
      _log('error = $e');
      _log('stack = $stack');
      rethrow;
    }
  }

  Future<List<double>> extractEmbeddingFromFilePath(
    String imagePath, {
    MobileClipResizeMode resizeMode = defaultResizeMode,
  }) async {
    _log('========== FILE EMBEDDING START ==========');
    _log('imagePath = $imagePath');
    _log('resizeMode = ${resizeMode.name}');

    try {
      final bytes = await File(imagePath).readAsBytes();
      _log('read image file done: ${bytes.length} bytes');

      final vector = await _runQueued(
        () => _extractEmbeddingFromBytes(
          bytes,
          sourceLabel: 'file:$imagePath',
          resizeMode: resizeMode,
        ),
      );

      _log('file embedding done: length=${vector.length}');
      _log('========== FILE EMBEDDING END ==========');
      return vector;
    } catch (e, stack) {
      _log('========== FILE EMBEDDING ERROR ==========');
      _log('imagePath = $imagePath');
      _log('error = $e');
      _log('stack = $stack');
      rethrow;
    }
  }

  Future<List<double>> extractEmbeddingFromAsset(
    String assetPath, {
    MobileClipResizeMode resizeMode = defaultResizeMode,
  }) async {
    _log('========== ASSET EMBEDDING START ==========');
    _log('assetPath = $assetPath');
    _log('resizeMode = ${resizeMode.name}');

    try {
      final data = await rootBundle.load(assetPath);
      _log('load asset image done: ${data.lengthInBytes} bytes');

      final vector = await _runQueued(
        () => _extractEmbeddingFromBytes(
          data.buffer.asUint8List(),
          sourceLabel: 'asset:$assetPath',
          resizeMode: resizeMode,
        ),
      );

      _log('asset embedding done: length=${vector.length}');
      _log('========== ASSET EMBEDDING END ==========');
      return vector;
    } catch (e, stack) {
      _log('========== ASSET EMBEDDING ERROR ==========');
      _log('assetPath = $assetPath');
      _log('error = $e');
      _log('stack = $stack');
      rethrow;
    }
  }

  Future<List<double>> extractEmbedding(String imagePath) {
    return extractEmbeddingFromFilePath(imagePath);
  }

  // 同じ画像を2回特徴量化して、cos類似度がほぼ1.0になるか確認するための検証用。
  Future<double> debugSameImageSimilarity(
    String imagePath, {
    MobileClipResizeMode resizeMode = defaultResizeMode,
  }) async {
    _log('========== SAME IMAGE TEST START ==========');
    _log('resizeMode = ${resizeMode.name}');

    final v1 = await extractEmbeddingFromFilePath(imagePath, resizeMode: resizeMode);
    final v2 = await extractEmbeddingFromFilePath(imagePath, resizeMode: resizeMode);

    final sim = VectorUtils.cosineSimilarity(v1, v2);
    _log('same image cosine = ${sim.toStringAsFixed(8)}');
    _log('v1 norm = ${VectorUtils.l2Norm(v1).toStringAsFixed(8)}');
    _log('v2 norm = ${VectorUtils.l2Norm(v2).toStringAsFixed(8)}');
    _log('max abs diff = ${VectorUtils.maxAbsDiff(v1, v2).toStringAsExponential(8)}');
    _log('========== SAME IMAGE TEST END ==========');
    return sim;
  }

  // crop版とresize版で、同じ画像から出る特徴量がどれくらい変わるかを見る検証用。
  // ここが大きく違うなら、前処理の選び方が結果にかなり影響している。
  Future<void> debugResizeModeComparison(String imagePath) async {
    _log('========== RESIZE MODE COMPARISON START ==========');
    _log('imagePath = $imagePath');

    final resizeVector = await extractEmbeddingFromFilePath(
      imagePath,
      resizeMode: MobileClipResizeMode.resize,
    );

    final cropVector = await extractEmbeddingFromFilePath(
      imagePath,
      resizeMode: MobileClipResizeMode.centerCrop,
    );

    final sim = VectorUtils.cosineSimilarity(resizeVector, cropVector);
    _log('resize vs centerCrop cosine = ${sim.toStringAsFixed(8)}');
    _log('resize norm = ${VectorUtils.l2Norm(resizeVector).toStringAsFixed(8)}');
    _log('centerCrop norm = ${VectorUtils.l2Norm(cropVector).toStringAsFixed(8)}');
    _log('resize/crop max abs diff = ${VectorUtils.maxAbsDiff(resizeVector, cropVector).toStringAsExponential(8)}');
    _log('========== RESIZE MODE COMPARISON END ==========');
  }

  Future<T> _runQueued<T>(Future<T> Function() task) {
    final completer = Completer<T>();

    _inferenceQueue = _inferenceQueue.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, stack) {
        completer.completeError(e, stack);
      }
    });

    return completer.future;
  }

  Future<List<double>> _extractEmbeddingFromBytes(
    Uint8List imageBytes, {
    required String sourceLabel,
    required MobileClipResizeMode resizeMode,
  }) async {
    _log('========== EMBEDDING START ==========');
    _log('source = $sourceLabel');
    _log('imageBytes.length = ${imageBytes.length}');
    _log('resizeMode = ${resizeMode.name}');

    OrtValueTensor? inputTensor;
    OrtRunOptions? runOptions;
    List<OrtValue?>? outputs;

    try {
      await init();

      final session = _session;
      if (session == null) {
        throw Exception('MobileCLIP session is not initialized.');
      }

      final input = _preprocessImage(imageBytes, resizeMode: resizeMode);
      _log('preprocess done: input length=${input.length}');

      final inputNames = session.inputNames;
      if (inputNames.isEmpty) {
        throw Exception('MobileCLIP model has no input names.');
      }

      final inputName = inputNames.contains('pixel_values')
          ? 'pixel_values'
          : inputNames.first;
      _log('selected inputName = $inputName');
      _log('all inputNames = $inputNames');
      _log('all outputNames = ${session.outputNames}');

      inputTensor = OrtValueTensor.createTensorWithDataList(
        input,
        [1, 3, inputSize, inputSize],
      );
      _log('input tensor shape = [1, 3, $inputSize, $inputSize]');

      runOptions = OrtRunOptions();

      outputs = await session.runAsync(
        runOptions,
        {inputName: inputTensor},
      );

      if (outputs == null || outputs.isEmpty) {
        throw Exception('MobileCLIP returned no outputs.');
      }

      _log('outputs length = ${outputs.length}');

      final vector = _extractEmbeddingOutput(outputs, session.outputNames);
      _log('flatten output done: length=${vector.length}');

      if (vector.length != embeddingSize) {
        throw Exception(
          'Invalid embedding length: ${vector.length}. Expected $embeddingSize.',
        );
      }

      final normalized = VectorUtils.l2Normalize(vector);
      _validateEmbedding(normalized);

      final preview = normalized.take(5).map((v) => v.toStringAsFixed(6)).join(', ');
      _log('normalized preview first 5 = [$preview]');
      _log('normalized norm = ${VectorUtils.l2Norm(normalized)}');
      _log('========== EMBEDDING END ==========');
      return normalized;
    } catch (e, stack) {
      _log('========== EMBEDDING ERROR ==========');
      _log('source = $sourceLabel');
      _log('error = $e');
      _log('stack = $stack');
      rethrow;
    } finally {
      try {
        inputTensor?.release();
      } catch (e) {
        _log('inputTensor release error = $e');
      }

      try {
        runOptions?.release();
      } catch (e) {
        _log('runOptions release error = $e');
      }

      if (outputs != null) {
        for (final output in outputs) {
          try {
            output?.release();
          } catch (e) {
            _log('output release error = $e');
          }
        }
      }
    }
  }

  Float32List _preprocessImage(
    Uint8List imageBytes, {
    required MobileClipResizeMode resizeMode,
  }) {
    _log('P1. decodeImage start');
    final decodedRaw = img.decodeImage(imageBytes);
    if (decodedRaw == null) {
      throw Exception('Failed to decode image.');
    }
    _log('P2. decodeImage done: ${decodedRaw.width} x ${decodedRaw.height}');

    // iPhone写真などはEXIFの向き情報を持つ場合がある。
    // これを焼き込まないと、見た目とモデル入力の向きがズレることがある。
    _log('P3. bakeOrientation start');
    final oriented = img.bakeOrientation(decodedRaw);
    _log('P4. bakeOrientation done: ${oriented.width} x ${oriented.height}');

    final img.Image resized;

    if (resizeMode == MobileClipResizeMode.centerCrop) {
      _log('P5. center square crop + resize start');
      resized = img.copyResizeCropSquare(
        oriented,
        size: inputSize,
        interpolation: img.Interpolation.cubic,
      );
    } else {
      // 屋内の場所識別では、画像中央だけでなく壁・床・天井・ドア・掲示物など
      // 周辺情報が効くことが多い。そこで標準では画像全体を256x256へ縮小する。
      _log('P5. full image resize start');
      resized = img.copyResize(
        oriented,
        width: inputSize,
        height: inputSize,
        interpolation: img.Interpolation.cubic,
      );
    }

    _log('P6. resize done: ${resized.width} x ${resized.height}');

    final input = Float32List(1 * 3 * inputSize * inputSize);

    // OpenAI CLIP系の一般的な正規化値。
    // MobileCLIPのONNXがpixel_valuesを期待しているため、RGB + CHW + mean/stdで入れる。
    const mean = <double>[0.48145466, 0.4578275, 0.40821073];
    const std = <double>[0.26862954, 0.26130258, 0.27577711];

    int rIndex = 0;
    int gIndex = inputSize * inputSize;
    int bIndex = inputSize * inputSize * 2;

    _log('P7. RGB -> CHW normalize start');
    for (int y = 0; y < inputSize; y++) {
      for (int x = 0; x < inputSize; x++) {
        final pixel = resized.getPixel(x, y);

        final r = pixel.r.toDouble() / 255.0;
        final g = pixel.g.toDouble() / 255.0;
        final b = pixel.b.toDouble() / 255.0;

        input[rIndex++] = (r - mean[0]) / std[0];
        input[gIndex++] = (g - mean[1]) / std[1];
        input[bIndex++] = (b - mean[2]) / std[2];
      }
    }
    _log('P8. RGB -> CHW normalize done');

    _validateInput(input);
    return input;
  }

  List<double> _extractEmbeddingOutput(
    List<OrtValue?> outputs,
    List<String> outputNames,
  ) {
    // outputNames に image_embeds があるなら、そこを優先して取る。
    final imageEmbedsIndex = outputNames.indexOf('image_embeds');
    if (imageEmbedsIndex >= 0 && imageEmbedsIndex < outputs.length) {
      final output = outputs[imageEmbedsIndex];
      if (output != null) {
        final flattened = _flattenOutput(output.value);
        if (flattened.length == embeddingSize) return flattened;
      }
    }

    // 念のため、全出力を見て512次元のものを探す。
    for (int i = 0; i < outputs.length; i++) {
      final output = outputs[i];
      if (output == null) continue;
      final flattened = _flattenOutput(output.value);
      _log('output[$i] flattened length = ${flattened.length}');
      if (flattened.length == embeddingSize) return flattened;
    }

    throw Exception('Could not find $embeddingSize-dim image embedding output.');
  }

  List<double> _flattenOutput(dynamic value) {
    final result = <double>[];

    void flatten(dynamic v) {
      if (v is List) {
        for (final item in v) {
          flatten(item);
        }
      } else if (v is Float32List) {
        for (final e in v) {
          result.add(e.toDouble());
        }
      } else if (v is Float64List) {
        for (final e in v) {
          result.add(e.toDouble());
        }
      } else if (v is Int32List) {
        for (final e in v) {
          result.add(e.toDouble());
        }
      } else if (v is Int64List) {
        for (final e in v) {
          result.add(e.toDouble());
        }
      } else if (v is num) {
        result.add(v.toDouble());
      } else {
        _log('flatten skipped unsupported type: ${v.runtimeType}');
      }
    }

    flatten(value);
    return result;
  }

  void _validateInput(Float32List input) {
    if (input.length != 1 * 3 * inputSize * inputSize) {
      throw Exception('Invalid input length: ${input.length}');
    }

    for (final v in input) {
      if (v.isNaN || v.isInfinite) {
        throw Exception('Input contains NaN or Infinity.');
      }
    }
  }

  void _validateEmbedding(List<double> vector) {
    if (vector.length != embeddingSize) {
      throw Exception('Invalid embedding length: ${vector.length}');
    }

    for (final v in vector) {
      if (v.isNaN || v.isInfinite) {
        throw Exception('Embedding contains NaN or Infinity.');
      }
    }

    final norm = VectorUtils.l2Norm(vector);
    if ((norm - 1.0).abs() > 1e-4) {
      throw Exception('Embedding is not L2 normalized. norm=$norm');
    }
  }

  void dispose() {
    _log('dispose start');
    _session?.release();
    _session = null;
    _isInitialized = false;
    _log('dispose done');
  }
}
