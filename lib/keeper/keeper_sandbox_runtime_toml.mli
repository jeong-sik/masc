(** The runtime.toml a Keeper's sandbox lanes take their rules from: the SSH
    endpoints and the egress allowlists. *)

val path : base_path:string -> string option
(** The workspace's own file when there is one, or else the one this process
    runs on. *)

val read : string -> (Runtime_schema.config, string) result
(** The error lists every parse error of the file at this path. *)
