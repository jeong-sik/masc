(** The two actions which append to the quiz log. Replays check a whole
    action in the original event order. They never complete a torn batch
    with a grade from a later action. *)

type launch = Writing of string | Reviewing of string | Nothing_due

val compose :
  Operator_quiz_store.t -> action_request_id:string -> questions:int ->
  mode:unit Operator_quiz_parts.Study.mode -> scopes:Operator_quiz_parts.Study.scopes ->
  file_versions:Operator_quiz_parts.Study.file_versions ->
  grants:Addon_records.Grant.t list -> language:string -> opened_at:float ->
  (launch, [> Addon_records.Errors.t | `Review_refused of string ]) result

val dispute :
  scopes:Operator_quiz_parts.Study.scopes ->
  Operator_quiz_store.t -> action_request_id:string -> ask_id:string -> question_id:string -> note:string ->
  (string, [> Addon_records.Errors.t | `Dispute_refused of string ]) result
