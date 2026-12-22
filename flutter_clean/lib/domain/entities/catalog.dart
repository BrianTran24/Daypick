import '../../core/json.dart';
import '../rules/signature.dart';

/// One story listed in a repository catalog.
class CatalogStory {
  const CatalogStory(this.id, this.name);
  final String id;
  final String name;
}

/// The encrypted index of the stories stored in a repository, at commit [head] ('' when empty).
class StoryCatalog {
  StoryCatalog(this.head, this.index, [this.legacy]);

  final String head;

  /// The decrypted index, kept as JSON so unknown fields survive a rewrite.
  final Json index;

  /// The stories of a legacy full-repository snapshot, which is read-only.
  final List<Json>? legacy;

  bool get isEmpty => head.isEmpty;
  bool get isLegacy => legacy != null;

  List<CatalogStory> get stories => [
        for (final s in (index['stories'] as List).cast<Map>()) CatalogStory('${s['id']}', '${s['name']}'),
      ];

  bool contains(dynamic storyId) => stories.any((s) => s.id == storyId);

  /// Valid display names stored in the catalog, keyed by GitHub user id.
  Map<String, dynamic> get signatures {
    final sigs = index['signatures'];
    if (sigs is! Map) return {};
    return {
      for (final e in sigs.entries)
        if (RegExp(r'^[1-9]\d*$').hasMatch('${e.key}') && signatureOK(e.value)) '${e.key}': e.value,
    };
  }
}
