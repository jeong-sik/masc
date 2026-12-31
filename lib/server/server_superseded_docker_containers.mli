(** Runs {!Keeper_superseded_docker_containers.sweep} beside the server. *)

type t

val create : config:Workspace.config -> t

val pulse : sw:Eio.Switch.t -> t -> unit
(** Starts one pass on [sw] and returns. Does nothing while the pass before it
    still runs, or when this host has no Docker CLI. A container that could
    not be removed is tried again by the next pulse; its warning is not
    repeated while the reason stays the same. *)
