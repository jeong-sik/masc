open Masc_tui_protocol

module Positions = Map.Make (Int)

type window = Ten | Hundred
let limit = function Ten -> 10 | Hundred -> 100

type t = {
  turn_ref : string;
  number : int;
  at_unix : float;
  included : bool;
  searches : int;
}

type captured = { position : int; input : t }

type captured_window = {
  by_memory : (string, captured list) Hashtbl.t;
  by_ref : (string, captured list) Hashtbl.t;
}

type index = captured_window option

let index ~keeper window = function
  | Some (page : Wire_keeper_context.prompt_capture_index)
    when String.equal keeper page.pci_keeper && page.pci_entries <> [] ->
      let size = limit window in
      let by_memory = Hashtbl.create size and by_ref = Hashtbl.create size in
      let prepend table key turn =
        let previous = Option.value ~default:[] (Hashtbl.find_opt table key) in
        match previous with
        | head :: _ when head.position = turn.position -> ()
        | _ -> Hashtbl.replace table key (turn :: previous)
      in
      (* Insert older captures first so each posting list has the server's
         original order, even across traces with the same absolute turn. *)
      let rec collect position = function
        | [] -> ()
        | _ when position = size -> ()
        | (entry : Wire_keeper_context.prompt_index_entry) :: rest ->
            collect (position + 1) rest;
            let input = { turn_ref = entry.pie_turn_ref; number = entry.pie_absolute_turn;
                          at_unix = entry.pie_captured_at_unix; included = true; searches = 0 } in
            let turn = { position; input } in
            prepend by_ref input.turn_ref turn;
            Option.iter (List.iter (fun id -> prepend by_memory id turn)) entry.pie_ordinary_memory_ids
      in
      collect 0 page.pci_entries;
      Some { by_memory; by_ref }
  | Some _ | None -> None

let rec combine inputs searches =
  match inputs, searches with
  | _, [] -> List.map (fun turn -> turn.input) inputs
  | [], rest -> List.map (fun (_, (turn, count)) ->
      { turn.input with included = false; searches = count }) rest
  | input :: rest_inputs, (position, (searched, count)) :: rest_searches ->
      if input.position < position then input.input :: combine rest_inputs searches
      else if input.position = position then
        { input.input with searches = count } :: combine rest_inputs rest_searches
      else
        { searched.input with included = false; searches = count } :: combine inputs rest_searches

let of_fact index (fact : Wire_keeper_memory.keeper_ordinary_fact) =
  match index with
  | None -> []
  | Some { by_memory; by_ref } ->
      let inputs = Option.value ~default:[] (Hashtbl.find_opt by_memory fact.memory_id) in
      match fact.events.search_turns with
      | [] -> combine inputs []
      | rows ->
          let add_search found (row : Wire_keeper_memory.memory_search_turn) =
            match Hashtbl.find_opt by_ref (Ids.Turn_ref.to_string row.search_turn_ref) with
            | None -> found
            | Some turns -> List.fold_left (fun acc turn ->
                Positions.add turn.position (turn, row.search_count) acc) found turns
          in
          let searches = List.fold_left add_search Positions.empty rows in
          combine inputs (Positions.bindings searches)

let measured_searches = function
  | Some (Wire_keeper_memory.Search_available | Wire_keeper_memory.Search_partial) -> true
  | Some (Wire_keeper_memory.Search_absent | Wire_keeper_memory.Search_unavailable) | None -> false
