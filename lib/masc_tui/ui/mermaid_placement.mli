(** Where the boxes and lines of an arranged graph stand.

    Every place is a cell counted along the flow, the way the diagram reads,
    and across it. Which corner of the drawing that count starts from is the
    drawer's business, so one placement serves a direction and its reverse. *)

(** Whether the flow runs down the rows of the drawing or along its columns.
    A label is one row of text either way, so it takes room across the flow
    in the first case and along it in the second. *)
type axis =
  | Rows
  | Columns

(** A cell, or a size in cells. *)
type spot = {
  along : int;
  across : int;
}

type area = {
  first : spot;  (** the cell nearest the origin *)
  last : spot;  (** the cell farthest from it *)
}

type line = {
  style : Mermaid_ast.line_style;
  corners : spot list;  (** straight runs from each to the next *)
}

type arrow =
  | With_the_flow of spot
  | Against_the_flow of spot

type label = {
  text : string;
  width : int;
  at : spot;  (** its cell nearest the origin; the others lead away from it *)
}

type route = {
  line : line;
  arrow : arrow option;
  label : label option;
}

type 'box t = {
  boxes : ('box * area) list;
  passes : line list;  (** through the layers an edge crosses *)
  routes : route list;
  size : spot;
}

val place :
  axis ->
  size_of:('box -> spot) ->
  'box list ->
  Mermaid_layers.t ->
  ('box t, Mermaid_ast.failure) result
(** The layers follow each other along the flow, each centred on the widest,
    with a channel after every layer for the bends and labels of the edges
    that leave it. [Unsupported] when a label could be read as naming two
    edges. *)
