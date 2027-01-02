(** Evidence for one read of the ordinary Keeper snapshot. Searches
    neither start a writer nor wait for its mailbox. *)

type snapshot =
  Keeper_memory_os_current.t * (unit -> Agent_core.Checkpoint_objects.digest)

type t
type watch
type assessment = Librarian_store.stop Librarian_observation_laws.assessment

(** Check that the same writer published the exact row consumed by a
    workspace inventory, without waiting for or creating a writer. *)
val watch : base_path:string -> keeper_id:string -> watch
val assess_journal : watch -> Librarian_archive.journal -> assessment

(** When the archive scan fails, still check the file before
    admitting current facts. This cannot authorize departures. *)
val assess_snapshot
  :  watch -> (int * Agent_core.Checkpoint_objects.digest) option -> assessment

type read_error = Unreadable of string | Undecodable of string

(** Capture the writer before opening the file and retain the exact
    bytes used by the ordinary projection. *)
val read
  :  config:Workspace.config
  -> keepers_dir:string
  -> keeper_id:string
  -> (t, read_error) result

val snapshot : t -> snapshot option

val identity : t -> (int * Agent_core.Checkpoint_objects.digest) option
(** Revision and exact stored bytes of this read, or [None] for a missing
    snapshot. For an operation spanning model calls, compare the identity
    against a fresh writer observation with {!assess_snapshot}. Keep the
    digest inside the process because the image includes personal rows. *)

(** Call after consulting any dependent journal rows. An empty warning
    requires a single open interval and matching revision and digest. *)
val finish : ?journal:Librarian_archive.journal -> t -> assessment

type replacement = private { into : string; revision : int }

val latest_replacement
  :  binding:Keeper_memory_writers.binding
  -> keeper_id:string
  -> memory_id:string
  -> replacement option
(** After a refused correction, recheck only the same Keeper's latest
    published commit. The journal tail must match the writer's row and
    offset, the snapshot its revision and bytes, in one open interval.
    An absent, changing or uncertain result offers no replacement.
    This post-refusal observation cannot authorize a write. *)

module For_testing : sig
  (** Run [after_read] on the caller between checking the captured files
      and re-sampling the real writer. It cannot supply evidence. *)
  val latest_replacement
    :  after_read:(unit -> unit)
    -> binding:Keeper_memory_writers.binding
    -> keeper_id:string
    -> memory_id:string
    -> replacement option
end

val fields : assessment -> (string * Yojson.Safe.t) list
