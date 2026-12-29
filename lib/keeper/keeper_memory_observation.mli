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

(** Capture the writer before opening the file and retain the exact
    bytes used by the ordinary projection. *)
val read
  :  config:Workspace.config
  -> keepers_dir:string
  -> keeper_id:string
  -> (t, string) result

val snapshot : t -> snapshot option

(** Call after consulting any dependent journal rows. An empty warning
    requires a single open interval and matching revision and digest. *)
val finish : ?journal:Librarian_archive.journal -> t -> assessment

(** A selection reads ordinary memory before and after the external
    evaluation. The two reads need equal snapshot identities even when
    their ordinary projections compare equal. *)
type sample

val sample
  :  config:Workspace.config
  -> keepers_dir:string
  -> keeper_id:string
  -> (Keeper_memory_os_current.t option, string) result * sample

(** Failed or unverifiable ordinary reads never enter the selection
    request. Source-bound candidates have their own verification. *)
val admit : sample -> ordinary:bool -> bool
val reconcile : sample -> sample -> assessment

val fields : assessment -> (string * Yojson.Safe.t) list
