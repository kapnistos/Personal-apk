import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/db/database.dart';
import 'research_schema.dart';

const _fieldsCacheLimit = 512;
final _fieldsCache = <(int, String, String), Map<String, dynamic>>{};

/// Clears the in-memory decoded fields cache (primarily for tests).
void clearResearchFieldsCache() => _fieldsCache.clear();

/// A research row as Research Organizer sees it: its fields plus title.
/// Cached by the row's id, title and whole payload, so two saves in the same second never show the older one.
Map<String, dynamic> researchFields(ResearchItem r) {
  final key = (r.id, r.title, r.data);
  var cached = _fieldsCache[key];
  if (cached == null) {
    Map<String, dynamic> data;
    try {
      data = (jsonDecode(r.data) as Map).cast<String, dynamic>();
    } catch (_) {
      data = {};
    }
    cached = <String, dynamic>{...data, 'title': r.title};
    if (_fieldsCache.length >= _fieldsCacheLimit) _fieldsCache.clear();
    _fieldsCache[key] = cached;
  }
  return Map<String, dynamic>.of(cached);
}

/// Saves one open form. Saves run one after another and a new row is added only once, also when the app goes to the
/// background while the form is still open.
class ResearchKeeper {
  ResearchKeeper(this.section, this.id);
  final String section;
  int? id;
  Future<void> _last = Future.value();

  Future<int> save(AppDatabase db, Map<String, dynamic> values) {
    final saved = _last.then((_) async => id = await db.saveResearch(section, values, id: id));
    _last = saved.then((_) {}, onError: (_) {});
    return saved;
  }
}

/// Meta keys.
const metaProfile = 'profile';
const metaTypes = 'types';
const metaMachines = 'machines';
const metaTomb = 'ro.tomb';

extension ResearchStore on AppDatabase {
  Stream<List<ResearchItem>> watchResearch([String? section]) {
    final q = select(researchItems);
    if (section != null) q.where((r) => r.section.equals(section));
    return q.watch();
  }

  Stream<Map<String, int>> watchResearchCounts() => watchResearch().map((rows) {
    final out = <String, int>{};
    for (final r in rows) {
      out[r.section] = (out[r.section] ?? 0) + 1;
    }
    return out;
  });

  /// Adds a row (no [id]) or updates one. [values] holds every field, title included.
  Future<int> saveResearch(String section, Map<String, dynamic> values, {int? id}) async {
    final title = '${values['title'] ?? ''}'.trim();
    final rest = Map<String, dynamic>.of(values)
      ..remove('title')
      ..removeWhere((_, v) => v == null || (v is String && v.isEmpty));
    final now = DateTime.now();
    final done = isDoneItem(values);
    if (id == null) {
      return into(researchItems).insert(
        ResearchItemsCompanion.insert(
          section: section,
          title: Value(title),
          data: Value(jsonEncode(rest)),
          createdAt: Value(now),
          updatedAt: Value(now),
          doneAt: Value(done ? now : null),
        ),
      );
    }
    final old = await (select(researchItems)..where((r) => r.id.equals(id))).getSingleOrNull();
    // A paper's citation key can be given while its form is open, which doesn't know it. A thesis cites it: it stays.
    final key = section == 'papers' && old != null ? researchFields(old)['citeKey'] : null;
    if (key != null) rest.putIfAbsent('citeKey', () => key);
    await (update(researchItems)..where((r) => r.id.equals(id))).write(
      ResearchItemsCompanion(
        title: Value(title),
        data: Value(jsonEncode(rest)),
        updatedAt: Value(now),
        doneAt: Value(done ? (old?.doneAt ?? now) : null),
      ),
    );
    return id;
  }

  Future<void> deleteResearch(int id) => (delete(researchItems)..where((r) => r.id.equals(id))).go();

  /// Puts a deleted row back exactly as it was (for Undo).
  Future<void> restoreResearch(ResearchItem r) => into(researchItems).insert(r.toCompanion(true));

  Future<Object?> readResearchMeta(String key) async {
    final row = await (select(researchMeta)..where((m) => m.key.equals(key))).getSingleOrNull();
    if (row == null || row.value.isEmpty) return null;
    try {
      return jsonDecode(row.value);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeResearchMeta(String key, Object? value) =>
      into(researchMeta)
          .insertOnConflictUpdate(ResearchMetaCompanion.insert(key: key, value: Value(jsonEncode(value))));

  /// Specimen type names, for typing suggestions.
  Future<List<String>> researchTypeNames() async {
    final types = await readResearchMeta(metaTypes);
    return [
      if (types is List)
        for (final t in types)
          if (t is Map && t['name'] != null) '${t['name']}',
    ];
  }
}
