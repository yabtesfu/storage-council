// StorageCouncilAdvisor explains what an item is and what removing it would
// cost, from built-in rules or, on request, from an AI provider.
//
// Contract for everything added to this module:
// * A verdict is a removal risk (high, medium, low impact) with its reason and
//   its source. Nothing here calls an item safe to delete.
// * Built-in rules run locally and need no network.
// * Only metadata is ever sent: name, path, size, type and dates, never file
//   contents. The request the user confirmed is the request that is sent,
//   byte for byte. Items under private app data are never included.
// * Network access and key storage go through injected protocols. Tests use
//   fakes and never contact a provider or read the real Keychain.
// * API keys are never logged, printed or written outside the Keychain.
