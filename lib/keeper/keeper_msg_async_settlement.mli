(** The one way a background run is closed.

    The end is saved, the receipt is written, the open record is removed, in
    this order, and each step only after the one before it. A step that fails
    leaves the open record, and the next pass takes the run up again with the
    end that was saved. While only the removal fails, each pass writes the
    receipt again, with the same end.

    The worker that just ended, the maintenance pulse and the start of the
    server all close a run here. The end comes from
    {!Background_run_laws.end_to_settle}. [proofs/background_run] proves that
    every receipt of a run says the same, that a run without an open record was
    told, and that one pass in which nothing fails is enough. Two runs without
    an open record are outside that proof, and nobody is told of them: one whose
    Keeper is gone, and one whose submission was refused. *)
open Keeper_msg_async_types
open Keeper_msg_async_locks

type tell = ended record -> (unit, string) result
(** Writes the receipt, or answers [Ok ()] when nobody is left to tell. It can
    be called again for a run whose receipt was written, with the same end. *)

type outcome =
  | In_other_hands
      (** Its worker runs, another fiber settles it, or it is a run of a Keeper
          that another process holds. *)
  | Not_open  (** It has no open record any more. *)
  | Settled of ended record
  | Still_owed of
      { keeper_name : Keeper_id.Keeper_name.t option
      ; error : settle_error
      }

val settle
  :  ops:request_ops
  -> tell:tell
  -> Keeper_msg_async_state.Request_key.t
  -> outcome
(** Completes although the calling fiber was cancelled. *)

val settle_error_to_string : settle_error -> string

val settle_open_runs : ops:request_ops -> tell:tell -> base_path:string -> recovery_report
(** One pass over the open records of the store. *)

val recover : ops:request_ops -> tell:tell -> base_path:string -> recovery_report
(** {!settle_open_runs}, after the staging files that writes of an earlier
    server process left are cleaned up. Only for the start of the server: a
    write of this process would lose its staging file. *)
