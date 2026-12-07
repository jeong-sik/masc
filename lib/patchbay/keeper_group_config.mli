(** Server-owned Keeper group configuration under [<config_root>/groups/<id>.toml].

    Implements D1-D2 and D6 storage invariants from
    [RFC-keeper-group-is-a-config-file-that-names-its-goals] alongside
    [RFC-a-patch-cable-connects-named-jacks-across-modules]. *)

type id

val validate_id : string -> (id, string) result
(** Validate a lowercase ASCII slug matching [[a-z0-9]+(-[a-z0-9]+)*] with
    length between 1 and 64 characters. Rejects path separators, uppercase,
    whitespace, leading/trailing hyphens, and consecutive hyphens. *)

val id_to_string : id -> string
val equal_id : id -> id -> bool
val compare_id : id -> id -> int

type t = {
  id : id;
  name : string;
  description : string;
  instructions : string;
  goals : string list;
}

type read_error =
  | Io_error of string
  | Invalid_toml of string
  | Invalid_schema of string

val read_error_to_string : read_error -> string

type membership =
  | No_group
  | Member of t
  | Missing_group of id
  | Invalid_group_reference of string
  | Unreadable_group of id * read_error

val resolve_membership :
  groups:(id, (t, read_error) result) Hashtbl.t ->
  raw_group:string option ->
  membership
(** Resolve a Keeper's [keeper.group] reference into a closed 5-branch state.
    [None] maps to [No_group]. Any [Some raw] that fails {!validate_id} maps to
    [Invalid_group_reference raw], preserving the exact stored text. *)

val parse_toml : id:id -> string -> (t, read_error) result
(** Strictly parse a group TOML document via [Otoml_strings.parse].
    Requires a single top-level [[group]] table containing only [name]
    (required non-blank string), [description] (optional string),
    [instructions] (optional string), and [goals] (optional unique non-blank
    string array). Rejects embedded [id] and any unknown key. *)

val to_toml_string : t -> string
(** Render a canonical TOML 1.0 document that round-trips through
    {!parse_toml}. *)

val groups_dir : config_root:string -> string
val group_file_path : config_root:string -> id:id -> string

val load_one : config_root:string -> id:id -> (t option, read_error) result
(** Returns [Ok None] when the group file does not exist ([ENOENT]).
    Non-regular files and I/O errors return [Error (Io_error _)]. *)

type directory_scan = {
  groups : (id * (t, read_error) result) list;
  invalid_files : (string * string) list;
  dir_error : string option;
}

val scan_dir : config_root:string -> directory_scan
(** Scan [<config_root>/groups] for [.toml] files, separating valid slug
    entries (sorted by {!compare_id}) from non-slug [.toml] filenames (sorted
    lexicographically). A missing directory reports empty lists and
    [dir_error = None]. *)

val load_all : config_root:string -> (id * (t, read_error) result) list
(** Convenience projection returning [(scan_dir ~config_root).groups]. *)

val save_atomic : config_root:string -> t -> (unit, string) result
(** Validate non-blank [name] and unique non-blank [goals], ensure
    [<config_root>/groups] exists, and write via [Fs_compat.save_file_atomic]. *)

type delete_error =
  | Group_not_found of id
  | Group_has_members of { id : id; members : string list }
  | Delete_io_error of string

val delete_error_to_string : delete_error -> string

val delete_group :
  config_root:string ->
  referenced_by:string list ->
  id:id ->
  (unit, delete_error) result
(** Delete a group file only when [referenced_by] is empty. When any Keeper
    references [id], returns [Error (Group_has_members _)] without touching the
    filesystem. *)
