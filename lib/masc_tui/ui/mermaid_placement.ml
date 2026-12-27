open Result.Syntax
module Layers = Mermaid_layers

type axis =
  | Rows
  | Columns

type spot = {
  along : int;
  across : int;
}

type area = {
  first : spot;
  last : spot;
}

type line = {
  style : Mermaid_ast.line_style;
  corners : spot list;
}

type arrow =
  | With_the_flow of spot
  | Against_the_flow of spot

type label = {
  text : string;
  width : int;
  at : spot;
}

type route = {
  line : line;
  arrow : arrow option;
  label : label option;
}

type 'box t = {
  boxes : ('box * area) list;
  passes : line list;
  routes : route list;
  size : spot;
}

let item_gap = 3 (* cells between two items of one layer *)
let label_gap = 2 (* cells from a stem to the first cell of the label beside it *)

(* ── Labels ────────────────────────────────────────────────────────────── *)

(* A label sits beside a stem that is its edge's alone. *)
type stem =
  | Leaving  (* the one out of the upper item *)
  | Entering  (* the one into the lower item *)

type words = {
  said : string;
  cells : int;
  beside : stem;
}

(* A segment and what is written on it. *)
type run = {
  segment : Layers.segment;
  words : words option;
}

let count ~items item_of list =
  let counts = Array.make items 0 in
  List.iter
    (fun entry ->
      let item = item_of entry in
      counts.(item) <- counts.(item) + 1)
    list;
  counts

let runs ~items ~entering (segments : Layers.segment list) =
  let labels_leaving =
    List.filter (fun (segment : Layers.segment) -> Option.is_some segment.label) segments
    |> count ~items (fun (segment : Layers.segment) -> segment.upper)
  in
  Masc_result_list.map
    (fun (segment : Layers.segment) ->
      match segment.label with
      | None -> Ok { segment; words = None }
      | Some said ->
          let+ beside =
            if labels_leaving.(segment.upper) = 1 then Ok Leaving
            else if entering.(segment.lower) = 1 then Ok Entering
            else Error (Mermaid_ast.Unsupported "overlapping text in a diagram")
          in
          let cells = Masc_tui_term.Grapheme.display_width said in
          { segment; words = Some { said; cells; beside } })
    segments

(* The cells of the label beside each item's entering stem. *)
let entering_labels ~items runs =
  let widths = Array.make items 0 in
  List.iter
    (fun { segment; words } ->
      match words with
      | Some { beside = Entering; cells; _ } -> widths.(segment.lower) <- cells
      | Some { beside = Leaving; _ } | None -> ())
    runs;
  widths

(* ── Across the flow ───────────────────────────────────────────────────── *)

(* The items of a layer side by side: the cells they take together, and each
   with its first cell. Down the rows, a label beside an entering stem
   reaches over the next item, whose own entering stem starts past it. *)
let pack axis ~breadth ~entering ~label_width layer =
  let put (taken, label_end) item =
    let next_free = if taken = 0 then 0 else taken + item_gap in
    let to_stem = breadth.(item) / 2 in
    let first =
      match (axis, label_end) with
      | Rows, Some label_end when entering.(item) > 0 ->
          Int.max next_free (label_end + 1 - to_stem)
      | (Rows | Columns), _ -> next_free
    in
    let label_end =
      if label_width.(item) = 0 then label_end
      else
        let reached = first + to_stem + label_gap + label_width.(item) in
        Some (Option.fold ~none:reached ~some:(Int.max reached) label_end)
    in
    ((first + breadth.(item), label_end), (item, first))
  in
  let (taken, _), firsts = List.fold_left_map put (0, None) layer in
  (taken, firsts)

(* Each item's first cell, every layer centred on the widest, and the cells
   that one takes. *)
let across axis ~breadth ~entering ~label_width layers =
  let packed = Array.map (pack axis ~breadth ~entering ~label_width) layers in
  let widest = Array.fold_left (fun widest (taken, _) -> Int.max widest taken) 0 packed in
  let firsts = Array.make (Array.length breadth) 0 in
  Array.iter
    (fun (taken, layer) ->
      List.iter (fun (item, first) -> firsts.(item) <- ((widest - taken) / 2) + first) layer)
    packed;
  (firsts, widest)

(* ── Along the flow ────────────────────────────────────────────────────── *)

(* What the edges that leave one layer need of the channel after it. *)
type demand = {
  bends : int;
  leaving_cells : int;  (* the widest label beside a leaving stem *)
  entering_cells : int;  (* the widest one beside an entering stem *)
}

module By_layer = Map.Make (Int)

let demand_of layer demands =
  Option.value
    (By_layer.find_opt layer demands)
    ~default:{ bends = 0; leaving_cells = 0; entering_cells = 0 }

let with_words demand = function
  | None -> demand
  | Some { beside = Leaving; cells; _ } ->
      { demand with leaving_cells = Int.max demand.leaving_cells cells }
  | Some { beside = Entering; cells; _ } ->
      { demand with entering_cells = Int.max demand.entering_cells cells }

(* Each run with the bend that is its own in the channel it crosses, none
   when its two stems are in line. *)
let share_channels ~layer_of ~stems runs =
  List.fold_left_map
    (fun demands ({ segment; words } as run) ->
      let layer = layer_of.(segment.upper) in
      let demand = with_words (demand_of layer demands) words in
      if stems.(segment.upper) = stems.(segment.lower) then
        (By_layer.add layer demand demands, (run, None))
      else
        ( By_layer.add layer { demand with bends = demand.bends + 1 } demands
        , (run, Some demand.bends) ))
    By_layer.empty runs

(* A layer, and the channel after it: a cell or the leaving labels, a cell
   for each bend, the entering labels, and a cell for the arrowheads. *)
type band = {
  start : int;
  depth : int;
  first_bend : int;
  entering_label : int;
}

let bands axis ~depths demands =
  let band start (layer, depth) =
    let { bends; leaving_cells; entering_cells } = demand_of layer demands in
    let first_bend, entering_label, channel_end =
      match axis with
      | Rows ->
          let first_bend = start + depth + 1 in
          let after_bends = first_bend + bends in
          (first_bend, after_bends, if entering_cells > 0 then after_bends + 1 else after_bends)
      | Columns ->
          let first_bend =
            start + depth + if leaving_cells > 0 then leaving_cells + label_gap else 1
          in
          let after_bends = first_bend + bends in
          ( first_bend
          , after_bends + 1
          , if entering_cells > 0 then after_bends + entering_cells + label_gap else after_bends )
    in
    (channel_end + 1, { start; depth; first_bend; entering_label })
  in
  let _, bands = List.fold_left_map band 0 (List.mapi (fun layer depth -> (layer, depth)) depths) in
  Array.of_list bands

(* ── Routes ────────────────────────────────────────────────────────────── *)

let label_spot axis band ~leaves ~enters = function
  | Leaving -> (
      match axis with
      | Rows -> { along = leaves.along + 1; across = leaves.across + label_gap }
      | Columns -> { along = leaves.along + label_gap; across = leaves.across - 1 })
  | Entering -> (
      match axis with
      | Rows -> { along = band.entering_label; across = enters.across + label_gap }
      | Columns ->
          { along = band.entering_label
          ; across = (if enters.across > 0 then enters.across - 1 else enters.across + 1)
          })

(* [leaves] and [enters] are the cells of the two items the run touches, and
   [band] is the layer it leaves. *)
let route axis band ~leaves ~enters ({ segment; words }, bend) =
  let corners =
    match bend with
    | None -> [ leaves; enters ]
    | Some bend ->
        let along = band.first_bend + bend in
        [ leaves; { leaves with along }; { enters with along }; enters ]
  in
  { line = { style = segment.style; corners }
  ; arrow =
      (match segment.arrow with
       | Layers.No_arrow -> None
       | Layers.At_lower -> Some (With_the_flow { enters with along = enters.along - 1 })
       | Layers.At_upper -> Some (Against_the_flow { leaves with along = leaves.along + 1 }))
  ; label =
      Option.map
        (fun { said; cells; beside } ->
          { text = said; width = cells; at = label_spot axis band ~leaves ~enters beside })
        words
  }

(* Down the rows a label reaches past the boxes of its layer. *)
let cells_across axis ~widest routes =
  match axis with
  | Columns -> widest
  | Rows ->
      List.fold_left
        (fun cells route ->
          match route.label with
          | None -> cells
          | Some { at; width; _ } -> Int.max cells (at.across + width))
        widest routes

let place axis ~size_of boxes (graph : Layers.t) =
  let sizes = Array.of_list (List.map size_of boxes) in
  let box_count = Array.length sizes in
  let breadth =
    Array.append
      (Array.map (fun size -> size.across) sizes)
      (Array.make (List.length graph.passes) 1)
  in
  let items = Array.length breadth in
  let entering = count ~items (fun (segment : Layers.segment) -> segment.lower) graph.segments in
  let+ runs = runs ~items ~entering graph.segments in
  let label_width = entering_labels ~items runs in
  let firsts, widest = across axis ~breadth ~entering ~label_width graph.layers in
  let stems = Array.map2 (fun first breadth -> first + (breadth / 2)) firsts breadth in
  let layer_of = Array.make items 0 in
  Array.iteri (fun layer -> List.iter (fun item -> layer_of.(item) <- layer)) graph.layers;
  let demands, runs = share_channels ~layer_of ~stems runs in
  let depth_of layer =
    List.fold_left
      (fun depth item -> if item < box_count then Int.max depth sizes.(item).along else depth)
      0 layer
  in
  let bands = bands axis ~depths:(List.map depth_of (Array.to_list graph.layers)) demands in
  (* A box stands in the middle of its band, a pass runs through the whole of it. *)
  let area item =
    let band = bands.(layer_of.(item)) in
    let length = if item < box_count then sizes.(item).along else band.depth in
    let along = band.start + ((band.depth - length) / 2) and across = firsts.(item) in
    { first = { along; across }
    ; last = { along = along + length - 1; across = across + breadth.(item) - 1 }
    }
  in
  let routes =
    List.map
      (fun (({ segment; _ }, _) as run) ->
        route axis
          bands.(layer_of.(segment.upper))
          ~leaves:{ along = (area segment.upper).last.along; across = stems.(segment.upper) }
          ~enters:{ along = (area segment.lower).first.along; across = stems.(segment.lower) }
          run)
      runs
  in
  { boxes = List.mapi (fun item box -> (box, area item)) boxes
  ; passes =
      List.mapi
        (fun k (pass : Layers.pass) ->
          let { first; last } = area (box_count + k) in
          { style = pass.pass_style; corners = [ first; last ] })
        graph.passes
  ; routes
  ; size =
      { along = Array.fold_left (fun _ band -> band.start + band.depth) 0 bands
      ; across = cells_across axis ~widest routes
      }
  }
