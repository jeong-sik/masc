(** Single maintenance owner for the shared {!Tool_blob_store}.

    Live references are the union of exact {!Tool_output} markers in the
    stores a {!scope} puts in scope.
    A marker whose media type is {!Tool_output.artifact_manifest_mime} adds the
    manifest's strictly decoded normalized children transitively. A manifest
    the store no longer holds adds nothing and does not stop the scan. A JSON
    object that decodes as an agent history [Stored] media source
    ({!Agent_core_base.History.stored_source_of_json}) in the same registry is
    live as history media; it names a blob but is not a manifest, so it adds
    no children. No other blob content is parsed or treated as an ownership
    edge.
    The arbitrary input of a decoded History ToolUse, the JSON payload of
    decoded History/Keeper tool results, a tool-call receipt's input,
    execution_evidence, and route_evidence, and a complete official-client
    outbox receipt's arguments/response are opaque to history-media recognition,
    including inside nested lists. Outbox
    receipts require the shared strict codec, exact filename digest and the
    shared official-client storage path authority. Only a whole JSON document
    at that source qualifies; nested envelopes and JSONL rows cannot acquire
    this source authority.
    Their ordinary [type="stored"] data are not media ownership. Reserved artifact
    markers and [_blob] references remain authoritative in those payloads.
    These are field-ownership projections, not complete validation of each
    result or call-log row. Sibling [content] and [content_blocks] remain
    independently traversed; a recognized malformed media reference there
    still aborts. A call's execution or wire outcome does not change ownership
    of its arbitrary input.
    Unrecognized envelopes retain the generic reference scan. A reference that
    its existing codec recognizes as malformed still aborts before deletion;
    this is not complete validation of every durable-owner schema.
    Only the stores a {!scope} puts in scope are traversed. A new durable
    consumer must be added to the scope in the same change that persists a
    reference.

    Retention is an explicit two-state policy, not an age/count heuristic:
    [Observe_only] records every currently unreferenced blob as a durable
    candidate and deletes nothing. [Delete_previous_candidates] deletes only
    hashes that were candidates in the previous durable snapshot and remain
    unreferenced in the new complete scan. The offline deployment helper runs
    it only while holding the BasePath process lease, so two complete offline
    scans are required. The running server deletes by age instead
    ({!Tool_blob_sweep}) and reads the references through the same scan.
    Record sources must decode as JSON documents,
    JSONL rows, or rows that are one marker; blank rows carry no references.
    Retained payload sources accept raw bytes and scan their exact tool blob
    markers; a complete JSON payload also exposes its structured references.
    A file in a {!Dated_tree} that its store did not write has no format to
    decode: the blobs its text names by digest are live, and the report names
    the file.
    A lock file below a store ({!Fs_compat.is_lock_name}) holds no record and
    is not read. Nor is a Finder file ({!finder_metadata_name}) below one.
    An undecodable row, malformed reference, file no store wrote whose digests
    cannot be seen, scan failure, or candidate-store failure aborts visibly
    before deletion. Parse failure leaves the previous
    candidate snapshot intact. An unlink failure is reported during deletion;
    earlier candidate deletions may already have succeeded.

    The blob store is one per BasePath and the consumers write under the same
    BasePath's [<base>/.masc]; a hash is live when any consumer there
    references it. *)

type mode =
  | Observe_only
  | Delete_previous_candidates

val finder_metadata_name : string

val is_skippable_scan_name : string -> bool
(** Unpublished writes, lock files, and Finder metadata: names no durable
    scan below a store should read as source rows. *)
(** [.DS_Store], the name the macOS Finder writes in any directory it opens.
    No MASC module writes it. A scope excludes it by this name
    ([Finder_metadata]), and a scan does not read a file of this name below a
    store. *)

type error =
  | Durable_source_stat_failed of
      { path : string
      ; reason : string
      }
  | Durable_source_read_failed of
      { path : string
      ; reason : string
      }
  | Durable_source_parse_failed of
      { path : string
      ; line : int
      ; detail : string
      }
  | Malformed_artifact_reference of
      { path : string
      ; line : int
      ; offset : int
      ; detail : string
      }
  | Malformed_structured_artifact_reference of
      { path : string
      ; line : int
      ; detail : string
      }
  | Artifact_manifest_read_failed of
      { sha256 : Agent_core_sha256.t
      ; reason : string
      }
  | Artifact_manifest_invalid of
      { sha256 : Agent_core_sha256.t
      ; detail : string
      }
  | Candidate_snapshot_invalid of
      { path : string
      ; detail : string
      }
  | Candidate_snapshot_read_failed of
      { path : string
      ; detail : string
      }
  | Candidate_snapshot_write_failed of
      { path : string
      ; detail : string
      }
  | Blob_listing_failed of Tool_blob_store.list_error
  | Blob_delete_failed of Tool_blob_store.delete_error
  | Scope_place_unreadable of
      { path : string
      ; reason : string
      }

type report =
  { live_references : int
  ; blobs_observed : int
  ; candidates_recorded : int
  ; deleted : int
  ; (** Names the scope left unclassified. A run that sees any of these
        deletes nothing in either mode — the stores behind these names are
        not read for live references, so their blobs must stay — and the
        offline run keeps the closed-classification guarantee the in-server
        sweep has. *)
    unclassified : string list
  ; foreign_files : string list  (** The scan's {!foreign_files}. *)
  }

val error_to_string : error -> string

(** {1 Scope}

    What a scan reads. Every direct entry of three places is
    classified: [<base>/.masc], the directories a {!Place} names below it,
    and the config [keepers/] directory. This library sits below the modules
    that make the names, so the value comes from the caller
    ([Server_tool_blob_scope.scope] in production). *)

(** Why a store holds no reference the scan must read. *)
type exclusion =
  | Blob_store  (** The blob store a sweep deletes from. *)
  | Sweep_record  (** This sweep's own records. *)
  | Truncated_copies
      (** Tool results cut to 500 bytes. A cut reference cannot be decoded,
          and no code reads one back. *)
  | Finder_metadata  (** A [.DS_Store] the macOS Finder writes. *)
  | Other_media_store  (** A store its own maintenance command sweeps. *)
  | Operator_config  (** Configuration an operator edits. *)
  | Repository_mirror
      (** Source repository clones. A reference there is source text. *)
  | Vendor_client_home
      (** Private third-party CLI homes (credentials, caches, symlinks, and
          vendor transcripts). MASC never resolves blobs from them; its own
          authoritative stores under [keepers/], [tool_calls/], and
          [wire-capture/] remain in scope. *)
  | Unpublished_write  (** An atomic write's staging file. *)
  | Writes_no_reference
      (** A store whose producer writes no tool blob reference. *)
  | Attachment_references_only
      (** A store that writes no tool blob markers (for example Markdown wiki
          pages, tasks, or goals) so tool-blob JSON scanning excludes it, while
          {!attachment_consumer_paths} includes it for attachment GC
          reachability. *)
  | Repairable_pointer
      (** It names a blob that stores in scope own. When the blob is gone,
          its producer writes it again from another store. *)

type tree_file =
  | Record
  | Private_config
  | Receipt of (string -> bool)
  | Journal of
      { wal_name : string
      ; authority_name : string
      ; fold :
          'a.
          authority:string ->
          wal:string ->
          init:'a ->
          f:('a -> seq:int -> Yojson.Safe.t -> 'a) ->
          ('a, string) result
      }

type tree_policy =
  { classify_file : root:string -> path:string -> tree_file
  ; exclude_directory : root:string -> path:string -> exclusion option
  }
(** The classified store can contain a private tree belonging to a different
    writer. [exclude_directory] is consulted only for directories below the
    store after lstat. Neither a file nor a link can claim the exemption. *)

type source =
  | Tree  (** Every regular file below the entry is read. *)
  | Classified_tree of tree_policy
      (** A store whose owner also writes non-JSON files. [Record] keeps
          the ordinary scan. [Private_config] is never opened. A [Receipt]
          must pass the owner's check on its complete bytes or the scan
          fails. Both the log and the adjacent authority are [Journal].
          They must occur in the same directory listing. The scan reads
          the pair once through the owned-file boundary, then folds over
          the owner's checked JSON records. Excluded directories are never
          entered. Symbolic links encountered in the scan remain errors. *)
  | Dated_tree of
      { is_day_file : month:string -> file:string -> bool
      ; is_side_file : string -> bool
      }
      (** A store of day files, [<month>/<file>] below the entry, as
          [is_day_file] tells by their writer's grammar. [is_side_file] tells
          the entries the store's owner keeps beside the months. These files
          are read like those of a {!Tree}, so one that does not decode stops
          the scan.

          No store wrote any other file there, except the names no scan reads.
          A capture a person saved by hand is such a file. It can name blobs,
          but in no format the scan knows, so every 64 hex digits in a row that
          name a stored blob keep it, and its children when it is a manifest.
          {!foreign_files} names the file. When its digests cannot be seen (it
          is unreadable, a symbolic link, or not text), or a blob it names
          cannot be checked for being a manifest, nothing may be deleted:
          {!live_references} returns [Error], and {!live_references_resilient}
          an {!Unpinnable_malformed_blob_ref}. *)
  | Tree_with_blob_bodies
      (** Like {!Tree} for tool-blob scanning, and additionally exposed via
          {!blob_body_consumer_paths} so attachment GC dereferences the
          referenced {!Tool_blob_store} body blobs (for example published
          artifact bodies that embed attachment IDs). *)
  | Payload_tree
      (** Retained raw bytes below the entry. Complete JSON is traversed;
          other payloads are scanned as text for exact tool blob markers.
          Malformed recognized references still stop the scan. *)
  | File  (** The entry is one file; absent, it holds nothing. *)
  | Request_records
      (** Verification request records. The server writes them and they hold
          the producer's text, so a string in them is never read as a marker.
          The only reference read is the [blob] member of an [artifact_body]
          item under [output.submitted_evidence], which is the one place the
          evidence store writes a reference. A body item without a well
          formed reference stops the scan. *)

type classification =
  | In_scope of source
  | Excluded of exclusion

(** Reads one file with its producer's decoder and gives back the JSON the
    scan reads references from. An absent file, and bytes the producer itself
    discards, are [Ok None]. [Error] is a file the producer cannot read. *)
type keeper_file_decoder = string -> (Yojson.Safe.t option, string) result

type entry =
  | Store of
      { name : string
      ; classification : classification
      }  (** The entry with this exact name. *)
  | Keeper_files of
      { suffix : string
      ; reason : exclusion
      }  (** Config [keepers/] files named [<keeper><suffix>]. *)
  | Decoded_keeper_files of
      { suffix : string
      ; decode : keeper_file_decoder
      }
      (** Config [keepers/] files named [<keeper><suffix>], in scope. The scan
          reads each through [decode]; a file [decode] cannot read ends the
          scan with [Durable_source_read_failed]. *)
  | Names of
      { matches : string -> bool
      ; reason : exclusion
      }  (** Names a producer's own grammar recognizes. *)
  | Place of
      { name : string
      ; entries : entry list
      }  (** A directory whose direct entries are classified one by one. *)

(** A name made from another entry's name. It takes that entry's
    classification. *)
type derived_name =
  | Suffix of string  (** [<base><suffix>]. *)
  | Parsed of (string -> string option)
      (** A producer's grammar returns the base name. *)

type scope =
  { workspace : entry list  (** Direct entries of [<base>/.masc]. *)
  ; config_keepers_dir : base_path:string -> string
  ; config_keepers : entry list
  ; derived : derived_name list
  ; record_kind_is_receipt : string -> bool
      (** Recognizes keeper tool-call-log [record_kind] words, injected by
          the keeper layer that owns [Keeper_tool_call_row.record_kind]
          because this library sits below it. Receipt payload fields are
          excluded from the reference scan only for kinds this recognizes;
          an unrecognized kind keeps its payloads scanned (fail-closed:
          blobs stay live). *)
  ; official_envelope_recognizer : (string * Yojson.Safe.t) list -> bool
      (** Recognizes official-client context envelopes, injected by the
          keeper layer that owns the codec schema because this library sits
          below it. An unrecognized envelope keeps the generic scan. *)
  ; submitted_evidence_blob_of_yojson :
      Yojson.Safe.t -> (Tool_output.artifact_ref option, string) result
      (** Typed submitted-evidence decoder injected by the layer that owns
          the snapshot vocabulary. It yields the stored-whole body reference
          of an artifact-body item and [None] for every other item. [Error]
          is an artifact-body item it cannot decode, and stops the scan. *)
  }

val dirname : string
(** The directory below [<base>/.masc] that holds this sweep's records. *)

type place =
  | Workspace of string list
      (** The directory these segments name below [<base>/.masc]. *)
  | Config_keepers

type unclassified_entry =
  { place : place
  ; name : string
  }

val unclassified_entry_to_string : unclassified_entry -> string

val unclassified_entries :
  base_path:string -> scope -> (unclassified_entry list, error) result
(** The direct entries of every place that no entry of [scope] classifies,
    sorted by name within a place. A name that matches two entries, directly
    or through two derived names, is unclassified. An absent place has no
    entries. *)

val consumer_paths : scope -> base_path:string -> string list
(** The path of every store [scope] puts in scope. *)

val attachment_consumer_paths : scope -> base_path:string -> string list
(** All {!consumer_paths} plus stores excluded with
    {!Attachment_references_only} (such as wiki pages, tasks, and goals), used
    by {!Tool_blob_sweep.scan_attachment_reachability}. *)

val blob_body_consumer_paths : scope -> base_path:string -> string list
(** The paths of stores classified as {!Tree_with_blob_bodies} whose referenced
    {!Tool_blob_store} body blobs must also be scanned for attachment IDs. *)

val live_sha256s_in_tree :
  base_path:string -> root:string -> (Agent_core_sha256.t list, error) result
(** Collect every {!Tool_blob_store} SHA-256 referenced by regular JSON files
    under [root] (using the same strict ownership-checked directory walk as
    {!live_references}). Absent [root] returns [Ok []]. *)

val candidate_snapshot_path : base_path:string -> string
val run :
  base_path:string ->
  scope:scope ->
  mode:mode ->
  (report, error) result

type live_references
(** What one complete scan of the durable-consumer registry holds live: tool
    artifact references, with the children of the manifests they name, and
    history [Stored] media sources, kept as two kinds. A digest in a file no
    store wrote ({!Dated_tree}) does not say its kind and counts as both. *)

type malformed_reference_warning =
  | Pinned_legacy_blob_ref of
      { path : string
      ; line : int
      ; detail : string
      ; pinned_sha256 : Agent_core_sha256.t option
      }
      (** A non-canonical or legacy [_blob]/history stored object whose valid
          [sha256] (if any) was defensively pinned live and whose sibling
          fields were scanned so observation and safe reclamation of unrelated
          unreferenced blobs can continue. *)
  | Unpinnable_malformed_blob_ref of
      { path : string
      ; line : int
      ; detail : string
      }
      (** A malformed structured [_blob]/history stored object whose [sha256]
          was missing or invalid and therefore could not be pinned. Callers
          must treat this as fail-closed and refuse blob deletion while still
          recording observation telemetry. The same holds for a file no store
          wrote whose digests cannot be seen, and for a blob named without a
          media type that cannot be checked for being a manifest. *)

val malformed_reference_warning_to_string : malformed_reference_warning -> string

val live_references :
  base_path:string ->
  scope:scope ->
  (live_references, error) result
(** The scan {!run} deletes against, with the same arguments and failures. *)

val live_references_resilient :
  base_path:string ->
  scope:scope ->
  (live_references * malformed_reference_warning list, error) result
(** Resilient variant used by the in-server sweep ({!Tool_blob_sweep}).
    Malformed legacy structured [_blob] wrappers are defensively pinned when
    they carry a valid [sha256] (and reported as warnings rather than aborting
    the scan), while unpinnable malformed [_blob] objects emit
    {!Unpinnable_malformed_blob_ref} so the caller blocks deletion fail-closed.
    Malformed text [[masc:blob ...]] markers and unreadable stores still return
    [Error]. *)

val foreign_files : live_references -> string list
(** The path of every file in a {!Dated_tree} that no store wrote, in the order
    the scan met them. *)

val fold_live_sha256 :
  live_references -> init:'a -> f:('a -> Agent_core_sha256.t -> 'a) -> 'a
(** Folds the digest of every live reference. A digest named both by a tool
    artifact reference and by a history source is folded once per reference,
    and once more when a file no store wrote names it.
    The in-server sweep ({!Tool_blob_sweep}) builds its live digest set from
    this. *)

val names_a_blob : base_path:string -> path:string -> Yojson.Safe.t -> bool
(** Whether a scan that reads [json] in the file at [path] finds a live
    reference. One that it would refuse as malformed counts. *)

val holds_history_media : live_references -> sha256:Agent_core_sha256.t -> bool
(** Whether a durable consumer holds a history [Stored] source with this
    digest. A tool artifact reference to the same bytes does not count; a file
    no store wrote ({!Dated_tree}) that names the digest does. *)
