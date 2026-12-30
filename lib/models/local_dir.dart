class LocalDir {
  final String cat;
  final int n;
  final String name;
  final List<LocalDir> kids;
  const LocalDir({required this.cat, required this.n, this.name = '', this.kids = const []});

  factory LocalDir.fromJson(Map<String, dynamic> j) => LocalDir(
        cat: '${j['cat'] ?? ''}',
        n: int.tryParse('${j['n'] ?? 0}') ?? 0,
        name: '${j['name'] ?? j['cat'] ?? ''}',
        kids: (j['kids'] is List)
            ? (j['kids'] as List)
                .whereType<Map>()
                .map((e) => LocalDir.fromJson(e.cast<String, dynamic>()))
                .toList()
            : const [],
      );
}
