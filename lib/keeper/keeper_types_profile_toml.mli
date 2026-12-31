include module type of struct include Keeper_types_profile_toml_parser end

type keeper_toml_error_kind =
  | Read_error
  | Parse_error
  | Profile_error of Keeper_toml_key.t option
      (** The rejected setting, when the declaration names a known field. *)
  | Invalid_name
  | Invalid_file_name
      (** The file stem is not a Keeper name, so the file declares no Keeper. *)
  | Declaration_not_found of string
      (** The keeper name that has no [keepers/<name>.toml]. *)
  | Unknown_allow_tool of string list
      (** [keeper.tools.allow] entries no descriptor offers the model. *)
  | Unknown_deny_tool of string list
      (** [keeper.tools.deny] entries no descriptor offers the model. *)

type keeper_toml_load_error =
  { keeper_path : string
  ; failing_path : string
  ; kind : keeper_toml_error_kind
  ; detail : string
  }

val keeper_toml_error_kind_to_string : keeper_toml_error_kind -> string

val unknown_allow_tools : string list option -> string list
(** The subset of a [keeper.tools.allow] list that names no model-visible
    descriptor. Loading refuses a profile for which this is non-empty; a
    later reader may assert on it, never warn. *)

val unknown_deny_tools : string list -> string list
(** The subset of a [keeper.tools.deny] list that names no model-visible
    descriptor. Loading refuses a profile for which this is non-empty; a
    later reader may assert on it, never warn. *)
val keeper_toml_load_error_to_string : keeper_toml_load_error -> string
val read_keeper_toml_content : string -> (string, keeper_toml_load_error) result
(** Capture the declaration bytes once, without parsing. *)
val inspect_keeper_toml :
  string -> (string * keeper_profile_defaults, keeper_toml_load_error) result
val inspect_keeper_toml_content :
  path:string ->
  string ->
  (string * keeper_profile_defaults, keeper_toml_load_error) result
(** Inspect only the supplied bytes, without reopening [path]. Successful
    parses share the existing per-file cache only when both path and complete
    content match. Parse/validation errors are not cached. *)
val load_keeper_toml :
  string -> (string * keeper_profile_defaults, keeper_toml_load_error) result

type keeper_toml_discovery =
  | Loaded of
      { keeper_name : Keeper_id.Keeper_name.t
      ; defaults : keeper_profile_defaults
      }
  | Invalid of
      { keeper_name : Keeper_id.Keeper_name.t
      ; error : keeper_toml_load_error
      }
  | Not_a_keeper of { error : keeper_toml_load_error }
      (** The file stem is not a Keeper name ({!Invalid_file_name}). *)

val keeper_toml_discovery_name : keeper_toml_discovery -> Keeper_id.Keeper_name.t option
(** [None] for {!Not_a_keeper}: that file declares no Keeper. *)

(** The [*.toml] paths directly under a keepers directory, sorted by file
    name. A missing directory, or a path that is not a directory, lists
    nothing and warns once per process. A directory that cannot be read raises
    [Sys_error]. *)
val keeper_toml_paths : string -> string list

(** Why the keepers directory gave no list of declarations. Only
    [Directory_missing] says that it holds none. *)
type keeper_directory_error =
  | Directory_missing
  | Not_a_directory
  | Directory_unread of string  (** The system's reason, with the path. *)

val keeper_directory_error_to_string : dir:string -> keeper_directory_error -> string

(** The paths {!keeper_toml_paths} lists, or why there is no list. It warns of
    nothing and raises nothing. *)
val keeper_toml_files : string -> (string list, keeper_directory_error) result

val keeper_toml_stem : string -> string
(** The candidate on disk, including spellings the name decoder refuses. *)

val keeper_name_of_toml_path : string -> (Keeper_id.Keeper_name.t, string) result
(** The Keeper a declaration file is for: a declaration is named by its file,
    [keepers/<name>.toml]. The file is not read. [Error] says why the stem is
    not a Keeper name. *)

(** What one listed declaration file gives discovery. A file whose stem is a
    Keeper name is read: its bytes or their read error, under that name. A
    file whose stem is not a Keeper name is not read; it keeps the reason.
    Only {!keeper_toml_source} builds one, so the name is always the stem's. *)
type keeper_toml_source = private
  | Named_source of
      { path : string
      ; keeper_name : Keeper_id.Keeper_name.t
      ; contents : (string, keeper_toml_load_error) result
      }
  | Not_a_keeper_source of { path : string; reason : string }

val keeper_toml_source :
  path:string -> (unit -> (string, keeper_toml_load_error) result) -> keeper_toml_source
(** Calls [read] only when the stem of [path] is a Keeper name. *)

val read_keeper_toml_source : string -> keeper_toml_source
(** {!keeper_toml_source} reading [path] itself. *)

(** Parse one listed declaration. A file whose stem is not a Keeper name is
    [Not_a_keeper] and is never read. Otherwise a file that fails to read,
    parse, or validate is [Invalid] under its file stem. Both are logged once
    per file and error. *)
val discover_keeper_toml_path : string -> keeper_toml_discovery
val discover_keeper_toml_source : keeper_toml_source -> keeper_toml_discovery
(** Discover from an already read source. Does not reopen the path; errors
    keep the same discovery naming and logging policy. *)

val discover_keepers_toml_with_paths : string -> (string * keeper_toml_discovery) list
val discover_keepers_toml : string -> keeper_toml_discovery list
