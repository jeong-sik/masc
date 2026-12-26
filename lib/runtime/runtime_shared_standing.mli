(** What every process of a machine knows of its accounts and candidates: spent
    quotas, refused credentials, rate limits and failed attempts.

    Each process keeps a copy, because a walk reads it between two steps, and
    the copy of the server is the one that counts. A Keeper process applies a
    note it makes to its own copy and tells the server, which applies the notes
    of all processes in the order they reach it. What the server then holds of
    a subject replaces what the others hold of it ({!adopt}). The order
    matters: a few histories of three notes end otherwise when two of them
    change places. *)

type noted =
  | Quota of Runtime_quota_window.scope * Runtime_quota_window.noted
  | Credential of Runtime_quota_window.scope * Runtime_credential_refusal.noted
  | Candidate of
      { runtime_id : string
      ; noted : Runtime_candidate_backpressure.noted
      }

val observe : (noted -> changed:bool -> unit) -> unit
(** Called for each note this process makes itself, on whichever thread or
    domain made it. [changed] is what {!apply} says of a note. *)

val apply : noted -> bool
(** Take a note of another process, and say whether it changed what is held
    against its subject. The time of one more answer alone does not count. A
    candidate that the configuration of this process does not have is left
    out. *)

val speaks_against : noted -> bool
(** Whether the note can hold anything against its subject, as opposed to
    settling it. *)

(** What notes are about. *)
type subject =
  | Account of Runtime_quota_window.scope
  | Runtime of string  (** The candidate of the runtime of this id. *)

val subject_of : noted -> subject

(** All that is held of one subject. *)
type standing =
  | Of_account of
      { scope : Runtime_quota_window.scope
      ; quota : Runtime_quota_window.held
      ; credential : Runtime_credential_refusal.held
      }
  | Of_runtime of
      { runtime_id : string
      ; candidate : Runtime_candidate_backpressure.observation
      }

val subject_of_standing : standing -> subject

val standing_of : subject -> standing option
(** [None] for a runtime that the configuration does not have. *)

val all : unit -> standing list
(** The standing of each configured account and candidate of which something is
    known. *)

val join : standing -> bool
(** Add it to what is held here: for a process that was away and may know what
    the other does not. Says what {!apply} says. *)

val adopt : standing -> unit
(** Hold exactly this of its subject. *)
