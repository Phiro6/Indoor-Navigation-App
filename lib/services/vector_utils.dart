import 'dart:math' as math;

class VectorUtils {
  static double cosineSimilarity(
    List<double> a,
    List<double> b,
  ) {
    if (a.isEmpty || b.isEmpty) {
      throw ArgumentError('cosineSimilarity: vectors must not be empty.');
    }
    if (a.length != b.length) {
      throw ArgumentError(
        'cosineSimilarity: vector length mismatch. '
        'a.length=${a.length}, b.length=${b.length}',
      );
    }

    double dot = 0.0;
    double normA2 = 0.0;
    double normB2 = 0.0;

    for (int i = 0; i < a.length; i++) {
      final av = a[i];
      final bv = b[i];

      if (av.isNaN || av.isInfinite || bv.isNaN || bv.isInfinite) {
        throw ArgumentError('cosineSimilarity: vector contains NaN or Infinity.');
      }

      dot += av * bv;
      normA2 += av * av;
      normB2 += bv * bv;
    }

    if (normA2 == 0.0 || normB2 == 0.0) {
      throw ArgumentError('cosineSimilarity: vector norm must not be zero.');
    }

    final sim = dot / (math.sqrt(normA2) * math.sqrt(normB2));

    // 浮動小数点誤差で 1.0000000002 などになることがあるため丸める。
    if (sim > 1.0 && sim < 1.0 + 1e-9) return 1.0;
    if (sim < -1.0 && sim > -1.0 - 1e-9) return -1.0;

    return sim;
  }

  static double l2Norm(List<double> vector) {
    if (vector.isEmpty) {
      throw ArgumentError('l2Norm: vector must not be empty.');
    }

    double sum = 0.0;
    for (final v in vector) {
      if (v.isNaN || v.isInfinite) {
        throw ArgumentError('l2Norm: vector contains NaN or Infinity.');
      }
      sum += v * v;
    }

    return math.sqrt(sum);
  }

  static List<double> l2Normalize(List<double> vector) {
    final norm = l2Norm(vector);
    if (norm == 0.0) {
      throw ArgumentError('l2Normalize: vector norm must not be zero.');
    }

    return vector.map((v) => v / norm).toList(growable: false);
  }

  static double maxAbsDiff(List<double> a, List<double> b) {
    if (a.length != b.length) {
      throw ArgumentError(
        'maxAbsDiff: vector length mismatch. '
        'a.length=${a.length}, b.length=${b.length}',
      );
    }

    double maxDiff = 0.0;
    for (int i = 0; i < a.length; i++) {
      final diff = (a[i] - b[i]).abs();
      if (diff > maxDiff) maxDiff = diff;
    }
    return maxDiff;
  }
}
