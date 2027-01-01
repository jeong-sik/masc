(** The shim a guest runs commands through: the keeper's work root
    on the host, the shim's names and paths on the host and in the guest, the
    sidecar that says whether the binary is the release's, the
    mount that hands it to a guest, its config, and the environment and
    limits of a remote session.

    [Keeper_sandbox_microvm] includes this module. *)

val keeper_work_root : keeper_name:string -> string

val shim_guest_dir : string

val shim_binary_name : string

val shim_config_name : string

val shim_sidecar_name : string

val shim_sidecar_digest : string -> string
(** Digest field as read by both the installer and the guest check. This
    extracts the field even when it is malformed. *)

(* The installer places the release's shim and, beside it, the
   sha256 the release's SHA256SUMS gave for that asset. The boot reads the
   pair: a binary that does not match its own sidecar is refused by name,
   because a shim the release did not ship is the 2026-09-05 outage waiting
   to recur. No sidecar means a hand-built shim; it runs, and the boot log
   says it was not verified. *)
type shim_provenance =
  | Shim_verified of { sha256 : string }
  | Shim_unverified

type shim_inspection =
  { provenance : shim_provenance
  ; source : Source_identity.scan
  }

val read_shim : dir:string -> (string * shim_inspection, string) result

val inspect_shim : dir:string -> (shim_inspection, string) result

val shim_guest_path : string

val shim_config_guest_dir : string
(** [/opt/masc-exec-shim-config]: where every guest mounts its own image's
    config directory, read-only (RFC guest-shim-config-follows-its-image D4). *)

val shim_config_guest_path : string
(** The config in {!shim_config_guest_dir}: the same path in every guest, so
    an endpoint names it without knowing the guest's image. *)

val shim_config_host_dir : base_path:string -> image:string -> string
(** [<base>/.masc/microvm/shim-config/<image>]: the host directory a guest of
    [image] mounts at {!shim_config_guest_dir}. [image] is a catalog name, so it
    is one directory name. *)

val shim_mount_args : host_dir:string -> config_host_dir:string -> string list
(** The shim directory at {!shim_guest_dir} and the image's config directory
    at {!shim_config_guest_dir}, both read-only. *)

val shim_config_content : Keeper_sandbox_image_catalog.layout -> string
(** The config for a guest whose image has this layout. Only the catalog's
    readers make a layout, so its entries fit on the config's lines. *)

val shim_write_roots : string list
(** The roots besides the request root and [read_roots] that the guest's
    Effect box opens (RFC effect-mode-stays-inside-the-keeper-root D6): the
    build volume, which a guest's Effect commands write. A backend that mounts
    no build volume has no such directory; the shim then gives the entry no
    rule and the request runs. *)

val remote_env_allowlist : string list

val remote_max_concurrent_sessions : int
