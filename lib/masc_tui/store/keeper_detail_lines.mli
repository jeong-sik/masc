(** The lines of a Keeper's log. *)

val keeper_logs_lines :
  width:int -> name:string -> Keeper_context_store.keeper_state -> Detail_text.styled_line list
