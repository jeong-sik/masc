(** A Keeper's tree, read where it lives.

    A microVM or remote_ssh Keeper keeps its tree on its endpoint, and the
    host playground holds none of it (#57136). These read one directory
    level, or a file's prefix, there, through the same read lane
    {!Keeper_sandbox_read_backend} reads files with: a microVM guest only if
    it is already running, an SSH endpoint read-only.

    Each read also names the physical place it reached, as components under
    the root. A symlink can lead to a place the caller refuses by name (a
    secret such as [.env] or [.git]); the name a request spelled does not
    show that, and the host cannot resolve a path that only the endpoint
    has. *)

type 'refusal error =
  | Refused of 'refusal
  | Not_running of string
      (** The Keeper's guest was observed absent or stopped. A read does not start it. *)
  | Unreadable of string
      (** The lane did not run the read: the guest or the endpoint could not
          be reached, the endpoint failed, the path is not in the Keeper's
          tree, or the output was not the script's. *)

val error_of_command_failure : Keeper_sandbox_read_backend.command_failure -> 'refusal error

(** [components_under ~root path] is [path] as components below [root], or
    [None] when it is not [root] or below it. A root of [/] holds every
    absolute path. *)
val components_under : root:string -> string -> string list option

(** {1 One directory level} *)

type kind =
  | Directory  (** A directory reached without following a symlink. *)
  | Other  (** Anything else, a symlink included. *)

type entry = { name : string; kind : kind }

type listing = {
  entered : string list;  (** The directory listed, as physical components under the root. *)
  entries : entry list;
      (** Directories first, each kind in byte order, as the endpoint gave them. *)
  truncated : bool;  (** The entries reached their byte bound; entries past it are missing. *)
}

(** Why the endpoint listed nothing, each with its own exit code. *)
type list_refusal =
  | Directory_missing  (** Nothing at the path. *)
  | Not_a_directory  (** The path names something other than a directory. *)
  | Enter_failed  (** The directory could not be entered or read (permission). *)
  | Outside_root
      (** The directory entered lies outside the admitting root: a symlink
          on the way led out of the tree. *)
  | Unresolved
      (** The endpoint could not resolve the root or the directory entered,
          so containment was not proven. *)
  | Root_moved
      (** The root no longer resolves to the directory it was configured as. *)

val exit_of_list_refusal : list_refusal -> int
val list_refusal_of_exit : int -> list_refusal option
val list_refusal_to_string : list_refusal -> string

(** The [sh] argv that lists [dir] when it lies under [root]. Containment
    is decided on the directory the shell entered, and the listing reads
    that same working directory, so a symlink swapped in after the check is
    not followed. The output is the entered directory's physical path, then
    records [d <name>] (all of them first) and [o <name>], each ended by
    NUL. The records stop at [max_bytes]. *)
val list_argv : root:string -> dir:string -> max_bytes:int -> string list

(** Read {!list_argv}'s output. A record cut by the byte bound is dropped and
    marks the listing [truncated]; any other record that is not [d] or [o]
    and a name, or an entered path outside [root], is an [Error]. *)
val parse_listing : root:string -> max_bytes:int -> string -> (listing, string) result

(** List the directory at [host_path], a host spelling under the Keeper's
    playground. *)
val list :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  max_bytes:int ->
  timeout_sec:float ->
  unit ->
  (listing, list_refusal error) result

(** {1 A file's prefix} *)

type opened_file = {
  opened : string list;  (** The file opened, as physical components under the root. *)
  content : string;  (** At most the [max_bytes] asked for, exact bytes. *)
}

(** The [sh] argv that opens [path] under [root] with
    {!Keeper_sandbox_read_backend.confined_open_prelude}, prints the opened
    file's physical path and a NUL, then at most [max_bytes] of it. *)
val read_prefix_argv : root:string -> path:string -> max_bytes:int -> string list

(** Read {!read_prefix_argv}'s output. *)
val parse_opened : root:string -> string -> (opened_file, string) result

(** Read at most [max_bytes] of the file at [host_path], a host spelling
    under the Keeper's playground. *)
val read_prefix :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  max_bytes:int ->
  timeout_sec:float ->
  unit ->
  (opened_file, Keeper_sandbox_read_backend.confined_open_refusal error) result
