import 'package:drift/drift.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:uuid/uuid.dart';

import 'ref_tables.dart';

part 'ref_dao.g.dart';

const _uuid = Uuid();

class TagCount {
  const TagCount(this.tag, this.count);
  final RefTag tag;
  final int count;
}

String tagIdFor(String name) => _uuid.v5(Namespace.url.value, 'photoref:tag:$name');

/// All Photo Ref queries. Hangs off the shared AppDatabase as `db.refDao`.
@DriftAccessor(
  tables: [RefItems, RefTags, RefItemTags, RefNotes, RefAnnotations, RefBoards, RefFeedback],
)
class RefDao extends DatabaseAccessor<AppDatabase> with _$RefDaoMixin {
  RefDao(super.db);

  // Items
  Stream<List<RefItem>> watchLibrary() => (select(refItems)
        ..where((t) => t.deletedAt.isNull())
        ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
      .watch();

  Stream<RefItem?> watchItem(String id) =>
      (select(refItems)..where((t) => t.id.equals(id))).watchSingleOrNull();

  // Notes
  Stream<RefNote?> watchNote(String itemId) =>
      (select(refNotes)..where((t) => t.itemId.equals(itemId))).watchSingleOrNull();

  // Tags
  Stream<List<RefTag>> watchTags(String itemId) {
    final q = select(refTags).join([
      innerJoin(refItemTags, refItemTags.tagId.equalsExp(refTags.id)),
    ])
      ..where(refItemTags.itemId.equals(itemId) & refItemTags.deletedAt.isNull())
      ..orderBy([OrderingTerm.asc(refTags.name)]);
    return q.watch().map((rows) => rows.map((r) => r.readTable(refTags)).toList());
  }

  Stream<List<RefTag>> watchCommonTags(List<String> itemIds) {
    final ids = itemIds.toSet().toList();
    if (ids.isEmpty) return Stream.value(const <RefTag>[]);

    final count = refItemTags.itemId.count(distinct: true);
    final q = select(refTags).join([
      innerJoin(refItemTags, refItemTags.tagId.equalsExp(refTags.id)),
    ])
      ..where(refItemTags.itemId.isIn(ids) & refItemTags.deletedAt.isNull())
      ..groupBy([refTags.id], having: count.equals(ids.length))
      ..orderBy([OrderingTerm.asc(refTags.name)]);

    return q.watch().map((rows) => [for (final r in rows) r.readTable(refTags)]);
  }

  Stream<List<TagCount>> watchTagCounts() {
    final count = refItemTags.itemId.count(distinct: true);
    final q = select(refTags).join([
      innerJoin(
        refItemTags,
        refItemTags.tagId.equalsExp(refTags.id) & refItemTags.deletedAt.isNull(),
      ),
      innerJoin(
        refItems,
        refItems.id.equalsExp(refItemTags.itemId) & refItems.deletedAt.isNull(),
      ),
    ])
      ..addColumns([count])
      ..groupBy([refTags.id])
      ..orderBy([OrderingTerm.desc(count), OrderingTerm.asc(refTags.name)]);

    return q.watch().map((rows) => [
          for (final r in rows) TagCount(r.readTable(refTags), r.read(count) ?? 0),
        ]);
  }

  // Keyword search over title, body, notes, tags and URL.
  // Semantic / composition search will merge with this later.
  Stream<List<RefItem>> watchKeywordSearch(String query) {
    final like = '%${query.trim()}%';
    return customSelect(
      'SELECT DISTINCT i.* FROM ref_items i '
      'LEFT JOIN ref_notes n ON n.item_id = i.id '
      'LEFT JOIN ref_item_tags it ON it.item_id = i.id AND it.deleted_at IS NULL '
      'LEFT JOIN ref_tags t ON t.id = it.tag_id '
      'WHERE i.deleted_at IS NULL AND '
      '(i.title LIKE ? OR i.body_text LIKE ? OR i.source_url LIKE ? '
      'OR n.markdown LIKE ? OR t.name LIKE ?) '
      'ORDER BY i.created_at DESC',
      variables: List.generate(5, (_) => Variable<String>(like)),
      readsFrom: {refItems, refNotes, refItemTags, refTags},
    ).watch().map((rows) => rows.map((r) => refItems.map(r.data)).toList());
  }

  // Boards
  Stream<List<RefBoard>> watchBoards() => (select(refBoards)
        ..where((t) => t.deletedAt.isNull())
        ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
      .watch();

  Future<void> insertItem(RefItemsCompanion c) =>
      into(refItems).insert(c.copyWith(syncState: const Value('dirty')));

  Future<int> updateItem(String id, RefItemsCompanion c) =>
      (update(refItems)..where((t) => t.id.equals(id))).write(
          c.copyWith(updatedAt: Value(DateTime.now()), syncState: const Value('dirty')));

  Future<void> softDeleteItem(String id) {
    final now = DateTime.now();
    return (update(refItems)..where((t) => t.id.equals(id))).write(
      RefItemsCompanion(
          deletedAt: Value(now), updatedAt: Value(now), syncState: const Value('dirty')),
    );
  }

  Future<void> saveNote(String itemId, String markdown) =>
      into(refNotes).insertOnConflictUpdate(RefNotesCompanion.insert(
        itemId: itemId,
        markdown: Value(markdown),
        updatedAt: DateTime.now(),
        syncState: const Value('dirty'),
      ));

  Future<void> addTag(String itemId, String rawName, {String source = 'user'}) async {
    final name = rawName.trim().toLowerCase();
    if (name.isEmpty) return;
    final now = DateTime.now();
    final id = tagIdFor(name);
    await transaction(() async {
      await into(refTags).insert(
        RefTagsCompanion.insert(id: id, name: name, source: Value(source), updatedAt: Value(now)),
        mode: InsertMode.insertOrIgnore,
      );
      // upsert so re-adding a removed tag revives the tombstone
      await into(refItemTags).insertOnConflictUpdate(RefItemTagsCompanion.insert(
        itemId: itemId,
        tagId: id,
        updatedAt: Value(now),
        deletedAt: const Value<DateTime?>(null),
        syncState: const Value('dirty'),
      ));
    });
  }

  Future<void> removeTag(String itemId, String tagId) {
    final now = DateTime.now();
    return (update(refItemTags)
          ..where((t) => t.itemId.equals(itemId) & t.tagId.equals(tagId)))
        .write(RefItemTagsCompanion(
            deletedAt: Value(now), updatedAt: Value(now), syncState: const Value('dirty')));
  }
  
  Future<List<RefItem>> itemsByIds(List<String> ids) async {
    if (ids.isEmpty) return [];
    final rows = await (select(refItems)
          ..where((t) => t.id.isIn(ids) & t.deletedAt.isNull()))
        .get();
    final byId = {for (final r in rows) r.id: r};
    return [for (final id in ids) if (byId[id] != null) byId[id]!];
  }
  Future<void> setVerdict(String itemId, String label, int verdict) =>
    into(refFeedback).insertOnConflictUpdate(RefFeedbackCompanion.insert(
      itemId: itemId,
      label: label,
      verdict: verdict,
      updatedAt: DateTime.now(),
      deletedAt: const Value<DateTime?>(null), // revives a cleared correction
      syncState: const Value('dirty'),
    ));

  Future<void> clearVerdict(String itemId, String label) {
    final now = DateTime.now();
    return (update(refFeedback)
          ..where((t) => t.itemId.equals(itemId) & t.label.equals(label)))
        .write(RefFeedbackCompanion(
            deletedAt: Value(now),
            updatedAt: Value(now),
            syncState: const Value('dirty')));
  }

  /// itemId -> verdict for one label
  Stream<Map<String, int>> watchVerdicts(String label) => (select(refFeedback)
        ..where((t) => t.label.equals(label) & t.deletedAt.isNull()))
      .watch()
      .map((rows) => {for (final r in rows) r.itemId: r.verdict});

  /// label -> verdict for one item
  Stream<Map<String, int>> watchItemVerdicts(String itemId) => (select(refFeedback)
        ..where((t) => t.itemId.equals(itemId) & t.deletedAt.isNull()))
      .watch()
      .map((rows) => {for (final r in rows) r.label: r.verdict});

  Stream<RefAnnotation?> watchAnnotation(String itemId) =>
    (select(refAnnotations)..where((t) => t.itemId.equals(itemId))).watchSingleOrNull();

  Future<void> saveAnnotation(String itemId, String json) =>
    into(refAnnotations).insertOnConflictUpdate(RefAnnotationsCompanion.insert(
      itemId: itemId,
      shapesJson: Value(json),
      updatedAt: DateTime.now(),
      syncState: const Value('dirty'),
    ));
  Future<String> createBoard(String title) async {
    final id = _uuid.v4();
    final now = DateTime.now();
    await into(refBoards).insert(RefBoardsCompanion.insert(
      id: id,
      title: title,
      createdAt: now,
      updatedAt: now,
      syncState: const Value('dirty'),
    ));
    return id;
  }

  Future<RefBoard?> getBoard(String id) =>
      (select(refBoards)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> saveBoardCanvas(String id, String json) =>
      (update(refBoards)..where((t) => t.id.equals(id))).write(RefBoardsCompanion(
        canvasJson: Value(json),
        updatedAt: Value(DateTime.now()),
        syncState: const Value('dirty'),
      ));

  Future<void> renameBoard(String id, String title) =>
      (update(refBoards)..where((t) => t.id.equals(id))).write(RefBoardsCompanion(
        title: Value(title),
        updatedAt: Value(DateTime.now()),
        syncState: const Value('dirty'),
      ));

  Future<void> softDeleteBoard(String id) {
    final now = DateTime.now();
    return (update(refBoards)..where((t) => t.id.equals(id))).write(RefBoardsCompanion(
      deletedAt: Value(now),
      updatedAt: Value(now),
      syncState: const Value('dirty'),
    ));
  }
}
