(** Finds and deletes the tool results of the shared {!Tool_blob_store} that
    nothing uses any more.

    A result goes when both hold:
    - no durable record names it. {!Tool_blob_maintenance.live_references_resilient}
      reads the records the scope classifies;
    - nothing wrote or read it for the given time. The mtime of its file says
      so, to {!Tool_blob_store.use_resolution_seconds}, and the sweep waits that
      much longer.

    A model can still hold the address of a result no record names: a shortened
    result in the input of a CLI or ACP session, a shortened line of the recent
    actions or recent work of a request, or the full text of a web page. Reading
    one of these after it was deleted answers that it does not exist. What the
    first three shortened is still in the checkpoint, the tool-call log or the
    conversation; the page has to be fetched again. *)

type report =
  { scan_started_at : float
      (** The mtime of the marker file, so it and the blobs' mtimes come from
          one filesystem clock. *)
  ; scan_seconds : float
  ; live_digests : int
  ; blobs : int
  ; unreferenced : int  (** Blobs no durable record names. *)
  ; unused : int
      (** Unreferenced blobs that nothing used for the given time. *)
  ; unused_bytes : int
  ; unstatable : int
      (** Unreferenced blobs whose file is not a regular file or cannot be
          looked at. They stay. *)
  ; unclassified : string list
      (** {!Tool_blob_maintenance.unclassified_entry_to_string} of each
          entry no rule of the scope covers. The scan does not read them, so
          with one of these {!delete} has nothing to do. *)
  ; foreign_files : string list
      (** {!Tool_blob_maintenance.foreign_files}: files no day store wrote. The
          digests in them are live. *)
  ; malformed_warnings : Tool_blob_maintenance.malformed_reference_warning list
      (** Malformed legacy structured [_blob] references encountered during
          scanning, and foreign files whose digests could not be seen. With a
          {!Tool_blob_maintenance.Unpinnable_malformed_blob_ref} among them
          {!delete} has nothing to do. *)
  }

type error =
  | Scan_failed of Tool_blob_maintenance.error
  | Listing_failed of Tool_blob_store.list_error
  | Marker_failed of
      { path : string
      ; detail : string
      }

val error_to_string : error -> string
val report_to_string : report -> string

val marker_path : base_path:string -> string

type schedule =
  | Due
  | Next_at of float

val schedule : base_path:string -> now:float -> (schedule, error) result
(** [Due] when no scan has opened, or a day has passed since the last one
    opened. A scan that opened and failed counts: the next attempt waits a day
    from its opening. *)

type unused
(** The unused results of one scan. Only {!scan} makes one, and it is empty when
    the scan could not see every reference. *)

val scan :
  unused_seconds:float ->
  base_path:string ->
  scope:Tool_blob_maintenance.scope ->
  (report * unused, error) result
(** Counts, and deletes nothing. It first puts back what an interrupted
    {!delete} left set aside, so no {!delete} may run beside it. Blocking, with
    no Eio effects: run it off the main domain. *)

type deletion =
  { deleted : int
  ; deleted_bytes : int
  ; kept : int  (** Used since the scan, or already gone. *)
  ; failures : int
  ; first_failure : Tool_blob_store.delete_error option
  }

val nothing_deleted : deletion
val add_deletion : deletion -> deletion -> deletion
val deletion_to_string : deletion -> string

val delete : unused -> (unit -> deletion) Seq.t
(** Deletes in parts, one per element. Calling an element is blocking, with no
    Eio effects: run it off the main domain. Stopping between two elements
    leaves the rest to the next scan. A result written or read since the scan
    is kept ({!Tool_blob_store.delete_unused}). *)

(** {1 Attachment reachability} *)

type attachment_reachability =
  { live_sha256s : Set.Make(Agent_core_sha256).t
  ; total_blobs : int
  ; unreferenced_sha256s : Set.Make(Agent_core_sha256).t
  ; scanned_files : int
  }

val scan_attachment_reachability :
  base_path:string ->
  scope:Tool_blob_maintenance.scope ->
  (attachment_reachability, string) result
(** Read-only fail-closed reachability scan for {!Attachment_store}: walks every
    in-scope durable store named by [scope] (including [keeper_chat/*.jsonl],
    [board_posts.jsonl], [board_comments.jsonl], [keepers/], etc.), config
    keeper files, and active ephemeral pins under
    [<base>/.masc/attachments/ephemeral/] for canonical [att_<64hex>]
    references and for the bare [/api/v1/media/<64hex>] and
    [![[media:<64hex>]]] forms the wiki lint accepts
    ({!Media_ref_scan.extract_bare_media_digests}), then computes live and
    unreferenced digests against
    [<base>/.masc/attachments/blobs/]. Fails closed with [Error _] on any
    unreadable directory, consumer file, ephemeral pin dir, or blob shard.
    Deletes nothing. *)

val names_stored_bytes : base_path:string -> path:string -> Yojson.Safe.t -> bool
(** Whether [json], stored in the file at [path] of an in-scope store, keeps a
    blob or an attachment from being reclaimed. Without a file that keeps none,
    the blob and attachment scans answer the same. A bare digest keeps neither:
    in a file a store writes, only the [vision-kept-maintenance] command looks
    for one. *)

type attachment_sweep_report =
  { total_blobs : int
  ; live_blobs : int
  ; unreferenced_blobs : int
  ; deleted : int
  ; retained_within_grace : int
  ; delete_failures : int
  ; blocked_by_unclassified : bool
  }

val sweep_attachments :
  ?min_age_seconds:float ->
  ?now:float ->
  base_path:string ->
  scope:Tool_blob_maintenance.scope ->
  unit ->
  (attachment_sweep_report, string) result
(** Reclaim verified unreferenced {!Attachment_store} blobs older than
    [min_age_seconds] (default 24 hours). The server does not run it: an
    attachment is a person's original, which nothing can make again.
    Fail-closed guarantees:
    - Aborts with [Error _] (deleting nothing) if any consumer file/directory,
      [ephemeral/] directory, or [blobs/] shard cannot be read.
    - Refuses to delete ([blocked_by_unclassified = true], [deleted = 0]) when
      {!Tool_blob_maintenance.unclassified_entries} is non-empty.
    - Retains blobs whose latest blob/sidecar mtime is within [min_age_seconds]
      of [now] and re-verifies ephemeral pins immediately before unlinking. *)
