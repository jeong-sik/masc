(** What a Keeper did once a person answered its question: the turn that took
    the answer, and the results of the tools it called with the answer in its
    input. Both are read from records written elsewhere; nothing here queues,
    wakes or writes. *)

type turn =
  | Not_started
  | Taken_without_turn of float
      (** The queue let go of the answer and no turn is recorded for it. *)
  | Started of float  (** No end is recorded since. *)
  | Finished of
      { at : float
      ; disposition : Keeper_reaction_ledger.Turn_disposition.t
      }
  | Cancelled of float  (** The queue dropped the answer. *)

val turn_of_evidence : Keeper_reaction_ledger.event_queue_reaction_evidence -> turn
(** The latest recorded of start, end and cancellation. An answer whose turn
    failed is delivered again, so a start can follow an end. *)

val turn :
  base_path:string -> keeper_name:string -> ask:Keeper_ask.ask -> answered_at:float ->
  (turn, string) result
(** [Error] when the reaction ledger cannot be read, or holds a damaged row for
    this answer: the rows that remain could name an earlier point. *)

type tool_call =
  { tool : string
  ; at : float
  }

type tool_results =
  { succeeded : int
  ; failed : int
  ; unconfirmed : int
      (** Calls whose record does not say how they ended: still deferred,
          never settled, or damaged. *)
  ; latest : tool_call option
  }

val tool_results :
  base_path:string -> keeper_name:string -> ask_id:string -> answered_at:float ->
  (tool_results, string) result
(** Counts the calls of every turn that read this answer. A call is one
    execution: a second run of the same step is a second call. [Error] when the
    tool-call log belongs to another workspace, cannot be read, or repeats an
    execution. *)
