(** The two actions which append to the quiz log. Replays check a whole
    action in the original event order. They never complete a torn batch
    with a grade from a later action. *)

val compose :
  Operator_quiz_store.t -> action_request_id:string -> questions:int ->
  grants:Addon_records.Grant.t list -> language:string -> opened_at:float ->
  (string, [> Addon_records.Errors.t ]) result

val dispute :
  Operator_quiz_store.t -> action_request_id:string -> ask_id:string -> question_id:string -> note:string ->
  (string, [> Addon_records.Errors.t | `Dispute_refused of string ]) result
