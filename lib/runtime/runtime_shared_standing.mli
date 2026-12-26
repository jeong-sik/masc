(** What every process of a machine knows of its accounts and candidates: spent
    quotas, refused credentials, rate limits and failed attempts.

    Each process keeps a copy, because a walk reads it between two steps. The
    server is the one that passes notes on: a Keeper process tells it each note
    it makes, the server applies the note to its own copy and tells the other
    processes. The stores take notes in any order and more than once, so a
    process that was away is told {!all} and joins what it holds itself. *)

type noted =
  | Quota of Runtime_quota_window.scope * Runtime_quota_window.noted
  | Credential of Runtime_quota_window.scope * Runtime_credential_refusal.noted
  | Candidate of
      { runtime_id : string
      ; noted : Runtime_candidate_backpressure.noted
      }

val observe : (noted -> unit) -> unit
(** Called for each note this process makes itself, on whichever thread or
    domain made it. *)

val apply : noted -> unit
(** Take a note of another process. A candidate that the configuration of this
    process does not have is left out. *)

val all : unit -> noted list
(** What this process holds of the configured accounts and candidates. *)
