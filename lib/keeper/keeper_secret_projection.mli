type t =
  { docker_args : string list
  ; cleanup : unit -> unit
  }

type secret_scope =
  | Shared_secret
  | Keeper_secret

type secret_root_info =
  { root : string
  ; scope : secret_scope
  }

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
    directories are read; [files/] is not walked.

    Every env reader here, this one included, adds the names a scope's
    [refs.toml] holds ({!Keeper_secret_ref}) with the value the server read
    last. A name both in [env/] and in [refs.toml] of one scope, or a
    reference not read or failed, is an [Error] naming it: the Keeper's
    command is refused rather than run without the value. *)

val env_entries_named :
  base_path:string ->
  keeper_name:string ->
  names:string list ->
  ((string * string) list, string) result
(** {!env_entries_for_keeper} kept to [names]. A reference outside [names] is
    neither looked up nor refused, so a process that read no references (a
    CLI) still gets the file-held values it asks for. An Eio fiber waits while
    a pool worker reads the files. *)

type ref_scope_error =
  { scope_root : string
  ; reason : string
  }

val read_refs_at_start :
  base_path:string ->
  on_read:(unit -> unit) ->
  Keeper_secret_ref.read_summary * ref_scope_error list
(** Read the references of every scope under [.masc/secrets] once. The server
    calls it before Keepers start. A scope whose [refs.toml] does not load is
    returned in the list and not read. *)

val env_entry_in_scope :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  string ->
  (string option, string) result
(** [env_entry_in_scope ~base_path ~keeper_name ~scope name] is the entry one
    scope holds under [name], and [Ok None] when it holds none. The other
    scope is not opened, so what is wrong there neither refuses this entry
    nor shows in the error. {!env_entries_named} overlays both: the Keeper's
    own entry, else the shared one. A caller that treats a shared value
    differently from the Keeper's own asks each scope here. A reference under
    another name is neither looked up nor refused. The Keeper named [base]
    has no {!Keeper_secret} entry: its directory is the shared one. *)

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

val shared_scope_dirname : string
(** The folder, and so the one Keeper name, that means {!Shared_secret}. *)

type scope_contents =
  { env : (string * string) list
  ; files : (string * string) list  (** Container path and content. *)
  ; references : string option  (** [refs.toml] as it is written. *)
  }

val scope_contents :
  base_path:string ->
  keeper_name:string ->
  secret_scope ->
  (scope_contents, string) result
(** What one scope holds on disk, for a move to another server. No reference
    is looked up. *)

val save_references :
  ?create_only:bool ->
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  string ->
  (unit, string) result
(** Writes a scope's [refs.toml]. A name that also has a value in [env/] is an
    [Error]: with both, no command of the Keeper would run. The server reads
    the references when it starts. If [create_only] is true, the write fails
    when the destination already exists. *)

val env_entry_as_stored : name:string -> value:string -> (string * string, string) result
(** The name and value {!set_env_entry} would keep, or why it refuses them. *)

val file_entry_as_stored : container_path:string -> value:string -> (string, string) result
(** The path {!set_file_entry} would keep the value under, or why it refuses. *)

type entry =
  | Env_entry of string
  | File_entry of string  (** By its container path. *)

val holds_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  entry ->
  (bool, string) result
(** Whether writing the entry would replace something. On a disk that ignores
    letter case, another spelling of the name does. *)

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

val create_env_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  name:string ->
  value:string ->
  (unit, string) result
(** Like {!set_env_entry}, with atomic refusal if the destination exists. *)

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

val create_file_entry :
  base_path:string ->
  keeper_name:string ->
  scope:secret_scope ->
  container_path:string ->
  value:string ->
  (unit, string) result
(** Like {!set_file_entry}, with atomic refusal if the destination exists. *)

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
