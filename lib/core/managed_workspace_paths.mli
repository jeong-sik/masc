(** Files used by the managed Linux workspace pool. The runtime configuration
    and the embedded installer both use the same base-relative SSH paths. *)

val worker_record : string
val identity_file : string
val known_hosts_file : string

val preference_filename : string
(** The opt-out's name below [<base>/.masc]. *)

val preference : base_path:string -> string
(** The opt-out belongs to this workspace, including before first install. *)
