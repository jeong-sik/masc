(** Select from answered questions with a saved note and unchanged grants. The review
    carries the union of the selected sessions' inputs. No new records
    are read. An empty review is a receipt without a session. *)
val plan :
  Operator_quiz_store.t -> Operator_quiz_session.t list ->
  session_id:string -> scopes:Operator_quiz_parts.Study.scopes -> questions:int ->
  (Operator_quiz_parts.Study.t,
   [> Addon_records.Errors.t | `Review_refused of string ]) result
