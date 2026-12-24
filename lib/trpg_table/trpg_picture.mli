(** The picture of a scene: shapes on a small grid that the screen draws in
    order.

    A model answers with the shapes. The host checks an answer against
    [schemas/draw.json]; what it cannot say there is read here: a colour is
    written [#rrggbb], a point's [y] stays on the grid, and a rectangle ends
    inside it. *)

type point = { x : int; y : int }

type shape =
  | Rect of { corner : point; width : int; height : int; fill : string }
  | Ellipse of { centre : point; across : int; down : int; fill : string }
  | Polygon of { corners : point list; fill : string }
  | Polyline of { through : point list; stroke : string }
  | Line of { start : point; stop : point; stroke : string }

val grid_width : int
val grid_height : int
val most_shapes : int
val most_points : int

val of_json : Yojson.Safe.t -> string -> (shape list, [> Trpg_json.log_error ]) result
(** The shapes of a model's answer or of a line of the log, which are read
    alike. A colour is kept in lower case. *)

val to_json : shape list -> Yojson.Safe.t
