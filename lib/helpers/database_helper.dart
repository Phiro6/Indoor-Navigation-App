import 'dart:convert';
import 'dart:math' as math;

import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../services/vector_utils.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  static const int expectedVectorLength = 512;
  static const double _eps = 1e-9;

  DatabaseHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('embeddings.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return openDatabase(
      path,
      version: 5,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
    );
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE vectors (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        node_id INTEGER NOT NULL,
        node_name TEXT NOT NULL,
        vector TEXT NOT NULL,
        source_type TEXT NOT NULL,
        source_key TEXT NOT NULL UNIQUE,
        created_at TEXT NOT NULL,
        vector_length INTEGER NOT NULL,
        vector_norm REAL NOT NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_vectors_node_id ON vectors(node_id)',
    );

    await db.execute(
      'CREATE INDEX idx_vectors_source_type ON vectors(source_type)',
    );
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    // 重要：
    // 古いDBには、ダミー特徴量・asset特徴量・前処理が違う特徴量が混ざっている可能性がある。
    // 特徴量の互換性が崩れると類似度検証の邪魔になるため、検証段階では安全に作り直す。
    await db.execute('DROP TABLE IF EXISTS features');
    await db.execute('DROP TABLE IF EXISTS vectors');
    await _createDB(db, newVersion);
  }

  Future<int> insertVector({
    required int nodeId,
    required String nodeName,
    required List<double> vector,
    required String sourceType,
    required String sourceKey,
  }) async {
    final normalizedVector = _normalizeAndValidateVector(vector);
    final norm = _calcNorm(normalizedVector);

    final db = await instance.database;

    final id = await db.insert(
      'vectors',
      {
        'node_id': nodeId,
        'node_name': nodeName,
        'vector': jsonEncode(normalizedVector),
        'source_type': sourceType,
        'source_key': sourceKey,
        'created_at': DateTime.now().toIso8601String(),
        'vector_length': normalizedVector.length,
        'vector_norm': norm,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    print(
      '[DB] insertVector: id=$id '
      'node_id=$nodeId '
      'node_name=$nodeName '
      'source_type=$sourceType '
      'source_key=$sourceKey '
      'length=${normalizedVector.length} '
      'norm=${norm.toStringAsFixed(12)}',
    );

    return id;
  }

  /// ベクトルをDB保存前に必ずL2正規化する。
  ///
  /// MobileCLIP側でも正規化している想定だが、DB側でも正規化しておくことで、
  /// 保存データと検索入力の条件を揃える。
  List<double> _normalizeAndValidateVector(List<double> vector) {
    _validateRawVector(vector);

    final norm = _calcNorm(vector);
    if (norm <= _eps) {
      throw Exception('Vector norm is zero or too small: $norm');
    }

    final normalized = vector.map((v) => v / norm).toList(growable: false);

    final normalizedNorm = _calcNorm(normalized);
    if ((normalizedNorm - 1.0).abs() > 1e-6) {
      throw Exception(
        'Vector normalization failed. norm=$normalizedNorm',
      );
    }

    return normalized;
  }

  void _validateRawVector(List<double> vector) {
    if (vector.length != expectedVectorLength) {
      throw Exception(
        'Invalid vector length: ${vector.length}. '
        'Expected $expectedVectorLength.',
      );
    }

    for (final v in vector) {
      if (v.isNaN || v.isInfinite) {
        throw Exception('Vector contains NaN or Infinity.');
      }
    }
  }

  double _calcNorm(List<double> vector) {
    double sum = 0.0;
    for (final v in vector) {
      sum += v * v;
    }
    return math.sqrt(sum);
  }

  Future<List<Map<String, dynamic>>> fetchAllVectors({
    bool cameraOnly = true,
  }) async {
    final db = await instance.database;

    return db.query(
      'vectors',
      where: cameraOnly ? 'source_type = ?' : null,
      whereArgs: cameraOnly ? ['camera'] : null,
      orderBy: 'created_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> fetchVectorsByNodeId(
    int nodeId, {
    bool cameraOnly = true,
  }) async {
    final db = await instance.database;

    return db.query(
      'vectors',
      where: cameraOnly ? 'node_id = ? AND source_type = ?' : 'node_id = ?',
      whereArgs: cameraOnly ? [nodeId, 'camera'] : [nodeId],
      orderBy: 'created_at DESC',
    );
  }

  Future<int> deleteVectorById(int vectorId) async {
    final db = await instance.database;

    return db.delete(
      'vectors',
      where: 'id = ?',
      whereArgs: [vectorId],
    );
  }

  Future<int> countVectors({bool cameraOnly = false}) async {
    final db = await instance.database;

    final result = await db.rawQuery(
      cameraOnly
          ? 'SELECT COUNT(*) as count FROM vectors WHERE source_type = ?'
          : 'SELECT COUNT(*) as count FROM vectors',
      cameraOnly ? ['camera'] : null,
    );

    return Sqflite.firstIntValue(result) ?? 0;
  }

  Future<bool> existsSourceKey(String sourceKey) async {
    final db = await instance.database;

    final result = await db.query(
      'vectors',
      columns: ['id'],
      where: 'source_key = ?',
      whereArgs: [sourceKey],
      limit: 1,
    );

    return result.isNotEmpty;
  }

  List<double> decodeVector(String vectorText) {
    final decoded = jsonDecode(vectorText);

    if (decoded is! List) {
      throw Exception('decodeVector failed: JSON is not List.');
    }

    final vector = decoded.map((e) {
      if (e is! num) {
        throw Exception('decodeVector failed: element is not num: $e');
      }
      return e.toDouble();
    }).toList(growable: false);

    _validateRawVector(vector);

    return vector;
  }

  /// 現在地推定。
  ///
  /// 注意：
  /// 推定結果は node_id ごとの Top-K 平均で決める。
  ///
  /// ただし検証用に、DB内の最も近い特徴量1件のランキングも必ずログ出力する。
  /// 未登録ノードに1件だけdebug登録して検証すれば、平均方式のままでも score=1.0 を確認できる。
  Future<ClosestNodeResult?> findClosestNode(
    List<double> inputVector, {
    bool cameraOnly = true,
  }) async {
    final normalizedInput = _normalizeAndValidateVector(inputVector);

    final rows = await fetchAllVectors(cameraOnly: cameraOnly);
    if (rows.isEmpty) {
      print('[DB] findClosestNode: DB is empty. cameraOnly=$cameraOnly');
      return null;
    }

    print('[DB] findClosestNode: start');
    print('[DB] mode = best-1 by node');
    print('[DB] cameraOnly = $cameraOnly');
    print('[DB] input length = ${normalizedInput.length}');
    print('[DB] input norm = ${_calcNorm(normalizedInput).toStringAsFixed(12)}');
    print('[DB] DB rows = ${rows.length}');

    final scoreLogs = <Map<String, dynamic>>[];

    for (final row in rows) {
      final vectorText = row['vector'] as String;
      final savedVector = decodeVector(vectorText);

      final savedNorm = _calcNorm(savedVector);
      if ((savedNorm - 1.0).abs() > 1e-4) {
        print(
          '[DB] warning: saved vector norm is not 1.0 '
          'id=${row['id']} norm=$savedNorm',
        );
      }

      final score = VectorUtils.cosineSimilarity(
        normalizedInput,
        savedVector,
      );

      if (score.isNaN || score.isInfinite) {
        throw Exception(
          'Invalid cosine score. id=${row['id']} score=$score',
        );
      }

      scoreLogs.add({
        'id': row['id'],
        'node_id': row['node_id'],
        'node_name': row['node_name'],
        'source_type': row['source_type'],
        'source_key': row['source_key'],
        'score': score,
      });
    }

    if (scoreLogs.isEmpty) {
      print('[DB] findClosestNode: no comparable vectors.');
      return null;
    }

    scoreLogs.sort(
      (a, b) => (b['score'] as double).compareTo(a['score'] as double),
    );

    print('===== Similarity Top 10 by Vector =====');
    for (final s in scoreLogs.take(10)) {
      final score = s['score'] as double;
      print(
        'score=${score.toStringAsFixed(6)} '
        'id=${s['id']} '
        'node_id=${s['node_id']} '
        'node_name=${s['node_name']} '
        'type=${s['source_type']} '
        'key=${s['source_key']}',
      );
    }
    print('=======================================');

    final nodeRanking = _buildNodeBest1Ranking(scoreLogs);

    if (nodeRanking.isEmpty) {
      print('[DB] findClosestNode: nodeRanking is empty.');
      return null;
    }

    final bestNode = nodeRanking.first;
    final secondNode = nodeRanking.length >= 2 ? nodeRanking[1] : null;

    final bestScore = bestNode['best_score'] as double;
    final bestNodeId = bestNode['node_id'] as int;
    final bestNodeName = bestNode['node_name'] as String;
    final bestVectorId = bestNode['best_vector_id'] as int;

    final secondScore = secondNode == null
        ? null
        : secondNode['best_score'] as double;
    final scoreMargin = secondScore == null ? null : bestScore - secondScore;

    print('===== Best-1 Decision Summary =====');
    print(
      'best node_id=$bestNodeId '
      'node_name=$bestNodeName '
      'score=${bestScore.toStringAsFixed(12)} '
      'vectorId=$bestVectorId '
      'sourceKey=${bestNode['source_key']} '
      'registered=${bestNode['total_count']}',
    );

    if (secondNode == null) {
      print('second = none');
    } else {
      print(
        'second node_id=${secondNode['node_id']} '
        'node_name=${secondNode['node_name']} '
        'score=${secondScore!.toStringAsFixed(12)} '
        'margin=${scoreMargin!.toStringAsFixed(12)}',
      );
    }

    // まだ固定値ではなくログ用。実験結果を見てあとで調整する。
    const weakScoreThreshold = 0.60;
    const confidentScoreThreshold = 0.75;
    const marginThreshold = 0.08;

    if (bestScore < weakScoreThreshold) {
      print(
        '[DB] decision warning: score is low. '
        'bestScore=${bestScore.toStringAsFixed(6)} '
        '< $weakScoreThreshold. '
        'This prediction may be unreliable.',
      );
    } else if (bestScore >= confidentScoreThreshold &&
        (scoreMargin == null || scoreMargin >= marginThreshold)) {
      print(
        '[DB] decision confidence: high. '
        'score=${bestScore.toStringAsFixed(6)} '
        'margin=${scoreMargin?.toStringAsFixed(6) ?? 'none'}',
      );
    } else {
      print(
        '[DB] decision confidence: medium/ambiguous. '
        'score=${bestScore.toStringAsFixed(6)} '
        'margin=${scoreMargin?.toStringAsFixed(6) ?? 'none'}',
      );
    }

    print('===================================');

    return ClosestNodeResult(
      nodeId: bestNodeId,
      nodeName: bestNodeName,
      score: bestScore,
      comparedCount: scoreLogs.length,
      vectorId: bestVectorId,
      sourceType: bestNode['source_type'] as String,
      sourceKey: bestNode['source_key'] as String,
    );
  }

  List<Map<String, dynamic>> _buildNodeBest1Ranking(
    List<Map<String, dynamic>> scoreLogs,
  ) {
    final nodeBestMap = <int, Map<String, dynamic>>{};
    final nodeCountMap = <int, int>{};

    for (final s in scoreLogs) {
      final nodeId = s['node_id'] as int;
      nodeCountMap[nodeId] = (nodeCountMap[nodeId] ?? 0) + 1;

      final currentBest = nodeBestMap[nodeId];
      if (currentBest == null ||
          (s['score'] as double) > (currentBest['score'] as double)) {
        nodeBestMap[nodeId] = s;
      }
    }

    final nodeRanking = <Map<String, dynamic>>[];

    for (final entry in nodeBestMap.entries) {
      final best = entry.value;
      nodeRanking.add({
        'node_id': entry.key,
        'node_name': best['node_name'],
        'best_score': best['score'],
        'best_vector_id': best['id'],
        'source_type': best['source_type'],
        'source_key': best['source_key'],
        'total_count': nodeCountMap[entry.key] ?? 0,
      });
    }

    nodeRanking.sort(
      (a, b) =>
          (b['best_score'] as double).compareTo(a['best_score'] as double),
    );

    print('===== Similarity Top Nodes by Best-1 =====');
    for (final node in nodeRanking.take(10)) {
      final best = node['best_score'] as double;
      print(
        'best=${best.toStringAsFixed(6)} '
        'node_id=${node['node_id']} '
        'node_name=${node['node_name']} '
        'vectorId=${node['best_vector_id']} '
        'registered=${node['total_count']}',
      );
    }
    print('==========================================');

    return nodeRanking;
  }

  /// DB保存・復元・類似度計算の検証用。
  ///
  /// 期待値：
  /// - restored cosine が 1.000000 に近い
  /// - findClosestNode の score も 1.000000 に近い
  Future<void> debugInsertAndSearchSameVector({
    required int nodeId,
    required String nodeName,
    required List<double> vector,
    String sourceType = 'camera',
  }) async {
    final sourceKey =
        'debug:${nodeId}:${DateTime.now().microsecondsSinceEpoch}';

    final normalized = _normalizeAndValidateVector(vector);

    final insertedId = await insertVector(
      nodeId: nodeId,
      nodeName: nodeName,
      vector: normalized,
      sourceType: sourceType,
      sourceKey: sourceKey,
    );

    final db = await instance.database;
    final rows = await db.query(
      'vectors',
      where: 'id = ?',
      whereArgs: [insertedId],
      limit: 1,
    );

    if (rows.isEmpty) {
      throw Exception('[DB DEBUG] inserted row not found. id=$insertedId');
    }

    final restored = decodeVector(rows.first['vector'] as String);
    final restoredScore = VectorUtils.cosineSimilarity(normalized, restored);

    print('===== DB DEBUG: Insert And Restore Same Vector =====');
    print('insertedId = $insertedId');
    print('restored length = ${restored.length}');
    print('restored norm = ${_calcNorm(restored).toStringAsFixed(12)}');
    print('restored cosine = ${restoredScore.toStringAsFixed(12)}');
    print('===================================================');

    final result = await findClosestNode(normalized, cameraOnly: sourceType == 'camera');

    print('===== DB DEBUG: Search Same Vector =====');
    if (result == null) {
      print('result = null');
    } else {
      print('result nodeId = ${result.nodeId}');
      print('result nodeName = ${result.nodeName}');
      print('result vectorId = ${result.vectorId}');
      print('result score = ${result.score.toStringAsFixed(12)}');
    }
    print('========================================');
  }

  Future<void> deleteAllVectors() async {
    final db = await instance.database;
    await db.delete('vectors');
    print('[DB] deleteAllVectors: done');
  }

  Future<void> deleteVectorsBySourceType(String sourceType) async {
    final db = await instance.database;
    final count = await db.delete(
      'vectors',
      where: 'source_type = ?',
      whereArgs: [sourceType],
    );
    print('[DB] deleteVectorsBySourceType: sourceType=$sourceType count=$count');
  }

  Future<void> close() async {
    final db = _database;
    if (db != null) {
      await db.close();
      _database = null;
    }
  }
}

class ClosestNodeResult {
  final int nodeId;
  final String nodeName;
  final double score;
  final int comparedCount;

  /// どの保存済み特徴量が一番近かったかを確認するための情報。
  final int? vectorId;
  final String? sourceType;
  final String? sourceKey;

  ClosestNodeResult({
    required this.nodeId,
    required this.nodeName,
    required this.score,
    required this.comparedCount,
    this.vectorId,
    this.sourceType,
    this.sourceKey,
  });
}
