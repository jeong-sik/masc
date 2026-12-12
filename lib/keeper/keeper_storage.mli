(** Host-managed folders shared by selected Keeper lifetimes. The registry
    lives outside the configuration tree Docker exposes to the guest.
    Changes apply on the next request. The folders belong to the operator. *)

type access = Read | Read_write
val access_name : access -> string

type grant =
  { keeper : Keeper_id.Keeper_name.t
  ; uid : Keeper_id.Uid.t
  ; access : access
  }

type folder = private
  { name : string
  ; path : string
  ; device : int
  ; inode : int
  ; grants : grant list
  }

type error =
  | Invalid_name
  | Invalid_grants
  | Invalid_config
  | Registry_unavailable
  | Change_unconfirmed
      (** The declaration may have changed. Inspect the registry before retrying. *)
  | Registration_changed
  | Keeper_changed
  | Folder_unavailable
  | Denied

val error_message : error -> string

(** Operator operations. [set] binds the directory's physical identity and
    replaces the entire grant list of one name. A replacement directory needs
    a fresh registration. [remove] unlinks only its declaration. Neither
    creates a shared folder. An empty grant list keeps a registered folder
    private until the operator assigns a Keeper. *)
val set :
  base_path:string -> name:string -> path:string -> grants:grant list ->
  (unit, error) result

val remove : base_path:string -> name:string -> (unit, error) result
val list : base_path:string -> (folder list, error) result

(** Read the persisted Keeper identity without creating or repairing it. *)
val current_uid : base_path:string -> Keeper_id.Keeper_name.t -> Keeper_id.Uid.t option

(** Readable operator Keepers with persisted identities and MASC tools
    enabled. The opaque revision identifies the lifetime offered for selection. *)
val candidates :
  base_path:string -> reads_keeper:(string -> bool) ->
  ((Keeper_id.Keeper_name.t * string) list, error) result

type change =
  | Grant of { access : access; keeper_revision : string }
  | Revoke

(** Change a single name under the same writer lock as [set] and [remove].
    A grant requires a matching physical directory and current Keeper.
    A stale grant can be revoked even if the folder or Keeper has gone.
    An existing name cannot be rebound to a new Keeper by changing access. *)
val change_grant :
  base_path:string -> name:string -> expected_revision:string ->
  reads_keeper:(string -> bool) -> keeper:Keeper_id.Keeper_name.t ->
  change -> (unit, error) result

type identity = Current | Replaced | Unverified

type inspection = private
  { name : string
  ; path : string
  ; revision : string
  ; directory_verified : bool
  ; checked_grants : (grant * identity) list
  }

(** Operator inventory. Verify the registered directory without reading its
    contents. Saved grants describe the host configuration. Checking one
    against private Keeper metadata additionally requires [reads_keeper].
    A refused or inconclusive identity check is [Unverified]. *)
val inspect :
  base_path:string -> reads_keeper:(string -> bool) -> (inspection list, error) result

(** A Keeper sees only the names and permissions it holds. A missing UID
    grants nothing, including when a name matches. *)
val visible :
  base_path:string -> keeper:string -> uid:Keeper_id.Uid.t option ->
  ((string * access) list, error) result

type binding = private
  { directory : string
  ; registry : string
  ; stat : Unix.stats
  ; access : access
  }

(** Resolve one name, validate its grant, then check the physical directory.
    File operations must compare the opened directory with [stat]. *)
val resolve :
  base_path:string -> keeper:string -> uid:Keeper_id.Uid.t option -> name:string ->
  (binding, error) result
