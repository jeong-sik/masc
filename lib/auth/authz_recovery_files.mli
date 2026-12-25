(* This module reads the files of a workspace whose server does not start, and
   puts a new external store in place. A store that it makes when nobody said
   that the log is the newest one starts a server on a log that was cut
   back. *)

(** The files behind [masc auth status], [masc auth recover] and
    [masc auth forget] (RFC
    the-owner-starts-a-workspace-again-when-its-two-files-disagree).
    {!Authz_recovery} works out what the files say. This module reads and
    writes them.

    {!survey} takes no lock and changes nothing, so it runs beside a server.
    {!recover} and {!forget} change what the next start reads. Their caller
    holds the base path lease from before the survey until they return, so no
    server writes the files in between, and runs an Eio event loop, as
    {!Authz_external_store.with_writer} asks. *)

(** A log and a store that do not agree, with all that {!recover} needs. Only
    {!survey} makes one. *)
type disagreement = private
  { base_path : string
  ; record : Authz_install_record.t
  ; recovery : Authz_recovery.t
  ; newest : Authz_recovery.store option
        (** {!Authz_recovery.newest}. [None] as well while [unread] of {!t} names
            a store or an install record of this computer: it may be of this
            workspace and know of a longer log. *)
  }

(** What the files are to each other. Whether something is wrong at all is the
    judgment of a start ({!Authz_boot_mode.judge}), so a server starts where
    this says {!Agree}. It leaves [config.json] out, which {!t} holds. *)
type situation =
  | Agree  (** A server starts on the two files. *)
  | Nothing_yet  (** Neither file holds anything. The first start makes both. *)
  | Disagree of disagreement  (** {!recover} makes the store again. *)
  | Log_gone
      (** The log holds no record. The install record names a store that says
          there were some, or one of the two cannot be read. [.masc] was
          deleted, moved away, or restored to before its accounts. A backup
          brings the log back, or {!forget} gives the place to a new
          workspace. *)
  | Log_broken of string
      (** The log cannot be read, whatever store is beside it. Only a backup
          brings it back. *)
  | Turned_off
      (** The last mode event of the log is [Off]. No server starts on it, and
          a store that agrees does not change that. *)

type t = private
  { input : Authz_boot_mode.input  (** What a start reads. *)
  ; log_path : string
  ; log : (Authz_recovery.t * Authz_log.tail, string) result
        (** What the log says, with the blocks that the stores hold. A log that is
            not there reads as one with no record. *)
  ; record : Authz_install_record.t
  ; named : (Authz_install_record.Store_path.t option, string) result
        (** The store that the install record names. *)
  ; unread : string list
        (** The stores and the install records of this computer that could not be
            read, and the stores that an install record names and that are not
            there. They are looked for only when no server starts. *)
  ; situation : situation
  }

(** [Error] when there is no place for an install record: the base path cannot
    be resolved, or no config directory is known. *)
val survey : base_path:string -> config_dir:string option -> (t, string) result

type recover_error =
  | Not_confirmed
      (** Nothing on this computer shows that the log is the newest one, and the
          caller does not say so. *)
  | Another_head of Authz_record.Hash.t
      (** The log ends at this hash. The caller accepted another one. *)
  | Not_made of string  (** What a start reads is as it was. *)
  | Not_synced of string
      (** The new store is in place and a server starts on it. The disk did not
          confirm the install record, so a power cut can bring the old one
          back. *)

(** Makes a store that agrees with the log, and has the install record name it.
    The answer is the path of the new store.

    [accepted] is the hash of the last record of the log, from a person who saw
    what the log holds. It is needed when no store shows that the log is the
    newest one, and it is compared with the log whenever it is given.

    Every store that is there stays as it is. The new one is a new file,
    written with one append and read together with the log as a start reads the
    two, and the install record changes after that. So a process that stops on
    the way leaves what a start reads as it was, or done. *)
val recover
  :  disagreement
  -> accepted:Authz_record.Hash.t option
  -> (Authz_install_record.Store_path.t, recover_error) result

type forget_error =
  | Log_is_there  (** The log holds a record, or cannot be read. *)
  | Not_forgotten of string
      (** Also when [with_store] is asked for a store that the install record of
          another base path names, or may name when it cannot be read. Nothing
          was removed then: the server of the other path needs the store. *)

(** Removes the install record of a base path that has no log, so the next start
    makes new accounts there. With [with_store] the store that the record names
    is removed first. Without it the store stays, and {!survey} finds it when
    the log comes back. [Ok] when there is no record. *)
val forget : t -> with_store:bool -> (unit, forget_error) result
