(** Settles prepared obligations one Goal at a time. Candidates must already
    be durable before any model request. The injected edge supplies validated
    judgments, never money.
    Concurrent settlement and current Candle availability are rechecked on
    every ledger update decision, including cursor retries. Availability is
    observed before append; external policy-file edits are not locked. *)
type outcome =
  | Settled of string
      (** The payout was paid, or it ended because nobody is to be paid. *)
  | Failed of { goal_id : string; detail : string }
      (** The payout ended unpaid for the reason in its row, and only another
          confirmed run of the Goal can be paid. [detail] is for the log. It
          also names a receipt of the refused request that was not written. *)
  | Superseded of string
      (** This payout is over, or the Goal has another one now. *)
  | Retry_later of { goal_id : string; detail : string }
      (** An answer or a source is awaited. No lost judgment was asked for
          again, and nothing was asked while Candle is off. A pulse may look
          again. *)
  | Asked_again of { goal_id : string; detail : string }
      (** A lost judgment was asked for once more, and its answer is awaited. *)
  | Rejected of { goal_id : string; detail : string }
      (** Looking again comes out the same until something happens. *)
val pending : base_path:string -> (Candle_payout.waiting list, string) result
val settle_one : now:(unit -> float) -> appraise:Candle_appraisal.runner -> base_path:string -> Candle_payout.waiting -> outcome
