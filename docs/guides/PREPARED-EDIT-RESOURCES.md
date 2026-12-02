# Existing-file Edit/Write resources

`Keeper_tool_filesystem_runtime.prepare_edit` resolves already-translated local
Patch arguments and pins existing target/source parent directory capabilities
on a preparation-owned child switch. Preparation neither reads source bytes nor writes,
authorizes an effect or supplies safe replay evidence. Missing resources,
endpoint-owned trees and other modes stay on their ordinary Serial path.

The opaque result carries exact input and original workspace, Keeper, Task and
trace identity. Entry claims bind the physical parent and lexical leaf;
additional object claims retain device/inode alias ordering. Each claim keeps
complete physical directory ancestry, including ancestors above an allowed
root. A shared parent alone permits distinct entries. Overlapping claims
conflict when either is a write; overlapping reads can run together. A resource claim cannot be
supplied by a Skill document or provider JSON.

Pass the opaque result explicitly as `prepared_edit` to the existing write
consumer. It resolves current confinement, checks owner/input/root/parent and
ancestry bindings, and consumes the pinned target/source parents. It opens the
source at execution rather than freezing the source inode during preparation,
so a later patch can read the preceding patch's atomic replacement. Existing
Gate, sandbox containment, external-resource lease, publication recovery,
patch application, snapshots and effect evidence remain on the execution path.
A different input, Task/trace or parent cannot spend this preparation.

The frozen public Keeper bundle registers resource admission for canonical Edit and
Write descriptors. It translates the model input through the descriptor's existing
policy and requires the original Keeper, Task, trace and turn source. Missing
source or unavailable preparation retains ordinary Serial execution, including
its validation and failure observation. No tool name or provider-supplied path
claim decides admission.

The prepared handler crosses the ordinary bridge, Handler, dispatch and write
consumer with the same opaque value. It retains the original source snapshot
and actual SDK invocation. Each dispatch forks the then-current turn Gate
context and contributes its result to the turn aggregate, so a later conflicting
wave sees predecessor results without concurrent siblings sharing a mutable
call context. Physical call receipts still commit through the ordinary hooks.

The feature suite `test_keeper_prepared_edit` covers actual filesystem/SDK
scenarios: disjoint Edit authorization boundaries overlap, conflicting patches
consume predecessor bytes, directory aliases and ancestor directories retain order, changed input/owner
or parent, or a symlink retargeted to another directory, cannot write, Manual Gate retains containment and the existing internal
playground authorization, and caller cancellation leaves no effect and permits
a later call. Public bundle scenarios additionally exercise actual hooks and
physical Task/trace/execution receipts, conflicting public patches and missing
source admission. Execution evidence must name the tested head and scenario;
authored source and parse-only checks do not prove execution.

The shared implementation is `Keeper_prepared_file`. The opaque operation
(`Keeper_tools_agent_core_handler.prepared_file`) travels through Handler and
runtime dispatch. The frozen public bundle prepares Edit and Write operations.
Gate and publication recovery remain on the Edit consumer.

No general Bash,
endpoint write, Async admission, cross-process exclusion or measured model
preparation speedup is supplied by directory claims.
