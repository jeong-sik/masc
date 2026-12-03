open Masc_tui_protocol

module Text_map = Map.Make (String)
module Text_set = Set.Make (String)

type window = Ten | Hundred
let limit = function Ten -> 10 | Hundred -> 100

type t = {
  turn_ref : string;
  number : int;
  at_unix : float;
  included : bool;
  searches : int;
}

type index = (Wire_keeper_context.prompt_index_entry * Text_set.t) list

let index ~keeper window = function
  | Some (page : Wire_keeper_context.prompt_capture_index) when String.equal keeper page.pci_keeper ->
      List.take (limit window) page.pci_entries
      |> List.map (fun (entry : Wire_keeper_context.prompt_index_entry) ->
           entry, Text_set.of_list (Option.value ~default:[] entry.pie_ordinary_memory_ids))
  | Some _ | None -> []

let of_fact index (fact : Wire_knowledge.keeper_ordinary_fact) =
  if index = [] then [] else
  let searches =
    List.fold_left (fun acc (row : Wire_knowledge.memory_search_turn) ->
      Text_map.add (Ids.Turn_ref.to_string row.search_turn_ref) row acc)
      Text_map.empty fact.events.search_turns
  in
  List.filter_map (fun ((entry : Wire_keeper_context.prompt_index_entry), ids) ->
    let included = Text_set.mem fact.memory_id ids in
    let search = Text_map.find_opt entry.pie_turn_ref searches in
    if included || Option.is_some search then
      Some { turn_ref = entry.pie_turn_ref; number = entry.pie_absolute_turn;
             at_unix = entry.pie_captured_at_unix; included;
             searches = (match search with None -> 0 | Some row -> row.search_count) }
    else None) index

let measured_searches = function
  | Some (Wire_knowledge.Search_available | Wire_knowledge.Search_partial) -> true
  | Some (Wire_knowledge.Search_absent | Wire_knowledge.Search_unavailable) | None -> false
