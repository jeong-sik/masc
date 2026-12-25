(* This module works out the external store that a log should have. A block that
   it leaves out lets somebody back in whom an Admin had stopped, and a store
   that it takes as the witness of a log that was cut back starts a server on
   that log. *)

(** What [masc auth recover] decides (RFC
    the-owner-starts-a-workspace-again-when-its-two-files-disagree).

    The external store answers every record of the authorization log that
    changes what somebody may do. When the two files do not agree, no server
    starts. This module compares a log with the stores that a computer has,
    says whether one of them shows that the log is the newest one, and makes
    the lines of a store that agrees with the log.

    It reads no file and writes none: {!Authz_recovery_files} does both.

    {b What the log says by itself.} Every line of the new store but the blocks
    comes from the log. {!Authz_state.apply} says which records take an answer,
    and the order of the log is the order of the answers.

    {b Blocks.} A reduction that was written to a store and never reached the
    log blocks what it is about until somebody makes it again (design 8.3). The
    log holds only the end of a block, in the record that closes or lifts it, so
    a log with such a record cannot be read without the block. For one that
    ended, the record tells enough to write it again. For one that did not end,
    only a store knows it. *)

(** A store as its file holds it. *)
type store =
  { path : Authz_install_record.Store_path.t
  ; state : Authz_external_store.State.t
  ; entries : Authz_external_store.entry list  (** In the order of the file. *)
  }

(** What a store says of the log. *)
type verdict =
  | Agrees  (** A boot over the two judges [Matches] ({!Authz_high_water}). *)
  | Disagrees of
      { lost : Authz_external_store.Change.t list
          (** The changes that the store answered and that the log does not
              hold, in the order they were made. With one of these the log was
              cut back, or went on another way than the store. *)
      ; unanswered : int
          (** How many changes of the log this store did not answer. *)
      ; reasons : Authz_high_water.reason * Authz_high_water.reason list
      }

type t =
  { state : Authz_state.t
      (** What the log adds up to, with [kept] in place: what a server that
          starts on [entries] reads. *)
  ; head : Authz_record.head  (** The end of the log. *)
  ; compared : (store * verdict) list
      (** The stores of the workspace of this log. A store of another workspace
          says nothing about it. *)
  ; kept : Authz_external_store.Change.t list
      (** The reductions that only the stores know, about something that the log
          has. They stay as blocks. *)
  ; dropped : Authz_external_store.Change.t list
      (** The reductions that only the stores know, about something that the log
          does not have, or about a guest grant that ended in it. Neither lets
          anybody in, and a block on it could never be closed. *)
  ; entries : Authz_external_store.entry list
      (** The lines of a store that agrees with the log. *)
  }

(** A log that is being read. *)
type reading

(** Over a log with no record, to compare with these stores. *)
val init : store list -> reading

(** The fold function for {!Authz_log.look}. A refusal is one of
    {!Authz_state.apply}: a log that this module cannot read is one that no
    store makes readable. *)
val step : reading -> Authz_record.t -> (reading, Authz_state.refusal) result

(** Once the log is read to its end. The log holds a record: a log with none
    has nothing to make a store from. *)
val finish : reading -> t

(** Whether a store saw a longer log than this one: the last change that it
    answered is not in the log, or its open intent follows a record that is
    not. *)
val saw_a_longer_log : Authz_high_water.reason -> bool

(** The store that shows that the log is the newest one, if there is one: it
    agrees with the log, and no store of the workspace saw a longer log. A store
    saw one when it answered a change that the log lost, or when its open intent
    follows a record that the log lost. A log cannot say by itself that its end
    is missing, so without this a person says it. *)
val newest : t -> store option
