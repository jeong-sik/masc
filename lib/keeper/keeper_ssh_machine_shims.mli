(** The server gives the SSH machines it keeps a folder for its own shim.

    A machine that runs on this host, such as a container with sshd, mounts a
    folder [<base>/.masc/ssh/<machine>/] that holds its [masc-exec-shim] and
    [masc-exec-shim.conf]. The installer builds one shim with each server and
    puts it in {!Config_dir_resolver.microvm_shim_dir}. When the server starts,
    {!place} copies that shim into every such folder, so the machine runs the
    shim built from the server's own source
    (RFC host-and-shim-share-one-build-identity).

    A folder is one of these when [masc-exec-shim] in it is a regular file. A
    link there is the operator's own arrangement and is left alone, and so is
    every other name under [.masc/ssh].

    A folder keeps the shim it has when the new one could not run there: its
    config is missing or the new shim would refuse it, or its shim is for
    another CPU. The config names an [env_file] inside the machine, which the
    server cannot see and does not check.

    A machine that copied the shim to a place of its own, instead of running
    the file in its folder, runs the old one until it copies again. What a
    machine runs is what its shim answers, not what was placed here
    ({!Keeper_sandbox_remote.probe_report}). *)

(** Why a folder kept the shim it had. *)
type kept =
  | No_own_shim of string
      (** This server's installer left no shim that was built from this
          server's source and matches its checksum. *)
  | Shim_unread of string  (** The folder's shim could not be read. *)
  | Config_unread of string  (** The folder's config could not be read. *)
  | Config_refused of string  (** What the new shim says of the config. *)
  | Not_the_same_cpu of
      { folder : string
      ; server : string
      }  (** What each of the two programs is built for. *)
  | Not_written of string

type outcome =
  | Already_own  (** The folder's shim was built from this server's source. *)
  | Placed
  | Kept of kept

type placement =
  { folder : string  (** The name under [<base>/.masc/ssh]. *)
  ; outcome : outcome
  }

val place : base_path:string -> unit
(** Every folder once, in the order of their names. The file is replaced as a
    whole, so a command that starts at that moment runs the old shim or the new
    one, and one that is running keeps the shim it started with. Logs each
    [Placed] and [Kept], and never fails: a machine with another shim still
    runs commands. *)

val placements : base_path:string -> placement list
(** What the last {!place} did in this process, or [[]] before it. *)

val kept_to_string : kept -> string
