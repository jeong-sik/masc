(** Sequence diagrams as rows of text: participants across the top, a
    lifeline under each, and what happens between them from top to bottom.
    Notes sit over the lifelines they name, and a block frames the rows it
    holds, a deeper one inside its parent's frame. *)

val render :
  cols:int -> Mermaid_ast.sequence -> (string list, Mermaid_ast.failure) result
(** At most [cols] cells a row. *)
