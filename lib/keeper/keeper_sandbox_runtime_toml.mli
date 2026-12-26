(** The runtime.toml a Keeper's sandbox lanes take their rules from: the SSH
    endpoints and the egress allowlists. *)

val path : base_path:string -> string option
(** The workspace's own file, the one the settings screens write, or [None]
    when the workspace holds none. *)

val read : string -> (Runtime_schema.config, string) result
(** The error lists every parse error of the file at this path. On a fiber the
    file is read and parsed on a worker, so two reads that overlap may end in
    either order. *)
