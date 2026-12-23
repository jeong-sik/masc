(** Keeper_sandbox — Keeper-facing sandbox contract.

    Keeper tools expose exactly one logical sandbox. Its host side lives
    under [.masc/playground/], and that path is an implementation detail
    of the backends. *)

(** {1 Types} *)

type backend = Keeper_types_profile_sandbox.sandbox_profile =
  | Docker
  | Micro_vm
  | Remote_ssh

type t = {
  keeper_name : string;
  sandbox_id : string;
  backend : backend;
  network_mode : Keeper_types_profile_sandbox.network_mode;
  host_root_rel : string;
  host_root_abs : string;
  container_root : string option;
  root_arg : string;
}

(** {1 Backend helpers} *)

val tree_location_of_backend : backend -> Keeper_types_profile_sandbox.tree_location
(** Where the backend's tree lives, which decides every consumer's
    host-vs-remote branch: a Docker container mounts the
    host playground ([Shared_mount]); a microvm guest and an OpenSSH host
    own their tree ([Endpoint_owned]). *)

(** {1 Path resolution} *)

(** [host_root_rel_of_profile sandbox_profile name] returns the
    backend-scoped relative sandbox root for the given profile/name. *)
val host_root_rel_of_profile :
  Keeper_types_profile_sandbox.sandbox_profile ->
  string ->
  string

(** [host_root_rel_of_meta ~meta] returns the backend-scoped relative
    sandbox root for [meta]. *)
val host_root_rel_of_meta :
  meta:Keeper_meta_contract.keeper_meta ->
  string

(** [host_root_abs_of_meta ~config meta] returns the absolute
    backend-scoped sandbox root for [meta]. *)
val host_root_abs_of_meta :
  config:Workspace.config ->
  Keeper_meta_contract.keeper_meta ->
  string

(** [container_root name] returns the in-container path used by the
    hardened Docker backend. *)
val container_root : string -> string

(** {1 Construction} *)

(** [of_meta ~config ~meta] derives the full sandbox record from a
    keeper meta entry. Backend is chosen from [meta.sandbox_profile]. *)
val of_meta :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  t

(** {1 Access control hints} *)

(** Relative roots that tools may touch inside [meta]'s backend-scoped
    sandbox. Currently a single-element list. *)
val sandbox_roots_of_meta :
  meta:Keeper_meta_contract.keeper_meta ->
  string list

(** Single backend-scoped relative root for [meta]. *)
val sandbox_root_rel_of_meta :
  meta:Keeper_meta_contract.keeper_meta ->
  string

(** {1 Dashboard / status output} *)

(** Key-value fields describing the sandbox shape (id, backend,
    profile, network mode, lifetime, root/repos args, overlay
    pattern). Suitable for splicing into a JSON [Assoc]. *)
val context_status_fields :
  t -> (string * Yojson.Safe.t) list
