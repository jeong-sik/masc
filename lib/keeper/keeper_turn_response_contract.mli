(** The text a finished run shows. *)

val normalize_response_text_for_finalization
  :  stop_reason:Runtime_agent.stop_reason
  -> text:string
  -> string
(** Preserves response whitespace. A typed control stop or a blank text
    becomes an empty reply. Hidden reasoning is never promoted to response
    text. *)
