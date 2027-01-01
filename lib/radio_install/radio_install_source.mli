(** The Git inputs of one radio publication. The caller owns the private
    staging directory until all the source and activation checks pass. *)

type t

val stage : root:string -> staging:string -> (t, string) result
(** Resolve HEAD before copying. Collect the tracked radio files and
    [addons/protocol.py] in an empty private directory. Read the original
    [lane.toml] separately, for rendering by the station planner. *)

val head : t -> string
(** The pinned checkout commit, for both preview and publication. *)

val source : t -> string
(** The radio source id to compare with the executable's build stamp. *)

val manifest : t -> string
(** The exact bytes of the original [addons/radio/lane.toml]. *)

val files : t -> string list
(** Paths relative to [addons/radio], in package order. *)

val stamp : t -> (unit, string) result
(** Write [source.json] only when the staged package inputs match the
    pinned commit. A development preview can carry unstamped changes. *)

val digest : string -> (string, string) result
(** Compute the package digest from all its relative filenames and file
    contents, including rendered documents and executable copies. *)

val release : t -> upgrade:bool -> (string, string) result
(** Under the publication lock, recheck HEAD, the staged bytes, both
    entry scripts and the source record. Manual publication requires a
    checkout of main at the current remote tip. An upgrade accepts a
    detached commit already merged into origin/main. Return that HEAD. *)

val contains : root:string -> descendant:string -> commit:string -> (bool, string) result
(** Whether the checkout can establish the specified ancestry. An unknown
    commit does not qualify an upgrade. *)

val installed_commit : package:string -> (string, string) result
(** Read the versioned [source.json] of the installed package. Refuse an
    incomplete or untraceable record, including a shallow boundary. *)
