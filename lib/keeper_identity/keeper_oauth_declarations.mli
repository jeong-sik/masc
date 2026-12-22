(** Every provider declared under [config/identity/] and the runtime config
    root's [identity-overrides/] / [identity/] directories.

    One reader, because two would drift: an operator screen and a Keeper's
    turn have to agree about what is on offer, and they cannot if each walks
    the directory its own way.

    Precedence when runtime directories are configured:
    1. [<overrides_dir>/<id>.toml] — operator overrides that survive upgrades.
    2. [<identity_dir>/<id>.toml] — synced shipped files (including live edits
       before the next boot promotes them) and operator-added custom providers.
    3. Binary-embedded [config/identity/<id>.toml] defaults.

    A file that cannot be read is carried rather than dropped. A shorter list
    with no reason for it is how an operator ends up reading code to find out
    why the provider they declared is not there. *)

type declaration =
  | Declared of Keeper_oauth_provider.t
  | Unreadable of { id : string; problem : string }

type runtime_dirs =
  { identity_dir : string option
      (** Managed [<config-root>/identity] directory when [Managed_asset_sync]
          converged it cleanly; [None] falls back directly to embedded assets
          for shipped providers (while still honoring [overrides_dir]). *)
  ; overrides_dir : string
  ; client_setup_dir : string option
      (** Managed [<config-root>/identity-client-setup] directory when synced
          cleanly; [None] reads setup guides from embedded assets only. *)
  }

val set_runtime_dirs : runtime_dirs -> unit
(** Configure the runtime directories read ahead of binary-embedded defaults.
    Called by server bootstrap after [Managed_asset_sync] converges the shipped
    copies. All directory and file reads enforce no-follow ownership boundaries
    via {!Fs_compat}. *)

val clear_runtime_dirs : unit -> unit
(** Reset to binary-embedded defaults only (test isolation and engine reset). *)

val runtime_dirs : unit -> runtime_dirs option

type edit_promotion =
  | Promoted of { key : string }
  | Override_exists of { key : string }
  | Not_promotable of { reason : string }

val promote_file_edit :
  overrides_dir:string ->
  client_setup_dir:string option ->
  file:string ->
  embedded:string ->
  edited:string ->
  edit_promotion
(** Validate an operator's edit to a managed [<identity_dir>/<id>.toml] file
    and promote it atomically into [<overrides_dir>/<id>.toml] so the managed
    copy can be reset to the distribution bytes while the override stays active
    across upgrades. Invalid TOML or existing differing overrides are refused
    so [Managed_asset_sync] preserves the edit beside the file instead. *)

val id_of : declaration -> string

val all : unit -> declaration list
(** Sorted by id, so two screens list them the same way.

    With runtime directories configured, the list is read once and kept until
    a file in one of them is added, changed or removed: a call looks at the
    directories and opens no file. A list with an [Unreadable] declaration is
    not kept, so the next call tries that file again. *)

val find : string -> declaration option
