open Mermaid_ast

type link = {
  from_box : int;
  to_box : int;
  edge : edge;
}

type arrow =
  | No_arrow
  | At_upper
  | At_lower

type segment = {
  upper : int;
  lower : int;
  style : line_style;
  arrow : arrow;
  label : string option;
}

type pass = {
  pass_layer : int;
  pass_style : line_style;
}

type t = {
  boxes : int;
  passes : pass list;
  layers : int list array;
  segments : segment list;
}

(* A link with its ends in layer order. *)
type descent = {
  above : int;
  below : int;
  turned : bool;  (* the source wrote it the other way *)
  written : edge;
}

(* For each item, what [f] gives for it, in the order of the list. *)
let gather ~items f list =
  let gathered = Array.make items [] in
  List.iter
    (fun entry ->
      let item, value = f entry in
      gathered.(item) <- value :: gathered.(item))
    list;
  Array.map List.rev gathered

(* ── Cycles ────────────────────────────────────────────────────────────── *)

type visit =
  | Unseen
  | On_the_path
  | Done

(* A walk in source order. A link back to a box still on the path of the
   walk closes a cycle, and turning those around leaves none. *)
let descents ~boxes links =
  let numbered = List.mapi (fun number link -> (number, link)) links in
  let leaving =
    gather ~items:boxes (fun (number, link) -> (link.from_box, (number, link.to_box))) numbered
  in
  let closes_a_cycle = Array.make (List.length links) false in
  let visits = Array.make boxes Unseen in
  let rec visit box =
    visits.(box) <- On_the_path;
    List.iter
      (fun (number, next) ->
        match visits.(next) with
        | On_the_path -> closes_a_cycle.(number) <- true
        | Unseen -> visit next
        | Done -> ())
      leaving.(box);
    visits.(box) <- Done
  in
  for box = 0 to boxes - 1 do
    match visits.(box) with
    | Unseen -> visit box
    | On_the_path | Done -> ()
  done;
  List.map
    (fun (number, { from_box; to_box; edge }) ->
      if closes_a_cycle.(number) then
        { above = to_box; below = from_box; turned = true; written = edge }
      else { above = from_box; below = to_box; turned = false; written = edge })
    numbered

(* ── Layers ────────────────────────────────────────────────────────────── *)

let layer_of_boxes ~boxes descents =
  let above = gather ~items:boxes (fun descent -> (descent.below, descent.above)) descents in
  let known = Array.make boxes None in
  let rec layer_of box =
    match known.(box) with
    | Some layer -> layer
    | None ->
        let layer =
          List.fold_left (fun layer upper -> Int.max layer (layer_of upper + 1)) 0 above.(box)
        in
        known.(box) <- Some layer;
        layer
  in
  Array.init boxes layer_of

(* The passes of one edge and the runs between them. [next_item] is the item
   its first pass becomes. *)
let thread layer_of next_item { above; below; turned; written } =
  let top = layer_of.(above) in
  let between = layer_of.(below) - top - 1 in
  let passes =
    List.init between (fun k -> { pass_layer = top + 1 + k; pass_style = written.style })
  in
  let stops = List.init between (fun k -> next_item + k) @ [ below ] in
  let segment (run, upper) lower =
    let arrow =
      if not written.directed then No_arrow
      else if turned then if run = 0 then At_upper else No_arrow
      else if run = between then At_lower
      else No_arrow
    in
    ( (run + 1, lower)
    , { upper; lower; style = written.style; arrow; label = (if run = 0 then written.label else None) } )
  in
  let _, segments = List.fold_left_map segment (0, above) stops in
  (next_item + between, (passes, segments))

(* ── Order ─────────────────────────────────────────────────────────────── *)

let ordering_sweeps = 4

(* Each item moves to the average place of its neighbours in the layer the
   sweep came from, a fixed number of times down and up. The sort is stable,
   so ties keep source order. *)
let ordered ~items layers segments =
  let above = gather ~items (fun segment -> (segment.lower, segment.upper)) segments
  and below = gather ~items (fun segment -> (segment.upper, segment.lower)) segments in
  let layers = Array.copy layers in
  let place = Array.make items 0 in
  let number layer = List.iteri (fun k item -> place.(item) <- k) layers.(layer) in
  let average_place neighbours item =
    match neighbours.(item) with
    | [] -> float_of_int place.(item)
    | near ->
        float_of_int (List.fold_left (fun sum item -> sum + place.(item)) 0 near)
        /. float_of_int (List.length near)
  in
  let sweep neighbours layer =
    layers.(layer) <-
      List.map (fun item -> (average_place neighbours item, item)) layers.(layer)
      |> List.stable_sort (fun (one, _) (other, _) -> Float.compare one other)
      |> List.map snd;
    number layer
  in
  let last = Array.length layers - 1 in
  for layer = 0 to last do
    number layer
  done;
  for _ = 1 to ordering_sweeps do
    for layer = 1 to last do
      sweep above layer
    done;
    for layer = last - 1 downto 0 do
      sweep below layer
    done
  done;
  layers

let arrange ~boxes links =
  let descents = descents ~boxes links in
  let layer_of_box = layer_of_boxes ~boxes descents in
  let items, threads = List.fold_left_map (thread layer_of_box) boxes descents in
  let passes = List.concat_map fst threads and segments = List.concat_map snd threads in
  let layer_of_item =
    Array.append layer_of_box (Array.of_list (List.map (fun pass -> pass.pass_layer) passes))
  in
  let last_layer = Array.fold_left Int.max 0 layer_of_item in
  let layers =
    List.init items Fun.id
    |> gather ~items:(last_layer + 1) (fun item -> (layer_of_item.(item), item))
  in
  { boxes; passes; layers = ordered ~items layers segments; segments }
