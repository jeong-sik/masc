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

val reported_source : string -> (string * int option) option
(** Parse a complete [source@timestamp] stamp. An unknown timestamp gives
    [Some (source, None)]. An invalid stamp, including stray whitespace,
    gives [None]. *)

val readings : package:string -> stamp:string option -> Yojson.Safe.t
(** The station card's version, local publication time and short commit.
    [stamp] is the host's unmodified build stamp, or [None] if absent.
    An absent or invalid stamp leaves the comparison unknown. An absent
    publication record gives only an unknown version, as does a damaged
    record, which also produces a warning. *)

val manifest : t -> string
(** The exact bytes of the original [addons/radio/lane.toml]. *)

val files : t -> string list
(** Paths relative to [addons/radio], in package order. *)

val stamp : t -> generated:string list -> (string, string) result
(** Write [source.json] only for inputs matching the pinned commit.
    Return a digest only for the exact staged inputs plus the named
    generated files. A development preview can carry unstamped changes. *)

val digest : string -> (string, string) result
(** Require an owned package tree with no group or other write access,
    then compute the digest of its relative filenames and contents. *)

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
