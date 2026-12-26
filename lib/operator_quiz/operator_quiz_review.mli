(** Select from answered questions with unchanged grants. No records are
    read, and an empty review is a completed action with nothing to ask. *)
val targets :
  Operator_quiz_store.t -> Operator_quiz_session.t list ->
  session_id:string -> scopes:Operator_quiz_parts.Study.scopes -> questions:int ->
  (Operator_quiz_parts.Study.target list,
   [> Addon_records.Errors.t | `Review_refused of string ]) result
