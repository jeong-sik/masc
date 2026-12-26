(** The recent activity events anyone may see, kept for ten seconds.

    An event about a Board post is public only while its post is, so a kept
    window is served only while every parent it was filtered by is unchanged. *)

val read : Workspace.config -> (Activity_graph.newest, Dated_jsonl.read_error) result
(** The kept window, or a new one: the public events among the newest 1,000.
    A new one reads the activity store, so call this on a worker. *)

val kept : Workspace.config -> Activity_graph.newest option
(** The window {!read} would answer without reading. Takes no lock. *)

val invalidate : base_path:string -> unit
(** Drop this workspace's window. The event writer's notice goes out after
    this, so a reader it wakes reads again. *)

module For_testing : sig
  type cache
  val make_cache : unit -> cache
  val refresh :
    config:Workspace.config -> now:(unit -> float) -> cache:cache ->
    (Activity_graph.newest, Dated_jsonl.read_error) result
end
