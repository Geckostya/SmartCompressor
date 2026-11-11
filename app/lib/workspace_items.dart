import 'local_jobs.dart';

/// A queued item is already a job even before its first attempt is allocated.
/// Failed selection and excluded inputs stay visible beside the selected files.
bool isSelectionItem(LocalItem item) =>
    item.phase == LocalPhase.checking ||
    item.phase == LocalPhase.ready ||
    item.canExclude ||
    item.excludedFromSelection;
