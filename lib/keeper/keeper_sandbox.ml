(** Keeper sandbox contract.

    Keeper-facing tools expose exactly one logical sandbox.  Its host side
    lives under [.masc/playground/], and that path is an implementation
    detail of the backends. *)

type backend = Keeper_types_profile_sandbox.sandbox_profile =
  | Docker
  | Micro_vm
  | Remote_ssh

type t =
  { keeper_name : string
  ; sandbox_id : string
  ; backend : backend
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; host_root_rel : string
  ; host_root_abs : string
  ; container_root : string option
  ; root_arg : string
  }

(* A shared mount has a guest spelling for each host path. A tree the endpoint
   owns has only the host bookkeeping bundle on this side, and the remote
   lane's path translation ([Keeper_remote_path]) owns the endpoint spelling. *)
let tree_location_of_backend = Keeper_types_profile_sandbox.tree_location_of_profile

let sandbox_id_of_name name =
  "keeper:" ^ Playground_paths.sanitize_keeper_name name

(* The playground root of each profile is spelled once, in
   [Keeper_sandbox_config] (#21837). *)
let host_root_rel_of_profile = Keeper_sandbox_config.host_root_rel_of_profile

let host_root_rel_of_meta ~(meta : Keeper_meta_contract.keeper_meta) =
  host_root_rel_of_profile meta.sandbox_profile meta.name

let host_root_abs_of_meta ~(config : Workspace.config)
    (meta : Keeper_meta_contract.keeper_meta) =
  Filename.concat config.base_path (host_root_rel_of_meta ~meta)

let container_root name =
  Keeper_sandbox_config.container_root_of_agent ~agent_name:name

let of_meta ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) : t =
  let backend = meta.sandbox_profile in
  { keeper_name = meta.name
  ; sandbox_id = sandbox_id_of_name meta.name
  ; backend
  ; network_mode = meta.network_mode
  ; host_root_rel = host_root_rel_of_meta ~meta
  ; host_root_abs = host_root_abs_of_meta ~config meta
  ; container_root =
      (match tree_location_of_backend backend with
       | Shared_mount -> Some (container_root meta.name)
       | Endpoint_owned -> None)
  ; root_arg = "."
  }

let sandbox_root_rel_of_meta ~(meta : Keeper_meta_contract.keeper_meta) : string =
  host_root_rel_of_meta ~meta

let sandbox_roots_of_meta ~(meta : Keeper_meta_contract.keeper_meta) : string list =
  [ sandbox_root_rel_of_meta ~meta ]

let storage_lifetime = "persistent_backend_task_overlay"

let context_status_fields (t : t) : (string * Yojson.Safe.t) list =
  [ "sandbox_id", `String t.sandbox_id
  ; "sandbox_backend", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string t.backend)
  ; "sandbox_profile", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string t.backend)
  ; "sandbox_network_mode", `String (Keeper_types_profile_sandbox.network_mode_to_string t.network_mode)
  ; "sandbox_lifetime", `String storage_lifetime
  ; "sandbox_root", `String t.root_arg
  ; "sandbox_paths", `Assoc [ "root", `String t.root_arg ]
  ]
