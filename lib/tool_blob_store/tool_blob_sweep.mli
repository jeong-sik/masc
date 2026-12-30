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

val names_stored_bytes : base_path:string -> path:string -> Yojson.Safe.t -> bool
(** Whether [json], stored in the file at [path] of an in-scope store, names a
    tool result or an attachment. A tool result counts when the scan would keep
    it for this record. A bare digest names neither: in a file a store writes,
    only the [vision-kept-maintenance] command looks for one. *)
