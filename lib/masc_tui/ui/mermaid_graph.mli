(** Flowcharts and state diagrams as rows of text.

    Layout is layered: {!Mermaid_layers} decides who comes before whom,
    {!Mermaid_placement} the cells, and this module draws them. A subgraph
    is laid out the same way one level down, and its drawing stands in the
    scope that holds it as one box. *)

val render :
  cols:int -> Mermaid_ast.graph -> (string list, Mermaid_ast.failure) result
(** At most [cols] cells a row. *)
