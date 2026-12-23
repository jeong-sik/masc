(** The recent activity events anyone may see, kept for ten seconds.

    An event about a Board post is public only while its post is, so a kept
    window is served only while every parent it was filtered by is unchanged. *)

val read : Workspace.config -> Yojson.Safe.t
(** The kept window, or a new one. A new one scans the activity store, so
    call this on a worker. *)

val kept : Workspace.config -> Yojson.Safe.t option
(** The window {!read} would answer without scanning. Takes no lock. *)

val invalidate : base_path:string -> unit
(** Drop this workspace's window. The event writer's notice goes out after
    this, so a reader it wakes scans again. *)

module For_testing : sig
  type cache
  val make_cache : unit -> cache
  val refresh :
    config:Workspace.config -> now:(unit -> float) -> ttl:float -> cache:cache ->
    (keep:(Activity_graph.event -> bool) -> Yojson.Safe.t) -> Yojson.Safe.t
end
