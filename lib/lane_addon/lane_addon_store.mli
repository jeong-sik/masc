(** Durable binding records, source captures and assertions. Slices are queries;
    no cached query result is authoritative. All paths are below [root]. *)
type t
val create : root:string -> t
(** Resolve a relative root against the working directory at creation. The
    resulting absolute ownership boundary is retained by the store. *)
val root : t -> string

val name_in_masc_dir : string
(** The store's directory name below [<base>/.masc]. *)

val directory : masc_dir:string -> string
(** The root of a workspace's store, below its [.masc] directory [masc_dir].
    It is the argument of {!create}, so a relative [masc_dir] stays relative. *)

val of_config : Workspace.config -> t
(** [create] over {!directory} of the workspace's [.masc] directory. *)

val blob_reference : string -> Lane_addon_types.evidence
(** Content-addressed reference without writing. It may be used to measure a
    complete acquisition envelope; publish it only after [write_blob] succeeds. *)
val write_blob : t -> string -> (Lane_addon_types.evidence, string) result
(** Publish every original byte durably as [evidence/<h0..1>/<sha256>.json],
    named [lane-evidence:<sha256>]. *)
val png_blob_reference : string -> Lane_addon_types.evidence
(** [lane-png:<sha256>] of a PNG file, without writing. *)
val png_blob_reference_of_uri : string -> Lane_addon_types.evidence option
(** The reference a [lane-png:<64 lowercase hex>] URI names. [None] for any
    other text, another retained kind included. Reads nothing. *)
val write_png_blob : t -> string -> (Lane_addon_types.evidence, string) result
(** Publish one complete PNG file as [evidence/<h0..1>/<sha256>.png], named
    [lane-png:<sha256>]. Bytes that are not a complete PNG are refused. *)
val wav_blob_reference : string -> Lane_addon_types.evidence
(** [lane-wav:<sha256>] of a WAV file, without writing. *)
val write_wav_blob : t -> string -> (Lane_addon_types.evidence, string) result
(** Publish one mono 16-bit PCM WAV file as [evidence/<h0..1>/<sha256>.wav],
    named [lane-wav:<sha256>]. Bytes that
    {!Machine_observation_packet.Wav.read} refuses are refused. *)
val write_sampling_blob : t -> string -> (Lane_addon_types.evidence, string) result
(** Publish a terminal sampling blob, using an independently writable recovery
    directory if the ordinary blob location fails. Both readers resolve the
    same immutable address. Success requires a durable write. Canonical and
    recovery publication use the same digest of this call's original bytes. *)
val preserve : t -> Lane_addon_types.evidence -> (unit, string) result
(** Keeps retained evidence for a holder whose own note of the address
    {!Lane_addon_retained_gc.choose} does not read: a caller that got
    a path, or a worker that logs the digest in its state directory. Writes a
    durable record that names the evidence below {!preserved_directory}, so the
    evidence, and everything it names, stays until that record is deleted, which
    MASC never does. Write the evidence first. *)
val keep_record_cursor : t -> scope:Yojson.Safe.t -> Yojson.Safe.t -> (string, string) result
(** Preserve a collection's positions under the supplied record grant.
    The returned cursor is the digest of the positions. *)
val read_record_cursor : t -> scope:Yojson.Safe.t -> string -> (Yojson.Safe.t option, string) result
(** [None] for an unknown cursor in this grant. A damaged link or an
    unreadable position blob returns [Error]. *)
val read_blob : ?max_bytes:int -> t -> Lane_addon_types.evidence -> (string, string) result
(** [max_bytes] rejects a retained file before allocating its complete body.
    When the canonical 2-hex shard is absent, a verified pre-existing flat file
    is promoted atomically into the shard before reading. *)
val read_png_blob : ?max_bytes:int -> t -> Lane_addon_types.evidence -> (string, string) result
(** [read_blob] of a [lane-png:] reference; any other reference is refused. *)
val read_wav_blob : ?max_bytes:int -> t -> Lane_addon_types.evidence -> (string, string) result
(** [read_blob] of a [lane-wav:] reference; any other reference is refused. *)
type blob_slice = { content : string; snapshot : Fs_compat.owned_regular_file_snapshot }
val read_blob_slice : ?snapshot:Fs_compat.owned_regular_file_snapshot ->
  t -> Lane_addon_types.evidence -> offset:int -> max_bytes:int ->
  (blob_slice, string) result
(** Without [snapshot], hash the complete blob once and return its validated
    descriptor snapshot. With that witness, read only the bounded slice and
    reject any snapshot change. A consumer reconstructs the advertised full SHA
    after paging; a hash alone never supplies this witness. Zero bytes captures
    or verifies the witness without retaining body bytes. *)
val save_host_result : t -> instance_id:string -> request_id:string -> Yojson.Safe.t ->
  (unit, string) result
val load_host_result : t -> instance_id:string -> request_id:string ->
  (Yojson.Safe.t option, string) result
(** Durable host-result authority link, addressed by instance and original request,
    never by a package-supplied blob hash. Same verification as action receipts. *)
val host_result_directory : instance_id:string -> string
(** The directory below {!root} that holds every host-result link of
    [instance_id]. *)
val host_result_path : instance_id:string -> request_id:string -> string
(** The path below {!root} of one host-result link, inside
    {!host_result_directory}. *)
val with_read_fd : string -> (Unix.file_descr -> 'a) -> 'a
(** Runs the function on a file or folder opened for reading and closes it.
    Opening a FIFO does not wait for its writer. An exception of the function
    is raised with its own backtrace. *)
val same_file : Unix.stats -> Unix.stats -> bool
(** Whether both name the same file: device and inode are equal. *)
type read_budget
type bounded_read_error = Read_limit_exceeded | Read_missing of string | Read_failed of string
(** [Read_missing]: the store holds no file at the blob's address. [Read_failed]
    covers every file that is there and cannot be returned. *)
val read_budget : max_bytes:int -> read_budget
val read_blob_bounded : budget:read_budget -> t -> Lane_addon_types.evidence ->
  (string, bounded_read_error) result
(** One shared byte allowance, charged before reads including corrupt blobs.
    Use one budget for an entire projection, not one per reference. *)
val load_sampling_request_bounded : budget:read_budget -> t -> instance_id:string ->
  request_id:string -> (Yojson.Safe.t option, bounded_read_error) result
(** Prefer the independently retained terminal link; otherwise read the pending
    request index. Both use the caller's shared aggregate read allowance and
    verify the exact file and parent durability before accepting a receipt.
    Failed verification consumes the bytes read and never falls back to pending. *)
type jsonl_snapshot = { entry_count : int; reference : Lane_addon_types.evidence }
val retain_jsonl : t -> history:string -> entry_count:int -> newest_first:'a list ->
  encode:('a -> string) -> (jsonl_snapshot, string) result
(** Retains an immutable append-only history. The native owner guarantees that
    [history] changes on replacement/restore and the list is a captured prefix.
    Only new records are encoded; an older concurrent capture gets its old root.
    Call from a system thread: the store serializes its cursor updates. *)
val read_jsonl : t -> Lane_addon_types.evidence -> (string, string) result
(** Reads a complete retained sequence, oldest first, validating every node.
    Explicit full-history reads allocate the requested result; capture does not. *)
val bindings_directory : string
val actions_directory : string
val exact_requests_directory : string
val tool_request_owners_directory : string
val tool_request_removals_directory : string
val tool_request_bodies_directory : string
(** The directories below {!root} that hold binding, action receipt, Exact
    request and original tool request records, and the request bodies those
    records name by digest. *)
val binding_path : string -> string
(** One instance's binding record, relative to {!root}. *)
val binding_file_id : path:string -> Yojson.Safe.t -> (string, string) result
(** The one nonblank instance id matching this filename. Check it before
    attributing a damaged record or accepting a detached history. No I/O. *)
val observation_dir : string -> string
(** One instance's observation directory, relative to {!root}. *)
type instance_folder = Observation_folder of string | Action_folder of string
(** One instance's observation directory or action receipt directory, named by
    {!instance_key} of its instance id. *)
val instance_key : string -> string
(** The name an instance's binding record and folders carry. *)
val binding_path_of_key : string -> string
(** The binding record of the instance with that {!instance_key}, relative to
    {!root}: [binding_path id = binding_path_of_key (instance_key id)]. *)
val instance_folder_key : instance_folder -> string
val instance_folder_path : instance_folder -> string
(** Relative to {!root}. *)
val instance_folders : t -> (instance_folder list, string) result
(** Blocking. Every directory directly under [observations] and [actions]; an
    entry of another kind is not an instance folder and is left out. A missing
    parent lists nothing. A parent or entry that cannot be classified fails
    the whole listing. *)
val remove_instance_folder : t -> instance_folder -> (unit, string) result
(** Blocking. Removes the folder's tree without following symbolic links and
    syncs the first surviving parent. A folder that is already gone succeeds. *)
val action_path : instance_id:string -> request_id:string -> string
(** One action receipt, relative to {!root}. *)
val binding_sequence : Yojson.Safe.t -> (string * int * (string * Yojson.Safe.t) list, string) result
(** The instance id and observation sequence {!read_bindings} requires of
    every binding record before it reads the rest, with the record's fields. *)
val binding_reply_limit : (string * Yojson.Safe.t) list -> (int, string) result
(** The most bytes the instance may answer with: [max_reply_bytes] of the
    package in a binding record's fields. [Error] when they name no positive
    number. *)
type namespace_entry = Record_entry | Staged_entry | Unknown_entry
val tool_request_owner_entry : string -> namespace_entry
(** How {!fold_tool_request_owner_inventory} treats one name in a scope directory:
    a record, an interrupted staged write it skips, or an entry that fails the
    whole inventory. *)
val save_binding : t -> instance_id:string -> Yojson.Safe.t -> (unit, string) result
type binding_write_error =
  | Binding_rejected of string
  | Binding_publication_failed of Fs_compat.atomic_replace_failure
val save_binding_staged : t -> instance_id:string -> Yojson.Safe.t -> (unit, binding_write_error) result
(** [save_binding] that keeps whether a publication failure preceded or
    followed the rename. [Binding_rejected] fails before any rename. The
    runtime commits a held observation by this write, so an [After_rename]
    failure names a visible binding and cancellation comes back as the
    failure's exception for the caller to re-raise after converging. *)
val remove_binding : t -> instance_id:string -> (unit, string) result
(** Removes one binding record and syncs the containing directory. A retry
    syncs even when the record was already unlinked by an uncertain attempt. *)
val save_action : t -> instance_id:string -> request_id:string -> Yojson.Safe.t -> (unit, string) result
(** Requires the configured root parent to exist as the workspace anchor.
    Publishes the root and action directories, syncing each parent even on
    retries after failed publication. Never opens ancestors above root.parent. *)
val remove_action : t -> instance_id:string -> request_id:string -> (unit, string) result
(** Removes one receipt as {!remove_binding} removes a binding. For a receipt
    whose first save failed: the file can be there although the request was
    never queued. *)
val load_action : t -> instance_id:string -> request_id:string -> (Yojson.Safe.t option, string) result
(** Missing receipts return [None]. Existing receipts are accepted only after
    strictly syncing the exact opened file and parent directory, verifying the
    bytes and both path identities again. A visible rename alone is not durable
    confirmation. Sync/read/identity failures return [Error] without replay or
    changing the result. Reads keep the existing full-receipt allocation policy. *)
val actions_of_request : t -> request_id:string -> ((instance_folder * Yojson.Safe.t) list, string) result
(** Blocking. Every receipt of one request, each with the folder it is in, read
    as {!load_action} reads one. An act a schedule owes keeps its request id
    with every worker it is given to, so it can have a receipt under more than
    one instance. A listing or a receipt that cannot be read fails the whole
    answer. *)
val save_exact_request : t -> declaration_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result
val load_exact_request : t -> declaration_id:string -> request_id:string ->
  (Yojson.Safe.t option, string) result
(** A package's exact-output request and its attempts, keyed by the
    declaration id so a restarted worker finds what the host retained. Same
    durability and read verification as action receipts, except one case.
    The owning run republishes the record at each transition, and an observer
    reads it without the run's claim. A read that ends on a file the path no
    longer names reads the newer record, instead of failing. *)
val exact_request_directory : declaration_id:string -> string
(** The directory below {!root} that holds every Exact record of
    [declaration_id]. *)
val exact_request_path : declaration_id:string -> request_id:string -> string
(** The path below {!root} of one Exact record, inside
    {!exact_request_directory}. *)
type exact_entry_refusal =
  | Not_a_json_name  (** Neither [<name>.json] nor a staged write. *)
  | Not_a_regular_file  (** A [<name>.json] that is a symbolic link, a directory or another kind. *)
type exact_entry =
  | Exact_file of { size : int64 }  (** A regular file named [<name>.json]. *)
  | Exact_staged  (** A staged write an interrupted publication left ({!Fs_compat.is_atomic_orphan_name}). *)
  | Exact_gone  (** Removed after the directory was listed. *)
  | Exact_refused of exact_entry_refusal
val exact_directory_entry : directory:string -> string -> (exact_entry, Unix.error) result
(** Blocking. One name in a directory of Exact records ({!exact_request_directory}),
    proof links or slot observations. The startup sweep and the deploy
    preflight list such a directory with this judgment: both skip
    [Exact_staged] and [Exact_gone]; on [Exact_refused] the sweep stops and
    deletes nothing, and the preflight refuses the entry. [directory] is the
    directory's absolute path. A symbolic link is not followed. [Error] is any
    other [lstat] failure, which stops both. *)
type exact_directory = Exact_directory_present | Exact_directory_absent | Exact_directory_refused
val exact_directory : string -> (exact_directory, Unix.error) result
(** Blocking. One of those directories at an absolute path, judged the same
    way by both readers: absent is empty, and anything but a directory
    ([Exact_directory_refused], a symbolic link included) stops the sweep and
    is refused by the preflight. [Error] is any other [lstat] failure. *)
val save_tool_request_owner : t -> scope:string -> request_id:string -> Yojson.Safe.t -> (unit, string) result
(** Cooperative publication is serialized with known-ID reads and complete
    inventories of the same original scope, across Store objects and aliases
    of the existing physical parent. Uses the existing cross-context mutex
    table; no lock files or new registry. This short store transaction is not
    a multi-call Owner CAS or cross-process exclusion. Callers still hold the
    workspace lease and serialize semantic progress updates. *)
val load_tool_request_owner : t -> scope:string -> request_id:string -> (Yojson.Safe.t option, string) result
(** Strict known-ID read under the existing store parent anchor. Initial child
    absence is settled through owned ancestor descriptors; missing/replaced or
    unsafe parent authority is an error. Reads use the same no-follow file and
    parent descriptors for content, fsync and final verification. The same
    original-scope serializer as publication excludes cooperative replacements
    throughout these checks; external changes still refuse. Large records are
    reread in bounded chunks against the complete first observation, including
    the final partial chunk and EOF, without another file-sized allocation. *)
val tool_request_body_path : scope:string -> request_digest:string -> string
(** One original request body, relative to {!root}: beside the scope's
    records, not inside their directory, which holds only records. *)
val save_tool_request_body : t -> scope:string -> request_digest:string -> string -> (unit, string) result
(** Publish one original request body, named by the SHA-256 of its bytes.
    Bytes that do not match [request_digest] are refused before writing.
    An existing identical body is strictly reobserved without replacement.
    A different or unreadable existing body is preserved and refused. Same
    serializer and durability as record publication. *)
val load_tool_request_body : t -> scope:string -> request_digest:string -> (string option, string) result
(** Read one staged or published body under its scope serializer. Only a
    SHA-256 name is accepted; the consumer verifies canonical bytes against
    that digest. A body alone grants no ownership or execution authority. *)
val load_tool_request : t -> scope:string -> request_id:string ->
  name_body:(Yojson.Safe.t -> ('record * string, string) result) ->
  (('record * string option) option, string) result
(** One original: its record, decoded by [name_body] into the caller's value
    and the digest naming its body, and that body's bytes. Both are read under
    one hold of the scope serializer that publication uses, so no writer runs
    between the two reads. The same owned-descriptor checks as
    {!load_tool_request_owner} apply to both files. [None] means no record; a
    body that is not there is [None] beside the record, and the caller compares
    the bytes with its digest. *)
val fold_tool_request_owner_inventory :
  t -> scope:string -> init:'a ->
  f:('a -> file_name:string -> Yojson.Safe.t -> ('a, string) result) ->
  ('a, string) result
(** Fold over the published [.json] records of one scope in filename order,
    with filenames for the consumer's exact key/schema validation. [f] takes a
    record before the next file is read, so what stays in memory is what [f]
    keeps. Missing descendants under an existing owned parent give [init];
    errors and a listed file that disappears never do. An error, of a read, of
    [f], or of a directory that changed meanwhile, rejects the whole fold, so
    [f] must do nothing but build its answer. Every file is a regular
    single-link owned record.
    The whole blocking scope, [f] included, runs on one system thread in Eio,
    under the same original-scope serializer as publication and known-ID reads:
    [f] must not read or write this store. This is not an atomic multi-record
    transaction; callers retain their process lease and serialization and
    revalidate the original record before effects. *)
val tool_request_scope_with_bodies : t -> scope:string ->
  request_digest_of:(Yojson.Safe.t -> (string, string) result) ->
  ((string * Yojson.Safe.t * string option) list option, string) result
(** Every record of a scope with the body it names, in directory order. Each
    file is read with the same owned-descriptor checks as
    {!load_tool_request}. The records and the bodies are read under one hold of
    the original-scope serializer, and each directory is inventoried once for
    the whole scope. [None] means the scope has no directory. A record whose
    body is not there comes back with [None]. An unreadable record, an unknown
    entry, a directory that changes during the read, or a digest the callback
    refuses rejects the whole scope. This is not an atomic multi-record
    transaction; callers revalidate the original record before effects. *)
type 'a request_contents = Read_records of 'a | Invalid_record of string
(** A successful directory and file read can still yield invalid metadata.
    [Invalid_record] identifies that case without interpreting error text.
    Filesystem and inventory failures remain errors of the read itself. *)
val tool_request_chain_with_bodies : t -> scope:string ->
  request_id_at:(int -> string) ->
  request_digest_of:(Yojson.Safe.t -> (string, string) result) ->
  ((string * Yojson.Safe.t * string option) list option request_contents, string) result
(** The records a caller numbers from zero, [request_id_at 0] first, up to the
    first number that has no record, each read as
    {!tool_request_scope_with_bodies} reads it. Only the files of the chain are
    read. The names in the scope's two directories are still listed, before and
    after the read. *)
type owner_metadata_observation =
  | Published_owner_metadata of string * Yojson.Safe.t
  | Malformed_owner_json
val fold_observed_tool_request_owner_metadata :
  ?written_before:float -> t -> scope:string -> init:'a ->
  f:('a -> owner_metadata_observation -> ('a, string) result) ->
  ('a, string) result
(** Observe the same scope, one record at a time, through the same owned,
    durable file and directory checks as {!fold_tool_request_owner_inventory},
    with the same rules for [f]. Only a JSON parse failure after
    a verified read is represented as an individual [Malformed_owner_json];
    filesystem, sync, ownership, unknown-entry and membership failures reject
    the whole observation. This partial view grants no execution authority.
    With [written_before], a record whose file was written at or after that
    time is not read. *)
val fold_tool_request_owner_inventory_all :
  t ->
  init:'a ->
  f:('a -> directory_name:string -> file_name:string -> Yojson.Safe.t -> ('a, string) result) ->
  ('a, string) result
(** Read-only observational fold across all published scopes, passing one
    scope-directory name, filename and parsed record JSON at a time to [f].
    The names are the actual ones on disk, for the Owner's strict key check.
    Reads use the same descriptor/no-follow/durability checks and per-scope
    publication serializer as {!fold_tool_request_owner_inventory}. Malformed
    names, vanished listed entries or any unreadable scope fail the whole
    fold. Scope membership is checked again before return; individual scope
    reads are serialized, not one cross-scope atomic snapshot. No Keeper
    metadata/profile list is needed and no state is created. *)
type tool_request_removal =
  { removed_digests : string list
        (** The digests of the requests whose record and body are gone. *)
  ; not_removed : string list
        (** Each file that could not be removed, with why. *)
  }

val remove_tool_requests : t -> scope:string -> (string * string) list list ->
  (tool_request_removal, string) result
(** Remove these requests, each given as its request ID and the digest its
    record names, in groups: the records of a group in the order given, up to
    the first that cannot be removed, then the bodies of the ones whose record
    is gone. No reader finds a record without its body.

    What is to go is written to [tool-request-removals/<scope digest>.json]
    before the first record goes, and that file goes last. A call finishes what
    an earlier one began and did not, so call it with no groups too. A file
    that is already gone counts as removed.

    All of it runs under one hold of the scope's serializer. The caller answers
    for the requests being over and for no other record naming the same body. *)
val prune_empty_tool_request_body_scopes : t -> (int, string) result
(** Remove empty 64-hex scope directories under [tool-request-bodies] using
    [rmdir] (never recursively). Returns [Ok 0] when [tool-request-bodies] is
    absent. Acquires each scope's owner directory serializer before checking
    and removing it, and syncs the [tool-request-bodies] parent once if any
    directory was removed. *)
val save_sampling_request : t -> instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result
val save_sampling_outcome : t -> instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result
(** Retain the terminal request/outcome link independently of the primary
    request index. [load_sampling_request_bounded] reads this link first. *)
val save_broadcast : t -> instance_id:string -> request_id:string -> Yojson.Safe.t -> (unit, string) result
val load_broadcast : t -> instance_id:string -> request_id:string -> (Yojson.Safe.t option, string) result
(** Retain the exact published evidence before sending its idempotent Broadcast.
    Repeated sends read that original artifact, not a changing live binding. *)

val read_retained_record_bytes : string -> (string option, string) result
(** Shared by binding discovery and the read-only deployment audit. Read
    a store record only from a regular file, without waiting on a pipe.
    A dangling entry is unreadable. This raw read provides no size bound,
    durability check or ownership grant. *)

(** One binding file that could not be read as a retained binding. [contents]
    retains parsed JSON only when a unique instance id matches the filename.
    A failed sequence can still be attributed to its owner. A conflicting
    identity cannot be used to decide which instance folders to remove. *)
type unreadable_binding = { path : string; detail : string; contents : Yojson.Safe.t option }
type binding_reading = { readable : Yojson.Safe.t list; unreadable : unreadable_binding list }
val read_bindings : t -> (binding_reading, string) result
(** Reads every binding file on its own. An entry that is not a regular
    file or a JSON object, lacks an instance id or sequence, or names a different instance
    from its filename is listed in [unreadable] and does not hide its
    siblings. The result is [Error] only when the directory
    cannot be listed or synced. Confirms containing-directory durability after
    capturing records/absence, including cold reads used to authorize
    reconciliation. A binding's sequence is its instance's committed
    observation; no observation directory is listed. Exact record reads still
    require their own durability and payload verification. *)
val list_bindings : t -> (unit, string) result
(** Whether the directory {!read_bindings} reads can be listed. Opens no
    binding file and confirms no durability. *)
val read_binding : t -> instance_id:string -> (binding_reading, string) result
(** {!read_bindings} for one instance: opens only that instance's binding
    file and classifies it by the same rules, with the same directory
    confirmation. An absent file is an empty reading. A record for this
    instance stored under another file name is not seen. *)
val bindings : t -> (Yojson.Safe.t list, string) result
(** [read_bindings] for a caller that cannot use a partial reading: [Error]
    names the first unreadable file. *)
type binding_inventory = {
  records : (string * Yojson.Safe.t) list;
  issues : (string * string) list;
  complete : bool;
}
val binding_inventory : root:string -> binding_inventory
(** Read metadata without constructing a store, rewriting records or
    creating directories. A record whose read
    collides with this process's own rename/unlink publication retries once
    and accepts a confirmed absence, so a successful concurrent write does not
    read as a damaged store; only a failure that persists across the retry
    makes [complete] false. After capturing the records/absence, sync the
    containing directory (or its first existing ancestor) to reestablish
    publication durability after an uncertain rename or unlink by a previous
    process. Read/sync failures preserve readable siblings but make [complete]
    false. Issue details carry a bracketed failure-kind tag
    ([identity-changed] / [absent-unconfirmed] / [parse] / [non-regular …] /
    [unreadable]) so publication contention reads apart from real damage.
    Offload filesystem I/O. These observed bytes do not authorize
    mutations. *)
type observation_write_error =
  | Observation_rejected of string
  | Publication_failed of { failure : Fs_compat.atomic_replace_failure;
      verification_error : string option }
val observation_write_error_to_string : observation_write_error -> string
val append_observation : t -> instance_id:string -> seq:int ->
  sources:Yojson.Safe.t -> Lane_addon_types.output -> (unit, observation_write_error) result
(** The staged writer's [After_rename] knowledge is preserved even if exact
    visible-byte verification fails. [verification_error] records that failure;
    neither case establishes durability. The runtime must reserve the renamed
    sequence before propagating uncertainty; this never authorizes action replay. *)
val observations : t -> instance_id:string -> through:int ->
  ((Yojson.Safe.t * Lane_addon_types.output) list, string) result
(** The records from sequence 1 through [through], the binding's committed
    sequence, read by name. A missing or malformed record fails. *)
val read_observation : instance_id:string -> seq:int -> max_bytes:int -> t ->
  (Lane_addon_types.output, string) result
(** One immutable completed record. Missing, oversized and malformed records
    fail; callers must not advance a consumer cursor on those failures.
    The exact opened record and parent directory are strictly synced before
    accepting bytes, including when an earlier publication was unconfirmed.
    This does not rewrite or repair corrupted data. *)
val read_visible_observation : instance_id:string -> seq:int -> max_bytes:int -> t ->
  (Lane_addon_types.output, string) result
(** {!read_observation} without the sync, for a caller that only compares rows
    and advances no consumer cursor by them. *)
val query_observations : t -> instance_id:string -> expected_seq:int -> max_bytes:int ->
  since:float option -> until:float option -> lane_id:string option ->
  (Lane_addon_types.output, string) result
(** Streams retained sequence files 1 through [expected_seq], the binding's
    committed sequence, with bounded response and per-record reads. A file
    above it is not committed and is not read. Matching rows have priority over source coverage. A second pass over the
    inspected prefix returns coverage for selected records first, then other
    source coverage, including observations without rows. Each coverage buffer
    is bounded by the space remaining after rows. The query receipt identifies
    the inspected prefix and explicitly reports omitted rows, omitted coverage,
    or unreadable observations; source coverage is not a chronological ledger.
    [Error] when [max_bytes] cannot hold that receipt. *)
val freeze : t -> instance_id:string -> binding:Yojson.Safe.t ->
  row_ids:string list -> (Yojson.Safe.t, string) result
(** Refuses a row whose sequence is above the [binding]'s [observation_seq]:
    only committed observations are evidence.
    The bundle and the records it names are preserved ({!preserve}): they stay
    when the instance's own records are removed.
    The receipt includes [instance_id] and the exact validated [row_ids] from
    the frozen bundle, alongside its reference and row count. Publication keeps
    those selection coordinates; neither receipt implies delivery or reading. *)
val publish_for_keeper : base_path:string -> t -> Yojson.Safe.t ->
  (Yojson.Safe.t, string) result
(** Publishes a frozen bundle, its selected records and their retained source
    bodies byte-for-byte through the existing Tool artifact store. Only this
    store's verified content addresses are read; source bodies stay opaque. Host-owned [lane-sequence:] nodes alone are followed
    through their typed previous references, with every digest and count checked.
    The returned [message] is an exact retained artifact marker, and
    [keeper_artifact] names the manifest whose child references retain all
    published bytes for [keeper_artifact_read]. A child reference is an
    address: its preview is empty, so the manifest grows by one address per
    published body and not by that body's text. No message is sent here. *)

module For_testing : sig
  val fold_tool_request_owner_inventory :
    after_listing:(string -> unit) -> sync_file:(Unix.file_descr -> unit) ->
    sync_parent:(Unix.file_descr -> unit) -> t -> scope:string -> init:'a ->
    f:('a -> file_name:string -> Yojson.Safe.t -> ('a, string) result) ->
    ('a, string) result
  val fold_observed_tool_request_owner_metadata :
    ?written_before:float -> after_listing:(string -> unit) -> sync_file:(Unix.file_descr -> unit) ->
    sync_parent:(Unix.file_descr -> unit) -> t -> scope:string -> init:'a ->
    f:('a -> owner_metadata_observation -> ('a, string) result) ->
    ('a, string) result
  val remove_binding : sync_parent:(string -> unit) -> t -> instance_id:string -> (unit, string) result
  val binding_inventory : sync_parent:(string -> unit) -> root:string -> binding_inventory
  val issue_detail : Fs_compat.owned_regular_file_read_error -> string
  val write : sync_parent:(string -> unit) -> t -> string -> string -> (unit, string) result
  val load_sampling_request_bounded :
    sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    budget:read_budget -> t -> instance_id:string -> request_id:string ->
    (Yojson.Safe.t option, bounded_read_error) result
  val save_action : sync_parent:(string -> unit) -> t -> instance_id:string ->
    request_id:string -> Yojson.Safe.t -> (unit, string) result
  val load_action : sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    t -> instance_id:string -> request_id:string -> (Yojson.Safe.t option, string) result
  val load_exact_request : sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    t -> declaration_id:string -> request_id:string -> (Yojson.Safe.t option, string) result
  val append_observation :
    replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    t -> instance_id:string -> seq:int -> sources:Yojson.Safe.t ->
    Lane_addon_types.output -> (unit, observation_write_error) result
  val save_binding_staged :
    replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    t -> instance_id:string -> Yojson.Safe.t -> (unit, binding_write_error) result
  val read_observation : sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    instance_id:string -> seq:int -> max_bytes:int -> t -> (Lane_addon_types.output, string) result

end

val broadcasts_directory : string
(** The directory prepared broadcasts sit in below the store root. *)

val preserved_directory : string
(** The directory the records of {!preserve} sit in below the store root. *)

val observations_directory : string
(** The directory observations sit in below the store root. *)

val sequences_directory : string
(** The directory sequences sit in below the store root. *)
