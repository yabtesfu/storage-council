// StorageCouncilAlerts decides when low disk space deserves a notification
// and keeps a history of scans.
//
// Contract for everything added to this module:
// * Threshold and repeat decisions are pure functions over the module's own
//   reading type, so tests can construct any situation.
// * The history store writes JSON only inside the folder its caller passes
//   in, and survives a missing or damaged file.
// * Posting notifications, the menu bar item and the login item belong to
//   the app target, not to this module.
