type t =
  { docker_args : string list
  ; cleanup : unit -> unit
  }

type secret_root_info = { root : string }

type secret_scope =
  | Shared_secret
  | Keeper_secret

val secret_root : base_path:string -> keeper_name:string -> string

val secret_roots : base_path:string -> keeper_name:string -> secret_root_info list
(** Effective secret roots in projection order. The workspace-level
    [secrets/base] root is loaded first and [secrets/<keeper>] overlays it.
    For the literal [base] keeper, the root is returned once. *)

(** Resolution of a Keeper's own secret directory for a workspace purge.
    - [Workspace_keeper_root path]: [<base_path>/.masc/secrets/<keeper>],
      owned solely by this workspace and this Keeper; safe to remove.
    - [Shared_base_scope]: the Keeper name resolves to the shared
      [secrets/base] scope read by every Keeper in the workspace; a purge must
      leave it untouched. *)
type keeper_secret_purge_target =
  | Workspace_keeper_root of string
  | Shared_base_scope

val keeper_secret_purge_target :
  base_path:string -> keeper_name:string -> keeper_secret_purge_target

val strip_one_final_newline : string -> string
(** One final [CRLF], [LF] or [CR] is dropped and the rest is kept as
    written. Env secret entries are read through it, and the Keeper redactor
    derives each file's whole-value form from the same function, so a secret
    saved with Windows line endings is masked the way a Keeper receives it. *)

val local_env_for_keeper :
  ?host_env:string array ->
  base_path:string ->
  keeper_name:string ->
  unit ->
  (string array option, string) result
(** Build the child-process environment for local Keeper execution from
    [secrets/base/env] overlaid by [secrets/<keeper>/env]. The host
    environment is Keeper-scrubbed even when both secret roots are absent; a
    missing root only means there are no env/file overlays from that scope.
    Secret names and values are projected without interpreting a provider,
    product, CLI, or credential format. *)

val env_entries_for_keeper :
  base_path:string ->
  keeper_name:string ->
  ((string * string) list, string) result
(** [secrets/base/env] overlaid by [secrets/<keeper>/env] as name and value
    pairs, for a carrier that sends the values itself instead of handing a
    child process an environment or Docker an env file. Only the [env]
    directories are read; [files/] is not walked. *)

(** One entry of that overlay, and the scope it was read from. *)
type scoped_env_entry = { value : string; scope : secret_scope }

val env_entry_for_keeper :
  base_path:string ->
  keeper_name:string ->
  string ->
  (scoped_env_entry option, string) result
(** [env_entry_for_keeper ~base_path ~keeper_name name] is one entry of what
    {!env_entries_for_keeper} lists, read the same way and in one pass, so
    the value and the scope are of the same moment: the Keeper's own entry
    when that scope has [name], else the shared one. A caller that treats a
    shared value differently from the Keeper's own asks this and not the
    list. For the Keeper named [base] the shared directory is its own, and
    the scope is [Shared_secret]: every Keeper reads that directory.
    [Ok None] when neither scope has the entry. A root that cannot be read
    is [Error], as it is for the list. *)

val docker_args_for_keeper :
  base_path:string ->
  keeper_name:string ->
  container_name:string ->
  unit ->
  (t, string) result
(** Build Docker secret projection arguments. Every configured env/file entry
    follows the same projection contract; this layer does not recognize or
    transform product-specific credentials. *)

val secret_scope_of_string : string -> secret_scope option

val set_env_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  name:string ->
  value:string ->
  (unit, string) result
(** Persist one projected env secret under [secrets/base/env] or
    [secrets/<keeper>/env]. The value is validated with the same single-line
    rules used by local and docker projection. *)

val delete_env_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  name:string ->
  (unit, string) result
(** Remove one projected env secret. Missing files are treated as a no-op;
    symlinks and non-regular entries are rejected. *)

val set_file_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  container_path:string ->
  value:string ->
  (unit, string) result
(** Persist one projected file secret under [secrets/base/files] or
    [secrets/<keeper>/files]. [container_path] must be an absolute container
    path; traversal components and symlink targets are rejected. *)

val read_file_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  container_path:string ->
  (string option, string) result
(** Read back one projected file secret. [Ok None] when there is no such
    file, which is what a Keeper that never had one looks like; an [Error]
    means something is there and cannot be read, and the two must not be
    confused. Symlinks and non-regular entries are rejected on the way in
    exactly as they are on the way out. *)

val delete_file_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  container_path:string ->
  (unit, string) result
(** Remove one projected file secret. Missing files are treated as a no-op;
    symlinks and non-regular entries are rejected. *)

val dashboard_status_json :
  base_path:string -> keeper_name:string -> Yojson.Safe.t

val secrets_dirname : string
(** The default secret directory below [<base>/.masc]. *)
