(** Which layer each box of a graph stands in, and in which order.

    Nothing here knows how large a box is or which way the diagram reads:
    the answer is about who comes before whom. The same links give the same
    answer. *)

(** An edge between two boxes, each named by its position. The two differ:
    an edge from a box to itself has no layer to lead to. *)
type link = {
  from_box : int;
  to_box : int;
  edge : Mermaid_ast.edge;
}

type arrow =
  | No_arrow
  | At_upper
  | At_lower

(** One drawn run between two items of adjacent layers. An edge across
    several layers is a chain of these; its arrow is on the run that touches
    the end it points at, its label on the first. *)
type segment = {
  upper : int;  (** the item in the earlier layer *)
  lower : int;  (** the item in the layer after it *)
  style : Mermaid_ast.line_style;
  arrow : arrow;
  label : string option;
}

(** A cell an edge passes through in a layer between its two ends. *)
type pass = {
  pass_layer : int;
  pass_style : Mermaid_ast.line_style;
}

(** An item is a box, by its position, or a pass: the pass at position [k]
    of [passes] is the item [boxes + k]. *)
type t = {
  boxes : int;
  passes : pass list;
  layers : int list array;  (** the items of each layer, in the order they are drawn *)
  segments : segment list;  (** edge by edge, in the order of the links *)
}

val arrange : boxes:int -> link list -> t
(** An edge that would close a cycle is laid the other way around, with its
    arrow at the other end. A box is in the layer after the last box that
    leads to it, and each layer is ordered by where its neighbours stand,
    with ties in source order. *)
