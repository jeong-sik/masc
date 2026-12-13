(** Verification - Cross-agent task output verification for MASC

    Based on MAST taxonomy (Cemri et al., 2025, arXiv:2503.13657).
    Task verification is one of the three failure categories. *)

(** {1 Types} *)

(** One non-empty completion-contract statement. There is one semantic value,
    so the wire is the string itself rather than a tagged one-arm union. *)
type criterion = string

val equal_criterion : criterion -> criterion -> bool
val criterion_to_yojson : criterion -> Yojson.Safe.t
val criterion_of_yojson : Yojson.Safe.t -> (criterion, string) result

(** A stored file the current schema cannot read, carried as a value so one
    such file does not decide the fate of the requests beside it. Nothing here
    accepts a superseded schema — an unreadable file stays unreadable. *)
type unreadable_request = {
  unreadable_path: string;
  unreadable_detail: string;
}

val unreadable_to_yojson : unreadable_request -> Yojson.Safe.t

type verification_request = {
  id: string;
  task_id: string;
  output: Yojson.Safe.t;
  criteria: criterion list;
  worker: string;
  created_at: float;
}

val producer_execution : verification_request -> (Runtime_response_identity.t option, string) result
(** The host-captured submitting response retained in immutable request output.
    Missing/null evidence is unknown; malformed or worker-mismatched evidence
    returns a diagnostic error. This accessor does not reject the Task or its
    request. No runtime metadata is consulted. *)

(** What one pass over the request directory found, each readable request as
    the reader keeps it. Callers report both fields: [readable] alone is a
    silent drop, and failing the scan over one entry in [unreadable] loses
    every readable request with it. *)
type 'a scan = {
  readable: 'a list;
  unreadable: unreadable_request list;
}

type request_scan = verification_request scan

(** {1 Serialization} *)

val request_to_yojson : verification_request -> Yojson.Safe.t
val request_of_yojson : Yojson.Safe.t -> (verification_request, string) result

(** {1 Storage} *)

val generate_id : unit -> string

(** [delete_request base_path req_id] removes the verification record for
    [req_id]. Compensation: undo a record write whose Task status commit did
    not land. A missing record is success (idempotent).
    Write/remove attempts drop the listing's exact file key before notifying
    the typed Dashboard commit hook, including uncertain failed attempts.
    Removing a record that is not there changes nothing and notifies no one. *)
val delete_request : string -> string -> (unit, string) result

val load_request : string -> string -> (verification_request, string) result

val load_request_opt : string -> string -> (verification_request option, string) result
(** [Ok None] when [req_id] has no record file. [Error] when the file exists
    but cannot be read or is not a verification request. *)

val check_shown : verification_request -> (unit, string) result
(** [Error] when [created_at] is outside the range [Unix.gmtime] can
    represent, so no reader can show the request. Every reader that lists the
    request store projects through this, so they agree on which requests are
    unreadable. *)

type 'a listing
(** The projections one reader keeps from the request files, each for the
    version of the file (device, inode, size, modification time) it came from,
    together with the projection that made them. {!create_request} and
    {!delete_request} drop the entry for the file they write from every
    listing, however the write ends. *)

val listing : project:(verification_request -> ('a, string) result) -> unit -> 'a listing
(** A new, empty listing whose values all come from [project]. A reader makes
    one and keeps it. *)

val list_projected : 'a listing -> string -> ('a scan, string) result
(** [list_projected listing base_path] walks the request directory and passes
    each readable request through the listing's projection.

    Missing storage is an empty scan. A file the schema cannot read, a file
    [<id>.json] that holds a request whose id is not [<id>], or a request whose
    projection fails, lands in [unreadable] with its path and the reason, and
    every other file lands in [readable]: one bad file does not cost the rest.
    [Error] is reserved for the directory itself being unenumerable, where
    neither list is known. Each unreadable entry increments the
    [persistence_read_drops] counter when it is read.

    A projection is kept in the listing for the version of the file it came
    from, so a file unchanged since the last pass is stat'ed, not read or
    parsed. That includes a file that became unreadable without changing (a
    permission change, a disk error): it keeps its projection until it
    changes. Deterministic content, schema, id-mismatch, or projection errors
    on a readable file are likewise kept for that file version and increment
    [persistence_read_drops] when read; I/O, stat, or permission failures are
    never kept and are retried on every pass.

    A settled directory snapshot validated against in-process write generations
    and the directory's version ([dev], [ino], [size], [mtime], [ctime])
    avoids repeating the directory walk when nothing has changed. Any
    {!create_request} or {!delete_request} invalidates cached snapshots
    immediately. Concurrent walks for the same listing and workspace are
    coalesced before entering the domain pool.

    The walk, the reads and the projection run on the domain pool when one is
    installed ([Domain_pool_ref.submit_cpu_or_inline]), and in the caller
    otherwise. *)

(** What looking up requests by id found. [named] holds the requests that read
    and the files that did not; [absent] holds each id no file is stored for. *)
type 'a named = {
  named : 'a scan;
  absent : string list;
}

val list_projected_ids : 'a listing -> string -> string list -> 'a named
(** [list_projected_ids listing base_path ids] opens the request file of each
    id in [ids] and no other file, and passes each through the listing's
    projection, keeping it for its file version as {!list_projected} does.

    An id whose file does not exist ([ENOENT]) is in [absent]. An id that is
    not a plain file name, a file that cannot be stat'ed or read, a file that
    holds another id, and a request the schema or the projection refuses are in
    [named.unreadable], and each increments the [persistence_read_drops]
    counter. An id asked twice is looked up once, and both lists keep the
    order of [ids]. The lookups run on the domain pool when one is installed. *)

(** {1 High-level API} *)

val create_request :
  base_path:string ->
  task_id:string ->
  output:Yojson.Safe.t ->
  criteria:criterion list ->
  worker:string ->
  ?request_id:string ->
  unit ->
  (verification_request, string) result

module For_testing : sig
  val with_scan_hook : (base_path:string -> unit) -> (unit -> 'a) -> 'a
  (** Observe each full directory walk in {!list_projected} before reading
      request files; restores the previous hook on return or exception. *)

  val with_dir_settle_s : float -> (unit -> 'a) -> 'a
  (** Override the directory timestamp settle margin used to validate cached
      directory snapshots; restores the previous value on return or
      exception. *)
end
