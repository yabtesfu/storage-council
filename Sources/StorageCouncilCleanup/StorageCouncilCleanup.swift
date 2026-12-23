// StorageCouncilCleanup moves user approved items to the Trash.
//
// Contract for everything added to this module:
// * Items only ever go to the Trash, through an injected mover. Nothing here
//   deletes permanently, as a fallback or otherwise.
// * Each item is revalidated with lstat, links not followed, immediately
//   before it moves: device, inode, file type, size, modification time and
//   change time must match the plan. A folder applies this to every entry
//   inside it. A symbolic link in place of a planned item is refused.
// * The policy of protected and eligible locations is passed in, and paths
//   are compared by resolved path components, never by string prefix.
// * Tests use a fake mover inside a temporary directory and never call
//   FileManager.trashItem.
//
// The module does not depend on StorageCouncilCore, whose scanner must stay
// free of any removal API.
