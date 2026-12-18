(** Server-owned Keeper group configuration under [<config_root>/groups/<id>.toml].

    Implements D1-D2 and D6 storage invariants from
    [RFC-keeper-group-is-a-config-file-that-names-its-goals] alongside
    [RFC-a-patch-cable-connects-named-jacks-across-modules]. *)

type t = {
  id : Patchbay_first_class.slug;
  name : string;
  description : string;
  instructions : string;
  goals : string list;
  required_identities : string list;
      (** [[requires].identity]: ids of [config/identity/<id>.toml] services a
          member should be connected to. A screen shows which members are not;
          nothing refuses a member for it (RFC
          a-production-template-brings-qualified-desks-and-typed-checks D2).
          [[]] when the file has no [[requires]] table. *)
  checks : Keeper_group_check.t list;
      (** [[check.<name>]] tables in file order, each name once (RFC
          a-production-template-brings-qualified-desks-and-typed-checks D3).
          [[]] when the file has none. *)
}

type read_error =
  | Io_error of string
  | Invalid_toml of string
  | Invalid_schema of string

val read_error_to_string : read_error -> string

type membership =
  | No_group
  | Member of t
  | Missing_group of Patchbay_first_class.slug
  | Invalid_group_reference of string
  | Unreadable_group of Patchbay_first_class.slug * read_error

val resolve_membership :
  groups:(Patchbay_first_class.slug, (t, read_error) result) Hashtbl.t ->
  raw_group:string option ->
  membership
(** Resolve a Keeper's [keeper.group] reference into a closed 5-branch state.
    [None] maps to [No_group]. Any [Some raw] that fails {!Patchbay_first_class.validate_slug} maps to
    [Invalid_group_reference raw], preserving the exact stored text. *)

val required_identities_field : string
(** ["[requires].identity"], as messages about {!t.required_identities} name it. *)

val parse_toml : id:Patchbay_first_class.slug -> string -> (t, read_error) result
(** Strictly parse a group TOML document via [Otoml_strings.parse].
    Requires a single top-level [[group]] table containing only [name]
    (required non-blank string), [description] (optional string),
    [instructions] (optional string), and [goals] (optional unique non-blank
    string array). Rejects embedded [id] and any unknown key.

    An optional [[requires]] table may sit beside it, holding only [identity]
    (unique non-blank string array).
    Whether each identity id is a declared service is not checked here: the
    write paths check it, so a stored file still reads when a later release
    stops shipping a service.

    Optional [[check.<name>]] tables each hold [argv] (string array),
    [steps] (string array), an optional [runner] (string), an optional
    [harness_sha256] (string) and an optional [timeout_sec] (integer), and
    nothing else; {!Keeper_group_check.make} decides what the
    values may be. Any other top-level key is refused. *)

val to_toml_string : t -> string
(** Render a canonical TOML 1.0 document that round-trips through
    {!parse_toml}. [[requires]] is rendered only when
    [required_identities] is not empty, and one [[check.<name>]] table per
    definition, in order. *)

val groups_dir : config_root:string -> string
val group_file_path : config_root:string -> id:Patchbay_first_class.slug -> string

val load_one : config_root:string -> id:Patchbay_first_class.slug -> (t option, read_error) result
(** Returns [Ok None] when the group file does not exist ([ENOENT]).
    Non-regular files and I/O errors return [Error (Io_error _)]. *)

val read_one : config_root:string -> id:Patchbay_first_class.slug -> (string option, read_error) result
(** The text {!load_one} parses, read with its checks: [Ok None] only when
    nothing is at the path; anything that is not a regular file, or cannot be
    read, is [Error (Io_error _)]. *)

val load_membership : config_root:string -> raw_group:string option -> membership
(** {!resolve_membership} for one Keeper, reading only the group file its
    [keeper.group] names. A file that does not exist is [Missing_group]; one
    that cannot be read or parsed is [Unreadable_group]. *)

type stored_group_error =
  | Not_a_group_id of string
  | No_group_file of Patchbay_first_class.slug
  | Unreadable_group_file of Patchbay_first_class.slug * read_error

val stored_group_error_to_string : stored_group_error -> string

val resolve_stored_group :
  config_root:string -> string -> (Patchbay_first_class.slug, stored_group_error) result
(** The write-side counterpart of {!resolve_membership}. [raw] is the
    [keeper.group] text a write is about to store. It resolves only when it is
    a valid id whose group file exists and reads when the check runs, so the
    text a write stores from it never reads back as [Invalid_group_reference].
    A group file deleted or damaged after the check, or a Keeper file edited
    outside the server, still reads back as [Missing_group] or
    [Unreadable_group]. *)

type 'a held = {
  value : 'a;
  release_error : string option;
      (** Releasing the lock after the body returned failed with this. The
          body ran to its end and [value] stands. *)
}

val with_group_config_lock :
  base_path:string -> (unit -> 'a) -> ('a held, string) result
(** Run the body holding the group config lock
    ([Config_dir_resolver.config_patch_lock_path]). [Error] means the lock
    directory or the lock could not be taken, and the body did not run.

    Every server write that stores a [keeper.group], or saves or deletes a
    group file, holds this lock from its check through its write: the GraphQL
    group save, delete and assignment, the dashboard config patch, keeper_up
    and the Keeper declaration commit. A group a write checked with
    {!resolve_stored_group} therefore still has its file when the write lands,
    and a delete that found no member leaves none behind. Startup recovery
    writes a pending journal's Keeper file back without this lock, so the
    GraphQL delete also refuses while a journal is pending. Writers that
    leave the group as they find it, such as preset restore and sandbox
    setup, do not take this lock. They hold the Keeper's manifest lock while
    they read the file they write over and while they write, as every
    server write of a Keeper file's contents but startup recovery does, so
    none of them writes back a group another write changed.
    [proofs/group_membership] models this. It shows that a check outside the
    lock, or a delete that ignores a pending journal, can leave a Keeper
    naming a group whose file is gone.

    Lock order: a Keeper's intake fence, then this lock, then the Keeper
    manifest lock, then the runtime config lock. No path takes this lock
    while it holds either of the last two. The lock is not re-entrant: a body
    must not call a write that takes it again, such as keeper_up. *)

type directory_scan = {
  groups : (Patchbay_first_class.slug * (t, read_error) result) list;
  invalid_files : (string * string) list;
  dir_error : string option;
}

val scan_dir : config_root:string -> directory_scan
(** Scan [<config_root>/groups] for [.toml] files, separating valid slug
    entries (sorted by {!Patchbay_first_class.compare_slug}) from non-slug [.toml] filenames (sorted
    lexicographically). A missing directory reports empty lists and
    [dir_error = None]. *)

val save_atomic : config_root:string -> t -> (unit, string) result
(** Validate non-blank [name], unique non-blank [goals] and
    [required_identities], and check names given once. Then read the text
    about to be written with {!parse_toml}, and refuse it when it does not
    read, such as a value holding bytes that are not UTF-8. Only then ensure
    [<config_root>/groups] exists, and write via [Fs_compat.save_file_atomic]. *)

type create_error =
  | Write_refused of string
  | Created_sync_failed of string

val create_atomic : config_root:string -> t -> (unit, create_error) result
(** Apply the same validation as {!save_atomic}, and publish only if the
    destination is still absent at rename time. [Created_sync_failed] means
    the new group is visible but the directory sync did not complete. *)

type delete_error =
  | Group_not_found of Patchbay_first_class.slug
  | Group_has_members of { id : Patchbay_first_class.slug; members : string list }
  | Delete_io_error of string

val delete_error_to_string : delete_error -> string

val delete_group :
  config_root:string ->
  referenced_by:string list ->
  id:Patchbay_first_class.slug ->
  (unit, delete_error) result
(** Delete a group file only when [referenced_by] is empty. When any Keeper
    references [id], returns [Error (Group_has_members _)] without touching the
    filesystem. *)
