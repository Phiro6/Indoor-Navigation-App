class Node {
  final int id;
  final String name;
  final double x;
  final double y;
  final List<int> neighbors;
  final String imageName;

  Node({
    required this.id,
    required this.name,
    required this.x,
    required this.y,
    required this.neighbors,
    required this.imageName,
  });

  factory Node.fromCsv(String line) {
    final parts = line.trim().split(',');

    if (parts.length < 6) {
      throw FormatException('Invalid CSV line: $line');
    }

    final id = int.parse(parts[0].trim());
    final name = parts[1].trim();
    final x = double.parse(parts[2].trim());
    final y = double.parse(parts[3].trim());

    final neighborText = parts[4].trim();

    final neighbors = neighborText.isEmpty
        ? <int>[]
        : neighborText
            .split(RegExp(r'[:;]'))
            .where((e) => e.trim().isNotEmpty)
            .map((e) => int.parse(e.trim()))
            .toList();

    final imageName = parts[5].trim();

    return Node(
      id: id,
      name: name,
      x: x,
      y: y,
      neighbors: neighbors,
      imageName: imageName,
    );
  }
}