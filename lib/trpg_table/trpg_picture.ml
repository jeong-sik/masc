open Trpg_json

let ( let* ) = Result.bind

type point = { x : int; y : int }

type shape =
  | Rect of { corner : point; width : int; height : int; fill : string }
  | Ellipse of { centre : point; across : int; down : int; fill : string }
  | Polygon of { corners : point list; fill : string }
  | Polyline of { through : point list; stroke : string }
  | Line of { start : point; stop : point; stroke : string }

let grid_width = 160
let grid_height = 90
let most_shapes = 48
let most_points = 24

let within low high value label =
  let* number = integer value label in
  if low <= number && number <= high then Ok number
  else refuse "%s is a whole number from %d to %d" label low high

let colour value label =
  let* written = text value label in
  let hexadecimal = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false in
  if String.length written = 7 && Char.equal written.[0] '#'
     && String.for_all hexadecimal (String.sub written 1 6)
  then Ok (String.lowercase_ascii written)
  else refuse "%s is a colour written #rrggbb" label

let point across down label =
  let* x = within 0 grid_width across (label ^ ".x") in
  let* y = within 0 grid_height down (label ^ ".y") in
  Ok { x; y }

let points least value label =
  let* found = each value label (fun at value ->
      let* pair = array value at in
      match pair with
      | [ across; down ] -> point across down at
      | [] | [ _ ] | _ :: _ :: _ :: _ -> refuse "%s is [x, y]" at) in
  let count = List.length found in
  if least <= count && count <= most_points then Ok found
  else refuse "%s holds %d to %d points" label least most_points

type kind = A_rect | An_ellipse | A_polygon | A_polyline | A_line

let kinds = [ "rect", A_rect; "ellipse", An_ellipse; "polygon", A_polygon; "polyline", A_polyline; "line", A_line ]

let shape label value =
  let* fields = obj value label in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = named kinds kind (label ^ ".kind") in
  let at field = label ^ "." ^ field in
  let holding names = exact value ("kind" :: names) label in
  match kind with
  | A_rect ->
    let* get = holding [ "x"; "y"; "w"; "h"; "fill" ] in
    let* x = within 0 (grid_width - 1) (get "x") (at "x") in
    let* y = within 0 (grid_height - 1) (get "y") (at "y") in
    let* width = within 1 (grid_width - x) (get "w") (at "w") in
    let* height = within 1 (grid_height - y) (get "h") (at "h") in
    let* fill = colour (get "fill") (at "fill") in
    Ok (Rect { corner = { x; y }; width; height; fill })
  | An_ellipse ->
    let* get = holding [ "cx"; "cy"; "rx"; "ry"; "fill" ] in
    let* centre = point (get "cx") (get "cy") label in
    let* across = within 1 (grid_width / 2) (get "rx") (at "rx") in
    let* down = within 1 (grid_height / 2) (get "ry") (at "ry") in
    let* fill = colour (get "fill") (at "fill") in
    Ok (Ellipse { centre; across; down; fill })
  | A_polygon ->
    let* get = holding [ "points"; "fill" ] in
    let* corners = points 3 (get "points") (at "points") in
    let* fill = colour (get "fill") (at "fill") in
    Ok (Polygon { corners; fill })
  | A_polyline ->
    let* get = holding [ "points"; "stroke" ] in
    let* through = points 2 (get "points") (at "points") in
    let* stroke = colour (get "stroke") (at "stroke") in
    Ok (Polyline { through; stroke })
  | A_line ->
    let* get = holding [ "x1"; "y1"; "x2"; "y2"; "stroke" ] in
    let* start = point (get "x1") (get "y1") (at "start") in
    let* stop = point (get "x2") (get "y2") (at "stop") in
    let* stroke = colour (get "stroke") (at "stroke") in
    Ok (Line { start; stop; stroke })

let of_json value label =
  let* get = exact value [ "shapes" ] label in
  let* shapes = each (get "shapes") (label ^ ".shapes") shape in
  if List.compare_length_with shapes most_shapes <= 0 then Ok shapes
  else refuse "%s holds at most %d shapes" label most_shapes

let to_json shapes : Yojson.Safe.t =
  let number value : Yojson.Safe.t = `Int value and named value : Yojson.Safe.t = `String value in
  let pairs points : Yojson.Safe.t = `List (List.map (fun { x; y } -> `List [ `Int x; `Int y ]) points) in
  let written kind fields : Yojson.Safe.t = `Assoc (("kind", named kind) :: fields) in
  let one = function
    | Rect { corner = { x; y }; width; height; fill } ->
      written "rect" [ "x", number x; "y", number y; "w", number width; "h", number height; "fill", named fill ]
    | Ellipse { centre = { x; y }; across; down; fill } ->
      written "ellipse" [ "cx", number x; "cy", number y; "rx", number across; "ry", number down; "fill", named fill ]
    | Polygon { corners; fill } -> written "polygon" [ "points", pairs corners; "fill", named fill ]
    | Polyline { through; stroke } -> written "polyline" [ "points", pairs through; "stroke", named stroke ]
    | Line { start; stop; stroke } ->
      written "line" [ "x1", number start.x; "y1", number start.y; "x2", number stop.x; "y2", number stop.y;
                       "stroke", named stroke ] in
  `Assoc [ "shapes", `List (List.map one shapes) ]
