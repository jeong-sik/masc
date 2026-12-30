(** The lines of a memory as the Knowledge and the Keeper surfaces show it. *)

val knowledge_memory_subview_lines :
  width:int -> Knowledge_state.t -> Detail_text.styled_line list

val keeper_memory_subview_lines :
  width:int -> name:string -> Knowledge_state.t -> Detail_text.styled_line list

val facts_category_lines : width:int -> name:string -> Knowledge_state.t -> int list
(** Where the row of each category of Keeper [name]'s Facts Tree stands in
    {!keeper_memory_subview_lines}, in the order [facts_selected_index] counts
    them. Empty when the facts are not read or have no category. *)
