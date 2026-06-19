import 'dart:io';
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../helpers/database_helper.dart';
import '../models/node.dart';
import '../services/mobileclip_service.dart';
import '../widgets/network_painter.dart';
import 'simple_camera_page.dart';

class MainMapPage extends StatefulWidget {
  const MainMapPage({super.key});

  @override
  State<MainMapPage> createState() => _MainMapPageState();
}

class _MainMapPageState extends State<MainMapPage> {
  Map<int, Node> nodes = {};
  Node? selectedNode;

  int? startNodeId;
  int? endNodeId;
  List<int> shortestPath = [];
  int? highlightedNodeId;

  String? currentLocationName;
  double? currentLocationScore;

  bool isInitializingFeatures = false;
  int initializedFeatureCount = 0;

  final MobileClipService mobileClipService = MobileClipService();
  final DatabaseHelper db = DatabaseHelper.instance;

  @override
  void initState() {
    super.initState();
    _loadGraphData();
  }

  @override
  void dispose() {
    mobileClipService.dispose();
    super.dispose();
  }

  Future<void> _loadGraphData() async {
    try {
      final csv = await rootBundle.loadString('assets/graph.csv');
      final lines = csv
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .toList();

      final Map<int, Node> loadedNodes = {};

      for (final line in lines) {
        try {
          final node = Node.fromCsv(line);
          loadedNodes[node.id] = node;
        } catch (e) {
          debugPrint('CSV行の読み込み失敗: $line / $e');
        }
      }

      if (!mounted) return;

      setState(() {
        nodes = loadedNodes;
      });

      debugPrint('Loaded nodes count: ${nodes.length}');

      // 起動時にassets/imagesを全部MobileCLIP推論すると重すぎるため、
      // 初期特徴量の自動登録は行わない。
      // 特徴量は、ノードを選んでカメラ撮影したときだけ登録する。
      final total = await db.countVectors();
      if (!mounted) return;
      setState(() {
        initializedFeatureCount = total;
        isInitializingFeatures = false;
      });
    } catch (e) {
      debugPrint('CSV読み込み失敗: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('graph.csvの読み込みに失敗しました: $e')),
      );
    }
  }

  Future<void> _initializeAssetFeatures() async {
    if (nodes.isEmpty) return;

    setState(() {
      isInitializingFeatures = true;
      initializedFeatureCount = 0;
    });

    int addedCount = 0;
    int skippedCount = 0;
    int failedCount = 0;

    for (final node in nodes.values) {
      final assetPath = 'assets/images/${node.imageName}';
      final sourceKey = 'asset:${node.id}:${node.imageName}';

      try {
        final exists = await db.existsSourceKey(sourceKey);
        if (exists) {
          skippedCount++;
          continue;
        }

        final embedding = await mobileClipService.extractEmbeddingFromAsset(
          assetPath,
        );

        final insertedId = await db.insertVector(
          nodeId: node.id,
          nodeName: node.name,
          vector: embedding,
          sourceType: 'asset',
          sourceKey: sourceKey,
        );

        if (insertedId > 0) {
          addedCount++;
          debugPrint('初期特徴量登録: ${node.name} / $assetPath / id=$insertedId');
        } else {
          skippedCount++;
          debugPrint('初期特徴量スキップ: ${node.name} / $assetPath');
        }
      } catch (e) {
        failedCount++;
        debugPrint('初期特徴量登録失敗: ${node.name} / $assetPath / $e');
      }
    }

    final total = await db.countVectors();

    if (!mounted) return;

    setState(() {
      isInitializingFeatures = false;
      initializedFeatureCount = total;
    });

    debugPrint(
      '特徴量DB件数: $total / 追加: $addedCount / スキップ: $skippedCount / 失敗: $failedCount',
    );

    if (failedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '一部の初期特徴量登録に失敗しました（失敗: $failedCount件）。Debug Consoleを確認してください。',
          ),
        ),
      );
    }
  }

  Offset _nodeToScreen(Node node, Size size) {
    final minX = nodes.values.map((e) => e.x).reduce(min);
    final maxX = nodes.values.map((e) => e.x).reduce(max);
    final minY = nodes.values.map((e) => e.y).reduce(min);
    final maxY = nodes.values.map((e) => e.y).reduce(max);

    final graphWidth = maxX - minX == 0 ? 1 : maxX - minX;
    final graphHeight = maxY - minY == 0 ? 1 : maxY - minY;

    const padding = 40.0;
    final drawWidth = size.width - padding * 2;
    final drawHeight = size.height - padding * 2;

    final scale = min(drawWidth / graphWidth, drawHeight / graphHeight);

    final offsetX = padding + (drawWidth - graphWidth * scale) / 2 - minX * scale;
    final offsetY = padding + (drawHeight - graphHeight * scale) / 2 - minY * scale;

    return Offset(
      node.x * scale + offsetX,
      node.y * scale + offsetY,
    );
  }

  Node? _hitTestNodes(Offset localPosition, Size size) {
    if (nodes.isEmpty) return null;

    Node? nearestNode;
    double nearestDistance = double.infinity;

    for (final node in nodes.values) {
      final pos = _nodeToScreen(node, size);
      final distance = (localPosition - pos).distance;

      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestNode = node;
      }
    }

    if (nearestDistance <= 28) return nearestNode;
    return null;
  }

  double _distance(Node a, Node b) {
    final dx = a.x - b.x;
    final dy = a.y - b.y;
    return sqrt(dx * dx + dy * dy);
  }

  List<int> _findShortestPath(int startId, int goalId) {
    final openSet = <int>{startId};
    final cameFrom = <int, int>{};
    final gScore = <int, double>{};
    final fScore = <int, double>{};

    for (final id in nodes.keys) {
      gScore[id] = double.infinity;
      fScore[id] = double.infinity;
    }

    gScore[startId] = 0;
    fScore[startId] = _distance(nodes[startId]!, nodes[goalId]!);

    while (openSet.isNotEmpty) {
      final current = openSet.reduce((a, b) {
        return fScore[a]! < fScore[b]! ? a : b;
      });

      if (current == goalId) {
        final path = <int>[current];
        var temp = current;

        while (cameFrom.containsKey(temp)) {
          temp = cameFrom[temp]!;
          path.insert(0, temp);
        }

        return path;
      }

      openSet.remove(current);

      final currentNode = nodes[current];
      if (currentNode == null) continue;

      for (final neighborId in currentNode.neighbors) {
        final neighborNode = nodes[neighborId];
        if (neighborNode == null) continue;

        final tentativeGScore = gScore[current]! + _distance(currentNode, neighborNode);

        if (tentativeGScore < gScore[neighborId]!) {
          cameFrom[neighborId] = current;
          gScore[neighborId] = tentativeGScore;
          fScore[neighborId] = tentativeGScore + _distance(neighborNode, nodes[goalId]!);
          openSet.add(neighborId);
        }
      }
    }

    return [];
  }

  void _checkAndFindPath() {
    if (startNodeId != null && endNodeId != null) {
      final result = _findShortestPath(startNodeId!, endNodeId!);
      setState(() {
        shortestPath = result;
      });
    }
  }

  Future<XFile?> _openCamera(String title) async {
    final cameras = await availableCameras();

    if (!mounted) return null;

    if (cameras.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('使用できるカメラがありません')),
      );
      return null;
    }

    final XFile? imageFile = await Navigator.push<XFile>(
      context,
      MaterialPageRoute(
        builder: (context) => SimpleCameraPage(
          camera: cameras.first,
          title: title,
        ),
      ),
    );

    return imageFile;
  }

  Future<void> _detectCurrentLocation(String imagePath) async {
    try {
      final embedding = await mobileClipService.extractEmbeddingFromFilePath(
        imagePath,
      );

      final result = await db.findClosestNode(embedding);

      if (!mounted) return;

      if (result == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('登録済みの特徴量がありません。')),
        );
        return;
      }

      final node = nodes[result.nodeId];

      setState(() {
        highlightedNodeId = result.nodeId;
        startNodeId = result.nodeId;
        selectedNode = node;
        currentLocationName = result.nodeName;
        currentLocationScore = result.score;
      });

      _checkAndFindPath();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '現在地を ${result.nodeName} と判定しました（類似度: ${(result.score * 100).toStringAsFixed(1)}% / 比較: ${result.comparedCount}件）',
          ),
        ),
      );
    } catch (e) {
      debugPrint('現在地推定失敗: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('現在地推定に失敗しました: $e')),
      );
    }
  }

  Future<void> _registerFeatureVector(XFile image) async {
    final targetNode = selectedNode;
    if (targetNode == null) return;

    try {
      final embedding = await mobileClipService.extractEmbeddingFromFilePath(
        image.path,
      );

      final sourceKey = 'camera:${targetNode.id}:${DateTime.now().millisecondsSinceEpoch}';

      final newId = await db.insertVector(
        nodeId: targetNode.id,
        nodeName: targetNode.name,
        vector: embedding,
        sourceType: 'camera',
        sourceKey: sourceKey,
      );

      final total = await db.countVectors();

      if (!mounted) return;

      setState(() {
        initializedFeatureCount = total;
      });

      if (newId <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${targetNode.name} の特徴量は重複のため保存されませんでした')),
        );
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${targetNode.name} の特徴量を登録しました（ID: $newId / 合計: $total件）'),
        ),
      );
    } catch (e) {
      debugPrint('特徴量登録失敗: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('特徴量登録に失敗しました: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusText = isInitializingFeatures
        ? '初期特徴量を登録中...'
        : '登録済み特徴量: $initializedFeatureCount 件';

    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Indoor Navigation'),
        actions: [
          IconButton(
            icon: const Icon(Icons.linked_camera),
            tooltip: '現在地を推定',
            onPressed: () async {
              final XFile? imageFile = await _openCamera('現在地特定用の撮影');
              if (imageFile != null) {
                await _detectCurrentLocation(imageFile.path);
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete),
            tooltip: '特徴量をリセット',
            onPressed: () async {
              await db.deleteAllVectors();

              if (!mounted) return;

              setState(() {
                initializedFeatureCount = 0;
                currentLocationName = null;
                currentLocationScore = null;
                highlightedNodeId = null;
              });

              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('特徴量をリセットしました')),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: Colors.grey[100],
            padding: const EdgeInsets.symmetric(
              vertical: 6,
              horizontal: 12,
            ),
            child: Text(
              statusText,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            flex: 1,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final mapSize = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );

                return GestureDetector(
                  onTapUp: (details) {
                    final tapped = _hitTestNodes(
                      details.localPosition,
                      mapSize,
                    );

                    if (tapped != null) {
                      setState(() {
                        selectedNode = tapped;
                      });
                    }
                  },
                  child: Container(
                    color: Colors.white,
                    width: double.infinity,
                    height: double.infinity,
                    child: CustomPaint(
                      painter: NetworkPainter(
                        nodes: nodes,
                        startNodeId: startNodeId,
                        endNodeId: endNodeId,
                        path: shortestPath,
                        highlightedNodeId: highlightedNodeId,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const Divider(height: 1, color: Colors.grey),
          Expanded(
            flex: 1,
            child: Container(
              color: Colors.grey[50],
              padding: const EdgeInsets.all(16),
              width: double.infinity,
              child: selectedNode == null
                  ? const Center(
                      child: Text('ノードをタップすると詳細が表示されます'),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          Text(
                            selectedNode!.name,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'ID: ${selectedNode!.id} | 座標: (${selectedNode!.x.toInt()}, ${selectedNode!.y.toInt()})',
                            style: const TextStyle(
                              fontSize: 13,
                              color: Colors.grey,
                            ),
                          ),
                          if (currentLocationName != null && highlightedNodeId == selectedNode!.id) ...[
                            const SizedBox(height: 4),
                            Text(
                              '現在地判定: $currentLocationName | 類似度: ${(currentLocationScore! * 100).toStringAsFixed(1)}%',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.deepPurple,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.asset(
                              'assets/images/${selectedNode!.imageName}',
                              width: 240,
                              height: 150,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) {
                                return Container(
                                  width: 240,
                                  height: 150,
                                  color: Colors.grey[300],
                                  alignment: Alignment.center,
                                  child: const Text('画像を表示できません'),
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text('画像ファイル: ${selectedNode!.imageName}'),
                          const SizedBox(height: 16),
                          SizedBox(
                            width: 220,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue,
                              ),
                              icon: const Icon(
                                Icons.add_a_photo,
                                color: Colors.white,
                              ),
                              label: const Text(
                                '特徴量を登録する',
                                style: TextStyle(color: Colors.white),
                              ),
                              onPressed: () async {
                                final XFile? newImage = await _openCamera(
                                  '${selectedNode!.name} の新規特徴量登録',
                                );

                                if (newImage != null && mounted) {
                                  _showRegisterConfirmationDialog(newImage);
                                }
                              },
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: 220,
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.manage_search),
                              label: const Text('特徴量を管理する'),
                              onPressed: () async {
                                await _showFeatureManagementDialog();
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              ElevatedButton(
                                onPressed: () {
                                  setState(() {
                                    startNodeId = selectedNode!.id;
                                  });
                                  _checkAndFindPath();
                                },
                                child: const Text('始点にする'),
                              ),
                              const SizedBox(width: 16),
                              ElevatedButton(
                                onPressed: () {
                                  setState(() {
                                    endNodeId = selectedNode!.id;
                                  });
                                  _checkAndFindPath();
                                },
                                child: const Text('目的地にする'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (startNodeId != null)
                            Text('始点: ${nodes[startNodeId]?.name ?? startNodeId}'),
                          if (endNodeId != null)
                            Text('目的地: ${nodes[endNodeId]?.name ?? endNodeId}'),
                          if (shortestPath.isNotEmpty)
                            Text('経路: ${shortestPath.join(" → ")}'),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  void _showRegisterConfirmationDialog(XFile image) {
    final targetNode = selectedNode;
    if (targetNode == null) return;

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('この画像を登録しますか？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.file(
                File(image.path),
                height: 200,
                fit: BoxFit.cover,
              ),
              const SizedBox(height: 12),
              Text('対象ノード: ${targetNode.name}'),
              const Text('このノードの新しい特徴ベクトルとしてDBに保存します。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('キャンセル'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(context);
                await _registerFeatureVector(image);
              },
              child: const Text('登録する'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showFeatureManagementDialog() async {
    final targetNode = selectedNode;
    if (targetNode == null) return;

    final vectors = await db.fetchVectorsByNodeId(targetNode.id);

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text('${targetNode.name} の特徴量管理'),
          content: SizedBox(
            width: double.maxFinite,
            child: vectors.isEmpty
                ? const Text('このノードには登録された特徴量がありません。')
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: vectors.length,
                    itemBuilder: (context, index) {
                      final vector = vectors[index];
                      final int vectorId = vector['id'] as int;
                      final String sourceType = vector['source_type'] as String;
                      final String createdAt = vector['created_at'] as String;
                      final int vectorLength = vector['vector_length'] as int? ?? 0;
                      final double vectorNorm = (vector['vector_norm'] as num?)?.toDouble() ?? 0.0;

                      return ListTile(
                        dense: true,
                        title: Text('特徴量ID: $vectorId'),
                        subtitle: Text(
                          '種類: $sourceType\n作成: $createdAt\n次元: $vectorLength / ノルム: ${vectorNorm.toStringAsFixed(4)}',
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () async {
                            await db.deleteVectorById(vectorId);
                            final total = await db.countVectors();

                            if (!mounted) return;

                            setState(() {
                              initializedFeatureCount = total;
                            });

                            Navigator.pop(context);

                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('特徴量ID: $vectorId を削除しました'),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        );
      },
    );
  }
}
