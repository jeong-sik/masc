(** Files exchanged between the trusted host and a single Keeper. The sandbox
    sees file names, never a host path or a volume belonging to another Keeper. *)
type t
type entry = { name : string; bytes : int; sha256 : string }
type error = Invalid_name | Unavailable | Unsupported_file | Too_large | Different_file

val valid_leaf : string -> bool
val prepare : base_path:string -> keeper:string -> (t, error) result
val host_directory : t -> string
val incoming : t -> max_bytes:int -> ((string * int) list * string list, error) result
val receive : t -> name:string -> max_bytes:int -> (string, error) result
val send : t -> name:string -> content:string -> (entry, error) result
val error_message : error -> string
