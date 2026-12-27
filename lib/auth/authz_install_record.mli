(* This module reads and writes the file that tells a
   boot where the external store is. A record that reads as absent when it
   should not lets a boot treat a reverted installation as a new one. *)

(** The install record of one base path (design 8.4): a small file that names
    the external store, the high-water store that lives outside the backup of
    the base path.

    The record sits in the config directory of the user, outside the base
    path, so that a restore of the base path from a backup does not take it
    back in time. The module knows the file and nothing about what the
    external store holds or when a boot reads the record.

    {b File.} [<config dir>/authz-install-<16 hex>.json]. The hex is the start
    of the SHA-256 of the canonical base path: its realpath, by the shorter of
    the two names that macOS can have for it
    ({!Workspace_root.without_data_volume}). So one base path has one file and
    two base paths of one user have two. The file holds two members, the
    canonical base path and the path of the external store, a {!Store_path.t}.
    The reader compares the base path, so a file that was written for another
    base path and is read for this one is {!Corrupt}.

    {b Write.} {!write} replaces the file with
    [Fs_compat.save_file_atomic_strict_staged]: a temporary file with a random
    name, an fsync of its bytes, a rename, and an fsync of the directory. A
    reader sees no file or a whole one, and never reads a temporary file left
    by a write that died. [Fs_compat] does not call [F_FULLFSYNC], so the file
    survives a restart of the process, not a power cut. The file has mode
    0600. Two rules about directories come from the XDG Base Directory
    Specification: a missing directory is created with mode 0700, and a
    directory that is already there keeps its mode. So the config directory
    may be readable by others, which only shows the path of the external
    store.

    {b Config directory.} {!read} and {!write} apply one test to the config
    directory: after its symbolic links are resolved it is a directory that
    belongs to the effective uid of the process and that neither the group nor
    others can write. {!write} refuses a directory that fails the test
    ({!Config_dir_unusable}) before it writes anything, so a record that
    {!write} has put in a directory is a record that {!read} accepts there.
    The test looks at the config directory itself and not at the directories
    above it. That is the range of the owner-checked read of [Fs_compat], and
    design 8.4 says that a party who can write both the config directory and
    the base path is not stopped.

    {b Read.} {!read} gives [None] in two cases: the file is not there and none
    is there for the longer name of the same folder ({!Under_longer_name}), or
    the config directory is not there and no component of its path is a dangling
    symbolic link. A dangling symbolic link on the way to the config
    directory, a symbolic link as the file, a directory, a file with a second
    hard link, a file that another user owns, a config directory that fails
    the test above, and any read error are {!Unreadable}. A file that is there
    is {!Corrupt} when its text is not JSON, when it does not hold exactly the
    two members as strings, when its base path is not this one, or when its
    store path is not a {!Store_path.t}. A caller never treats any of the three
    as an absent record. The file is read with the owner-checked
    read of [Fs_compat], which checks the file and its directory before and
    after the read ([Fs_compat.load_owned_regular_file_with_snapshot]). Design
    8.4 reads the record for a [Fresh_bootstrap], and the boot reads it on
    every start ({!Authz_boot_mode_read}): a base path with no mode event and a
    store that holds one was restored to before its bootstrap (design 5.1, row
    2). So a config directory that fails the test stops every boot.

    {b Blocking.} {!read} and {!write} are blocking and meant for the boot
    sequence, not for a request path. The file replacement and the read of the
    file run on a system thread when they are called from an Eio fiber, and
    the directory calls around them are plain system calls. *)

(** A record that has a place: the config directory and the canonical base
    path it belongs to. *)
type t

type located =
  | No_config_dir
      (** There is no place for a record. Reading gives [None] and writing is
          refused. *)
  | Located of t

type locate_error =
  | Base_path_unresolved of
      { base_path : string
      ; detail : string
      }  (** [Unix.realpath] failed on the base path. *)
  | Base_path_not_utf8 of { canonical : string }
      (** The canonical base path cannot be written into the JSON record. *)
  | Config_dir_not_absolute of { config_dir : string }
      (** A relative config directory names another file for every working
          directory of the process. *)

(** [locate ~config_dir ~base_path] resolves [base_path] to its canonical form
    and names the file. [config_dir] is the absolute path of the [masc]
    directory of the config home of the user, or [None] when neither
    [XDG_CONFIG_HOME] nor [HOME] is known. The module does not read the
    environment: the caller passes [config_dir]. A caller that reads [XDG_CONFIG_HOME]
    ignores a relative value and falls back to [HOME], as the XDG Base
    Directory Specification asks. [locate] refuses a relative [config_dir]
    instead of reading it as an absent record. *)
val locate : config_dir:string option -> base_path:string -> (located, locate_error) result

val locate_error_to_string : locate_error -> string

(** Where the file is expected. A config directory that is a symbolic link is
    followed when the file is opened, and this path keeps the spelling that
    was given. *)
val file_path : t -> string

(** The path of the external store in the one spelling that {!write} writes
    and {!read} accepts: absolute, without a NUL byte, an empty segment, a [.]
    or a [..], without a separator at the end, and valid UTF-8. A boot opens
    the store by this spelling, so it must name one file without doubt: a
    dangling link behind a last separator would read as no store. *)
module Store_path : sig
  type t = private string

  type problem =
    | Not_absolute
    | Holds_nul
    | Not_normal
    | Not_utf_8

  (** The checks run in the order of {!problem}, and the first that fails is
      the answer. *)
  val of_string : string -> (t, problem) result

  val problem_to_string : problem -> string
  val equal : t -> t -> bool
end

(** A path for an external store that is not there yet:
    [<config dir>/authz-stores/authz-hw-<16 hex>-<32 hex>.jsonl]. The first
    hex is the one of the install record, so [scripts/install.sh] finds the
    stores that were made for a base path when it purges the workspace. The
    second is random and each call draws it again, so a store that an earlier
    installation of the same base path left is not in the way of a new one.
    Which store belongs to a log is never read from the name: the install
    record names it.
    [Authz_bootstrap] checks that the path lies outside [base_path], so a
    workspace whose [base_path] contains [config_dir], such as [$HOME], fails
    with [Inside_base_path]. *)
val new_external_store_path : t -> (Store_path.t, Store_path.problem) result

type corruption =
  | Not_json
  | Wrong_members
      (** The text is JSON, but it is not an object with exactly the two
          members, both strings. *)
  | Base_path_differs of { recorded : string }
  | Store_path_invalid of
      { recorded : string
      ; problem : Store_path.problem
      }  (** The recorded store path is not a {!Store_path.t}. *)

type read_error =
  | Unreadable of
      { path : string
      ; detail : string
      }
  | Corrupt of
      { path : string
      ; reason : corruption
      }
  | Under_longer_name of
      { path : string
      ; base_path : string
      ; new_base_path : string
      }
      (** The base path has no record of its own, and [path] is the file for
          [base_path], the longer name macOS has for the same folder
          ({!Workspace_root.data_volume_name}). masc went by that name when a
          workspace was given by it, so the workspace is set up.
          {!Authz_recovery_files.recover} writes the record of [new_base_path],
          the name masc goes by. *)

(** The path of the external store the record names, or [None] when there is
    no record. *)
val read : located -> (Store_path.t option, read_error) result

val read_error_to_string : read_error -> string

(** The places of the external stores that this computer may have. *)
type known =
  { stores : Store_path.t list
        (** What the install records of the config directory name, whatever base
            path each was written for, and then the [.jsonl] files in the
            directory of {!new_external_store_path}. Each once. A record can name
            a file that is not there. *)
  ; unread : read_error list
        (** The records and the paths that could not be read. *)
  }

(** Reads the names and the records of the config directory. [Error] is a config
    directory that fails the test of {!read}, or a directory that cannot be
    listed. *)
val known_stores : t -> (known, read_error) result

(** The file of the install record of another base path that names this store,
    or [None] when every other record names another one. Two records name one
    store when an owner moved a folder and wrote the record of the new path by
    hand. A record that does not read may name it too, so it is an [Error]. *)
val other_record : t -> Store_path.t -> (string option, read_error) result

type forget_error = Not_removed of
  { path : string
  ; detail : string
  }

(** Removes the install record of this base path, whatever it holds, and the
    one of its longer macOS name ({!Under_longer_name}). [Ok] too when there is
    none. The external store that it named stays, and nothing names it any more.
    The removal is not synced: a power cut can bring the record back, and the
    caller asks again then. A config directory that fails the test of {!read} is
    an [Error] and nothing is removed: the next start refuses it whether the
    record is there or not. *)
val forget : t -> (unit, forget_error) result

val forget_error_to_string : forget_error -> string

type write_error =
  | No_config_dir_to_write
  | Config_dir_unusable of
      { dir : string
      ; detail : string
      }
      (** The config directory cannot be created, is not a directory, or fails
          the config-directory test that {!read} also applies. Nothing was
          written. *)
  | Not_replaced of
      { path : string
      ; detail : string
      }  (** The write failed before the rename. The old record, if any, is as it was. *)
  | Replaced_but_not_durable of
      { path : string
      ; detail : string
      }
      (** The rename happened and a later fsync failed. The new record can be
          read, and it is not known to survive a crash. The caller treats the
          write as failed and writes again. *)

(** Writes the record for [external_store] over any record
    the base path has, whatever that record holds. The module does not look at
    the external store. The caller keeps the rule of the design: a first start
    never overwrites a record whose external store already exists.
    {!Authz_recovery_files.recover} does, with a store that agrees with the
    log. *)
val write : located -> external_store:Store_path.t -> (unit, write_error) result

val write_error_to_string : write_error -> string
