/// A lightweight access snapshot, not a replacement for content/hash validation
/// when opening or trashing media. Missing provider rows are never deletion proof.
enum SavedAccess { checking, available, trashed, unavailable, changed }

class SavedMediaAccess {
  const SavedMediaAccess(this.original, this.copy);
  final SavedAccess original, copy;
  bool get canCompare =>
      original == SavedAccess.available && copy == SavedAccess.available;
  static SavedAccess read(Object? value, String? confirmedTrash) {
    if (value is! Map) {
      return confirmedTrash == 'trashed'
          ? SavedAccess.trashed
          : SavedAccess.unavailable;
    }
    final state = switch (value['state']) {
      'available' => SavedAccess.available,
      'trashed' => SavedAccess.trashed,
      'changed' => SavedAccess.changed,
      _ => SavedAccess.unavailable,
    };
    // Readability alone does not prove that a previously trashed file was restored.
    if (confirmedTrash == 'trashed' &&
        state == SavedAccess.available &&
        value['notTrashed'] != true) {
      return SavedAccess.trashed;
    }
    return state;
  }
}
