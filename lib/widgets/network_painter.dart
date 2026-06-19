import 'package:flutter/material.dart';
import 'dart:math';
import '../models/node.dart';

class NetworkPainter extends CustomPainter {
  final Map<int, Node> nodes;
  final int? startNodeId;
  final int? endNodeId;
  final List<int> path;
  final int? highlightedNodeId; // ★追加：カメラ判定で一番近かったノードのID

  NetworkPainter({
    required this.nodes,
    required this.startNodeId,
    required this.endNodeId,
    required this.path,
    this.highlightedNodeId, // ★追加：オプショナル引数として受け取る
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (nodes.isEmpty) return;

    double minX = nodes.values.map((e) => e.x).reduce(min);
    double maxX = nodes.values.map((e) => e.x).reduce(max);
    double minY = nodes.values.map((e) => e.y).reduce(min);
    double maxY = nodes.values.map((e) => e.y).reduce(max);

    double graphWidth = maxX - minX == 0 ? 1 : maxX - minX;
    double graphHeight = maxY - minY == 0 ? 1 : maxY - minY;

    const double padding = 40.0;
    double drawWidth = size.width - padding * 2;
    double drawHeight = size.height - padding * 2;

    double scale = min(drawWidth / graphWidth, drawHeight / graphHeight);

    double offsetX =
        padding + (drawWidth - graphWidth * scale) / 2 - minX * scale;
    double offsetY =
        padding + (drawHeight - graphHeight * scale) / 2 - minY * scale;

    Offset toScreen(double x, double y) {
      return Offset(x * scale + offsetX, y * scale + offsetY);
    }

    // 通常エッジ
    final edgePaint = Paint()
      ..color = Colors.grey.shade400
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    for (var node in nodes.values) {
      final p1 = toScreen(node.x, node.y);

      for (int neighborId in node.neighbors) {
        final neighbor = nodes[neighborId];
        if (neighbor == null) continue;

        final p2 = toScreen(neighbor.x, neighbor.y);
        canvas.drawLine(p1, p2, edgePaint);
      }
    }

    // 最短経路の赤線
    final pathEdgePaint = Paint()
      ..color = Colors.red
      ..strokeWidth = 7
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    if (path.length >= 2) {
      for (int i = 0; i < path.length - 1; i++) {
        final a = nodes[path[i]];
        final b = nodes[path[i + 1]];

        if (a == null || b == null) continue;

        final p1 = toScreen(a.x, a.y);
        final p2 = toScreen(b.x, b.y);

        canvas.drawLine(p1, p2, pathEdgePaint);
      }
    }

    // ノード描画
    for (var node in nodes.values) {
      final pos = toScreen(node.x, node.y);

      Color nodeColor = Colors.blue;
      double radius = 8.0;

      // 条件の優先度に応じて色とサイズを決定
      if (path.contains(node.id)) {
        nodeColor = Colors.yellow;
        radius = 10.0;
      }

      if (node.id == startNodeId) {
        nodeColor = Colors.green;
        radius = 12.0;
      } else if (node.id == endNodeId) {
        nodeColor = Colors.red;
        radius = 12.0;
      }

      // ★追加：カメラで現在地特定（一番近い）されたノードの強調表示
      // 始点・目的地設定より目立たせたい場合は優先度を上に、
      // 始点・目的地の色を上書きしたくない場合は、他のノード（青や黄）の時だけ適用するなど調整可能です。
      bool isHighlighted = (node.id == highlightedNodeId);

      // 外枠の描画（特定されたノードは外枠を太くするか、色を変える）
      canvas.drawCircle(
        pos,
        radius + (isHighlighted ? 4.0 : 2.0), // 特定ノードは枠を少し太く
        Paint()..color = isHighlighted ? Colors.purple : Colors.black, // 特定ノードの枠は紫色に
      );

      // 中身の描画
      canvas.drawCircle(
        pos,
        radius,
        Paint()..color = isHighlighted ? Colors.deepPurpleAccent : nodeColor, // 特定ノードの中身は鮮やかな紫色に
      );

      // テキスト描画（特定されたノードは文字を太字にするなど）
      final textPainter = TextPainter(
        text: TextSpan(
          text: '${node.id}: ${node.name}',
          style: TextStyle(
            color: Colors.black,
            fontSize: 10,
            fontWeight: isHighlighted ? FontWeight.bold : FontWeight.normal, // 特定時は太字
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      textPainter.paint(canvas, Offset(pos.dx + 12, pos.dy - 8));
    }
  }

  @override
  bool shouldRepaint(covariant NetworkPainter oldDelegate) {
    // ★修整：highlightedNodeId が変更された時も再描画するように条件を追加
    return oldDelegate.nodes != nodes ||
        oldDelegate.startNodeId != startNodeId ||
        oldDelegate.endNodeId != endNodeId ||
        oldDelegate.path != path ||
        oldDelegate.highlightedNodeId != highlightedNodeId;
  }
}