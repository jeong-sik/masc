open Masc_tui_core
open Masc_tui_protocol

type parsed_input =
  | Input_empty
  | Input_local_only
  | Input_awaiting_term of Wire_global_search.scope_filter
  | Input_search of {
      scope : Wire_global_search.scope_filter;
      query : string;
    }

let debounce_ms = 150
let default_limit_per_bucket = 8

let strip_word_prefix ~prefix raw =
  let plen = String.length prefix in
  let rlen = String.length raw in
  if rlen < plen then None
  else
    let head = String.lowercase_ascii (String.sub raw 0 plen) in
    if not (String.equal head prefix) then None
    else if rlen = plen then Some ""
    else
      match raw.[plen] with
      | ' ' | '\t' ->
          Some (String.trim (String.sub raw (plen + 1) (rlen - plen - 1)))
      | _ -> None

let scoped_result scope rest =
  let trimmed = String.trim rest in
  if String.equal trimmed "" then Input_awaiting_term scope
  else Input_search { scope; query = trimmed }

let parse_input raw_input =
  let trimmed = String.trim raw_input in
  if String.equal trimmed "" then Input_empty
  else if String.starts_with ~prefix:"/" trimmed then Input_local_only
  else if String.starts_with ~prefix:"#" trimmed then
    let rest = String.sub trimmed 1 (String.length trimmed - 1) in
    scoped_result Wire_global_search.Filter_board rest
  else
    let prefixes =
      [
        (":file", Wire_global_search.Filter_files);
        ("~memo", Wire_global_search.Filter_memos);
        (":memo", Wire_global_search.Filter_memos);
        (":wiki", Wire_global_search.Filter_wiki);
        (":work", Wire_global_search.Filter_work);
        (":task", Wire_global_search.Filter_work);
        (":goal", Wire_global_search.Filter_work);
      ]
    in
    match
      List.find_map
        (fun (prefix, scope) ->
          Option.map (fun rest -> (scope, rest)) (strip_word_prefix ~prefix trimmed))
        prefixes
    with
    | Some (scope, rest) -> scoped_result scope rest
    | None -> Input_search { scope = Wire_global_search.Filter_all; query = trimmed }

type pending_search = {
  pending_scope : Wire_global_search.scope_filter;
  pending_query : string;
  due_at : Clock.Mono.t;
}

type in_flight_search = {
  in_flight_generation : int;
  in_flight_scope : Wire_global_search.scope_filter;
  in_flight_query : string;
}

type settled_outcome =
  | Settled_ok of Wire_global_search.global_search_result
  | Settled_error of {
      message : Say.t;
      retryable : bool;
    }

type settled_search = {
  settled_generation : int;
  settled_scope : Wire_global_search.scope_filter;
  settled_query : string;
  outcome : settled_outcome;
}

type t = {
  generation : int;
  active_target : (Wire_global_search.scope_filter * string) option;
  pending : pending_search option;
  in_flight : in_flight_search option;
  settled : settled_search option;
  pinned_entry_id : string option;
}

let empty =
  {
    generation = 0;
    active_target = None;
    pending = None;
    in_flight = None;
    settled = None;
    pinned_entry_id = None;
  }

let reset st =
  {
    generation = st.generation + 1;
    active_target = None;
    pending = None;
    in_flight = None;
    settled = None;
    pinned_entry_id = None;
  }

let debounce_deadline st = Option.map (fun p -> p.due_at) st.pending

let pin_entry_id pinned_entry_id st = { st with pinned_entry_id }

let same_target a b =
  match (a, b) with
  | None, None -> true
  | Some (sa, qa), Some (sb, qb) ->
      Wire_global_search.equal_scope_filter sa sb && String.equal qa qb
  | Some _, None | None, Some _ -> false

let on_query_changed ~now ~allowed ~raw_query st =
  match parse_input raw_query with
  | Input_empty | Input_local_only | Input_awaiting_term _ ->
      if
        Option.is_none st.active_target
        && Option.is_none st.pending
        && Option.is_none st.in_flight
        && Option.is_none st.settled
      then st
      else
        {
          st with
          generation = st.generation + 1;
          active_target = None;
          pending = None;
          in_flight = None;
          settled = None;
        }
  | Input_search { scope; query } ->
      let target = Some (scope, query) in
      if same_target st.active_target target then st
      else
        let generation = st.generation + 1 in
        let pending =
          if allowed then
            Some
              {
                pending_scope = scope;
                pending_query = query;
                due_at = Clock.Mono.after_ms now debounce_ms;
              }
          else None
        in
        {
          st with
          generation;
          active_target = target;
          pending;
          in_flight = None;
          settled = None;
        }

let take_due_search ~now ~allowed st =
  if not allowed then
    if Option.is_none st.pending then (st, None) else ({ st with pending = None }, None)
  else
    match st.pending with
    | None -> (st, None)
    | Some p when Clock.Mono.compare now p.due_at < 0 -> (st, None)
    | Some p ->
        let in_flight =
          Some
            {
              in_flight_generation = st.generation;
              in_flight_scope = p.pending_scope;
              in_flight_query = p.pending_query;
            }
        in
        ( { st with pending = None; in_flight }
        , Some (p.pending_scope, p.pending_query, st.generation) )

let start_immediate ~scope ~query st =
  let generation = st.generation + 1 in
  let next =
    {
      st with
      generation;
      active_target = Some (scope, query);
      pending = None;
      in_flight =
        Some
          {
            in_flight_generation = generation;
            in_flight_scope = scope;
            in_flight_query = query;
          };
      settled = None;
    }
  in
  (next, (scope, query, generation))

let mark_in_flight ~generation ~scope ~query st =
  if
    Int.equal generation st.generation
    && same_target st.active_target (Some (scope, query))
  then
    {
      st with
      pending = None;
      in_flight =
        Some
          {
            in_flight_generation = generation;
            in_flight_scope = scope;
            in_flight_query = query;
          };
    }
  else st

let apply_reply ~generation ~scope ~query outcome st =
  let matches_active =
    Int.equal generation st.generation
    && same_target st.active_target (Some (scope, query))
  in
  if not matches_active then (st, false)
  else
    ( {
        st with
        pending = None;
        in_flight = None;
        settled =
          Some
            {
              settled_generation = generation;
              settled_scope = scope;
              settled_query = query;
              outcome;
            };
      }
    , true )

let is_waiting st = Option.is_some st.pending || Option.is_some st.in_flight

let active_settled st =
  match st.settled with
  | Some s
    when Int.equal s.settled_generation st.generation
         && same_target st.active_target (Some (s.settled_scope, s.settled_query)) ->
      Some s
  | Some _ | None -> None
