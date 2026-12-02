import 'dart:io';

import 'package:path/path.dart' as p;

/// One parking pack per borough. The letter matches `backend/etl/ingest_and_parse.py --borough`.
/// The navigation graph numbers boroughs 1 Manhattan, 2 Bronx, 3 Brooklyn, 4 Queens, 5 Staten Island.
class PackRegistry {
  const PackRegistry(this.dir);

  /// Folder that holds the pack files (the databases folder).
  final String dir;

  static const bronx = 'B';
  static const letters = ['B', 'M', 'K', 'Q', 'R'];
  static const fileNames = {
    'B': 'bronx_curbs_seed.db',
    'M': 'manhattan_curbs_seed.db',
    'K': 'brooklyn_curbs_seed.db',
    'Q': 'queens_curbs_seed.db',
    'R': 'staten_island_curbs_seed.db',
  };
  static const names = {'B': 'The Bronx', 'M': 'Manhattan', 'K': 'Brooklyn', 'Q': 'Queens', 'R': 'Staten Island'};

  /// Pack letter for a graph borough number (1..5), or null for anything else.
  static String? letterForGraphBorough(int boro) => switch (boro) { 1 => 'M', 2 => 'B', 3 => 'K', 4 => 'Q', 5 => 'R', _ => null };

  String pathFor(String letter) => p.join(dir, fileNames[letter]!);

  bool isInstalled(String letter) => fileNames.containsKey(letter) && File(pathFor(letter)).existsSync();

  List<String> installed() => [for (final l in letters) if (isInstalled(l)) l];

  /// The pack to use for [wanted]: that borough if its pack is installed, else [current] if installed, else the Bronx pack.
  String choose({required String? wanted, required String current}) {
    if (wanted != null && isInstalled(wanted)) return wanted;
    if (isInstalled(current)) return current;
    return bronx;
  }
}
