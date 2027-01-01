(** The station's host paths. These checks create nothing and run no process. *)

val same_version : Unix.stats -> Unix.stats -> bool
(** Compare identity, mode, owner, extent and modification metadata.
    Reading a file may change its access time. *)

val base : string -> (string, string) result
val workspace : base_path:string -> (string, string) result
val config_dir : workspace:string -> string option -> (string, string) result
(** [None] selects the config folder below the resolved .masc root.
    Its final component must be owner-controlled when it exists. *)

val executable : search:bool -> string -> string -> (string, string) result
(** [executable ~search label path] can look up a name on PATH.
    Resolve the parent, keeping the executable's own symlink for virtual
    environments. A stable Homebrew link must name the very same file. *)

val data : string -> string -> (string, string) result
val generator : string -> string -> (string, string) result
val secret : most:int -> string -> string -> (string, string) result
(** Return an absolute path. A secret must be nonempty and private.
    Its contents are never part of the return value or error. *)

val socket : string -> (string, string) result
val soloist : string -> (string, string) result
val spotify : data_dir:string option -> string option -> (string option, string) result
(** Validate the optional default login without pinning its path in the command.
    [Some] names an explicit, validated file. *)

val station : string option -> (string, string) result
(** Read the exact UTF-8 text of station.toml. [None] denotes a station
    configured without an external data directory. *)
