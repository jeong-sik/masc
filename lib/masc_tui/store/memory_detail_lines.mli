(** The lines of a memory as the Knowledge and the Keeper surfaces show it. *)

val knowledge_memory_subview_lines :
  width:int -> Knowledge_state.t -> Detail_text.styled_line list

val keeper_memory_subview_lines :
  width:int -> name:string -> Knowledge_state.t -> Detail_text.styled_line list
