import 'local_jobs.dart';

/// A queued item is already a job even before its first attempt is allocated.
/// Failures have their own section; an excluded input is no longer in intake.
bool isSelectionItem(LocalItem item) =>
    item.phase == LocalPhase.checking || item.phase == LocalPhase.ready;
