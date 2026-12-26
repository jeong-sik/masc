(** [prepare] is the host CLI's private drop folder. A shared location
    instead comes from an operator registration and the running Keeper's
    identity. Neither requires mounting a host directory into the guest. *)
type t
type entry = { name : string; bytes : int; sha256 : string }
type error =
  | Invalid_name
  | Unavailable
  | Unsupported_file
  | Too_large
  | Different_file
  | Publication_incomplete
      (** The file was created but synchronization or cleanup failed. *)
  | Publication_uncertain
      (** Publication cannot be confirmed at the requested location. *)
  | Storage_error of Keeper_storage.error

val dirname : string
(** ["keeper-exchange"], directly under [.masc]. *)

val valid_component : string -> bool
(** Single file name syntax. The transfer operations also reject names
    reserved by the host for unpublished writes. *)
val valid_leaf : string -> bool
val prepare : base_path:string -> keeper:string -> (t, error) result
val host_directory : t -> string
val error_message : error -> string

(** The name of the failure in an answer and in the audit log, such as
    ["not_allowed"] and ["too_large"]. *)
val error_code : error -> string

type location =
  | Private
  | Shared of { storage : string; directory : string list }

type folder
type listing =
  { files : (string * int) list
  ; directories : string list
  ; unavailable : string list
  }

(** Resolve once per request, before accessing sandbox data. A read-only
    binding never authorizes publication. No host path comes from the model. *)
val select :
  base_path:string -> keeper:string -> uid:Keeper_id.Uid.t option ->
  access:Keeper_storage.access -> location -> (folder, error) result

(** Resolve a single registered folder for one applied Lane installation.
    Does not admit a private exchange or an absolute path. *)
val select_lane :
  base_path:string -> lane:Keeper_storage.lane -> storage:string ->
  directory:string list -> access:Keeper_storage.access -> (folder, error) result

val incoming : folder -> max_bytes:int -> (listing, error) result
val receive : folder -> name:string -> max_bytes:int -> (string, error) result

(** Creates one new file. [Invalid_name] also answers a name that would steer
    git ([.git], [HEAD]) and a folder where git keeps a repository, or one
    below it: git started there would take its settings from the new file. *)
val send : folder -> name:string -> content:string -> (entry, error) result
