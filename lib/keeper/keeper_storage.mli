(** Host-managed folders shared by selected Keepers and Lane installations. The registry
    lives outside the configuration tree Docker exposes to the guest.
    Changes apply on the next request. The folders belong to the operator. *)

val registry_dirname : string
(** ["storage"], directly under [.masc]. Holds operator-owned shared-folder
    registration declarations and host S3 credentials, outside Docker config
    and Keeper exchange directories. *)

type access = Read | Read_write
val access_name : access -> string

type 'keeper granted =
  { keeper : 'keeper
  ; uid : Keeper_id.Uid.t
  ; access : access
  }

type grant = Keeper_id.Keeper_name.t granted

(** An operator-owned installation and the digest of its effective worker
    inputs. The host supplies both from the applied declaration. *)
type lane =
  { installation_id : string
  ; worker_revision : Agent_core_sha256.t
  }

type lane_grant = { lane : lane; permission : access }

type s3_target =
  { config : S3_sigv4.endpoint_config
  ; access_key_hint : string
  }

(** The volume a registered folder is on. A device number holds only while the
    volume stays attached: macOS assigns it on attaching, and can give a number
    that was freed to another disk. It is stored only for a volume that reports
    no UUID. *)
type volume =
  | Volume_uuid of Uuidm.t
  | Device_number of int

type backend =
  | Local_backend of { volume : volume; inode : int }
  | S3_backend of s3_target

type folder = private
  { name : string
  ; path : string
  ; backend : backend
  ; grants : grant list
  ; refused_grants : string granted list
      (** Stored for a name that {!Keeper_id.Keeper_name} refuses. No Keeper
          can have that name, so they let nobody in. The operator sees them
          and can revoke them. *)
  ; lane_grants : lane_grant list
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
val validate_name : string -> (unit, error) result

(** Operator operations. [set] binds the directory's physical identity and
    replaces the entire grant list of one name. A replacement directory needs
    a fresh registration. [remove] unlinks only its declaration. Neither
    creates a shared folder. An empty grant list keeps a registered folder
    private until the operator assigns a Keeper or Lane. *)
val set :
  base_path:string -> name:string -> path:string -> grants:grant list ->
  (unit, error) result

val remove : base_path:string -> name:string -> (unit, error) result
val remove_checked :
  base_path:string -> name:string -> expected_revision:Agent_core_sha256.t ->
  (unit, error) result
val list : base_path:string -> (folder list, error) result

type provider =
  | Local
  | Icloud
  | Dropbox
  | Google_drive
  | Onedrive
  | External_drive

type preset = private
  { id : string
  ; provider : provider
  ; account_label : string option
  ; default_name : string
  ; target_path : string
  ; directory_exists : bool
  ; registered_name : string option
  ; default_name_taken : bool
  }

type register_error =
  | Already_registered
  | Preset_unavailable
  | Invalid_subfolder
  | Storage of error

(** Discover operator-owned local, cloud-sync, and writable external-drive
    preset locations without creating any directory or registry state. Only
    roots owned by the server user without group/other write access (e.g.
    APFS/HFS+/ext4 or mounts with [dmask=0022]; group/world-writable [0777]
    exFAT/FAT32 mounts are excluded) or symlink indirection are returned. When
    [HOME] is unavailable or unwritable (such as headless Linux/container
    deployments), local discovery falls back to an absolute [XDG_DATA_HOME] and
    then to a non-git workspace root. *)
val presets :
  ?home_dir:string -> ?xdg_data_home:string -> ?external_roots:string list ->
  base_path:string -> unit -> (preset list, error) result

(** Register a server-approved preset folder (or one verified single-segment
    subfolder inside it) as an unassigned shared folder. Creates the dedicated
    MASC folder with mode [0700] when absent and refuses to overwrite an
    existing registration name. *)
val register_preset :
  ?home_dir:string -> ?xdg_data_home:string -> ?external_roots:string list ->
  ?name:string -> ?subfolder:string ->
  base_path:string -> preset_id:string -> unit ->
  (unit, register_error) result

type s3_connect_error =
  | S3_already_registered
  | S3_invalid_name
  | S3_invalid_config of S3_sigv4.config_error
  | S3_probe of Keeper_s3_client.probe_error
  | S3_storage of error

type s3_probe_error =
  | Probe_not_found
  | Probe_not_s3
  | Probe_credentials_unavailable
  | Probe_failed of Keeper_s3_client.probe_error
  | Probe_storage of error

(** Validate, live-probe via AWS SigV4, and register an S3 / Cloudflare R2
    bucket as an unassigned shared storage. Stores credentials exclusively in a
    server-owned [0600] file outside Docker config mounts and never writes
    secret keys into the public registration TOML. *)
val set_s3 :
  base_path:string ->
  name:string ->
  provider:S3_sigv4.provider ->
  endpoint:string ->
  region:string ->
  bucket:string ->
  ?prefix:string ->
  ?addressing:S3_sigv4.addressing ->
  access_key_id:string ->
  secret_access_key:string ->
  unit ->
  (unit, s3_connect_error) result

(** Run an on-demand SigV4 connectivity check against an existing S3/R2
    registration using its stored [0600] host credentials. *)
val test_s3 :
  base_path:string -> name:string -> (unit, s3_probe_error) result

(** Read the persisted Keeper identity without creating or repairing it. *)
val current_uid : base_path:string -> Keeper_id.Keeper_name.t -> Keeper_id.Uid.t option

(** Readable operator Keepers with persisted identities whose profiles
    permit the transfer tool. The revision identifies the selected lifetime. *)
val candidates :
  base_path:string -> reads_keeper:(string -> bool) ->
  ((Keeper_id.Keeper_name.t * Agent_core_sha256.t) list, error) result

type change =
  | Grant of
      { keeper : Keeper_id.Keeper_name.t
      ; access : access
      ; keeper_revision : Agent_core_sha256.t
      }
  | Revoke of string  (** The Keeper's name as the registration holds it. *)

(** Change a single name under the same writer lock as [set] and [remove].
    A grant requires a matching physical directory and current Keeper.
    A stale grant can be revoked even if the folder or Keeper has gone, and
    one of [refused_grants] too.
    An existing name cannot be rebound to a new Keeper by changing access. *)
val change_grant :
  base_path:string -> name:string -> expected_revision:Agent_core_sha256.t ->
  reads_keeper:(string -> bool) -> change -> (unit, error) result

type lane_change = Allow_lane of lane_grant | Revoke_lane of string

(** Assign an applied installation, or revoke by declaration id even
    after uninstall. A different revision requires a fresh assignment. *)
val change_lane :
  base_path:string -> name:string -> expected_revision:Agent_core_sha256.t ->
  lane_change -> (unit, error) result

type identity = Current | Replaced | Unverified

type inspection_backend =
  | Local_inspection
  | S3_inspection of s3_target

type inspection = private
  { name : string
  ; path : string
  ; backend : inspection_backend
  ; revision : Agent_core_sha256.t
  ; directory_verified : bool
  ; checked_grants : (grant * identity) list
  ; refused_grants : string granted list
  ; lane_grants : lane_grant list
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

val visible_to_lane : base_path:string -> lane:lane -> ((string * access) list, error) result

type binding_target =
  | Local_target of { directory : string; stat : Unix.stats }
  | S3_target of
      { config : S3_sigv4.endpoint_config
      ; credentials : S3_sigv4.credentials
      }

type binding = private
  { registry : string
  ; target : binding_target
  ; access : access
  }

(** Resolve one name, validate its grant, then check the physical directory.
    File operations must compare the opened directory with [stat]. *)
val resolve :
  base_path:string -> keeper:string -> uid:Keeper_id.Uid.t option -> name:string ->
  (binding, error) result

val resolve_lane : base_path:string -> lane:lane -> name:string -> (binding, error) result
