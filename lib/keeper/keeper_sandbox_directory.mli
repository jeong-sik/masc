(** One level of a Keeper's tree, listed where the tree lives.

    A microVM or remote_ssh Keeper keeps its tree on its endpoint, and the
    host playground holds none of it (#57136). This lists one directory
    there, through the same read lane {!Keeper_sandbox_read_backend} reads
    files with: a microVM guest is reached only if it is already running,
    and an SSH endpoint read-only. *)

type kind =
  | Directory  (** A directory reached without following a symlink. *)
  | Other  (** Anything else, a symlink included. *)

type entry = { name : string; kind : kind }

type listing = {
  entries : entry list;  (** In the order the endpoint gave them. *)
  truncated : bool;  (** The output reached its byte bound; entries past it are missing. *)
}

(** Why the endpoint listed nothing, each with its own exit code. *)
type refusal =
  | Directory_missing  (** Nothing at the path. *)
  | Not_a_directory  (** The path names something other than a directory. *)
  | Enter_failed  (** Entering the directory failed (permission). *)
  | Outside_root
      (** The directory entered lies outside the admitting root: a symlink
          on the way led out of the tree. *)
  | Unresolved
      (** The endpoint could not resolve the root or the directory entered,
          so containment was not proven. *)
  | Root_moved
      (** The root no longer resolves to the directory it was configured as. *)

val exit_of_refusal : refusal -> int
val refusal_of_exit : int -> refusal option
val refusal_to_string : refusal -> string

(** The [sh] argv that lists [dir] when it lies under [root]. The decision
    is made on the directory the shell entered, and the listing reads that
    same working directory, so a symlink swapped in after the check is not
    followed. Records are [d <name>] or [o <name>], each ended by NUL, and
    the output stops at [max_bytes]. *)
val argv : root:string -> dir:string -> max_bytes:int -> string list

(** Read {!argv}'s output. A record cut by the byte bound is dropped and
    marks the listing [truncated]; any other record that is not [d] or [o]
    and a name is an [Error]. *)
val parse : max_bytes:int -> string -> (listing, string) result

type error =
  | Refused of refusal
  | Unreadable of string
      (** The lane did not run the listing: the guest is stopped or
          unreachable, the endpoint failed, or the path is not in the
          Keeper's tree. *)

val error_to_string : error -> string

(** List the directory at [host_path], a host spelling under the Keeper's
    playground. *)
val list :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  max_bytes:int ->
  timeout_sec:float ->
  unit ->
  (listing, error) result
