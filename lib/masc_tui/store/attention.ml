open Masc_tui_core
open Masc_tui_protocol

type payload =
  | Payload_tool_approval of Wire_approvals.held_tool_approval
  | Payload_gate of Wire_gate.gate_pending
  | Payload_ask of Wire_approvals.ask_row
  | Payload_goal_confirmation of Wire_goals.goal

type entry = {
  id : string;
  kind : Health.attention_kind;
  payload : payload;
  title : string;
  summary : string;
  keeper : string option;
  created_at_unix : float option;
}

type reads = { generation : int; checking : string list }

type t = {
  items : entry list;
  selected_id : string option;
  triage_index : int;
  triage_scroll_offset : int;
  auto_advance : bool;
  in_flight_ids : string list;
  ask_reads : reads;
  tool_reads : reads;
}

let initial_reads = { generation = 0; checking = [] }

let after_decision ~check reads =
  let checking =
    match check with
    | Some id -> id :: List.filter (fun other -> not (String.equal id other)) reads.checking
    | None -> reads.checking
  in
  { generation = reads.generation + 1; checking }

let confirmed_read reads = { reads with checking = [] }

let empty =
  {
    items = [];
    selected_id = None;
    triage_index = 0;
    triage_scroll_offset = 0;
    auto_advance = true;
    in_flight_ids = [];
    ask_reads = initial_reads;
    tool_reads = initial_reads;
  }

let urgency_rank = function
  | Health.Held_tool_approval _ -> 400
  | Health.Pending_ask _ -> 300
  | Health.Goal_confirmation _ -> 200

let compare_opt_float a b =
  match a, b with
  | Some x, Some y -> Float.compare x y
  | Some _, None -> -1
  | None, Some _ -> 1
  | None, None -> 0

let compare_entry (a : entry) (b : entry) =
  let c_rank = Int.compare (urgency_rank b.kind) (urgency_rank a.kind) in
  if c_rank <> 0 then c_rank
  else
    let c_time = compare_opt_float a.created_at_unix b.created_at_unix in
    if c_time <> 0 then c_time else String.compare a.id b.id

let adjust_scroll = Store_scroll.adjust_scroll
let sort_and_dedup entries =
  let sorted = List.stable_sort compare_entry entries in
  let rec dedup seen acc = function
    | [] -> List.rev acc
    | (e : entry) :: rest ->
        if List.exists (String.equal e.id) seen then dedup seen acc rest
        else dedup (e.id :: seen) (e :: acc) rest
  in
  dedup [] [] sorted

(* Each component is quoted and escaped so delimiters inside an ID are data. *)
let ask_id ~keeper ~ask_id = Printf.sprintf "ask:%S:%S" ask_id keeper
let tool_id ~keeper ~tool_call_id ~approval_id =
  Printf.sprintf "tool:%S:%S:%S" approval_id keeper tool_call_id

let entry_of_tool_approval (ta : Wire_approvals.held_tool_approval) : entry =
  {
    id = tool_id ~keeper:ta.keeper ~tool_call_id:ta.tool_call_id ~approval_id:ta.approval_id;
    kind =
      Health.Held_tool_approval
        { request_id = ta.approval_id; keeper = ta.keeper; tool = ta.tool };
    payload = Payload_tool_approval ta;
    title = ta.keeper ^ " · " ^ ta.tool;
    summary =
      if String.equal (String.trim ta.question) "" then ta.args_preview
      else ta.question;
    keeper = Some ta.keeper;
    created_at_unix = Some ta.asked_at;
  }

(* One row has no room for the input of an Execute call: its working folder alone
   can fill the row. The command is what the person decides on. *)
let gate_summary (g : Wire_gate.gate_pending) =
  let key = "input" in
  let json = Approval_input.masked_json ~key g.input_json in
  let field name = function
    | `Assoc fields -> List.assoc_opt name fields
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None
  in
  let input = Option.value (field key json) ~default:json in
  let shown =
    match (field "command" input, field "argv" input, input) with
    | Some (`String text), _, _ | _, _, `String text -> text
    | _, Some (`List _ as argv), _ -> Yojson.Safe.to_string argv
    | _, _, input -> Yojson.Safe.to_string input
  in
  Masc_tui_term.Grapheme.(truncate_to_width ~max_width:200 (reveal_hidden shown))

let entry_of_gate (g : Wire_gate.gate_pending) : entry =
  {
    id = "gate:" ^ g.id;
    kind =
      Health.Held_tool_approval
        { request_id = g.id; keeper = g.keeper; tool = g.tool_name };
    payload = Payload_gate g;
    title = g.keeper ^ " · " ^ g.tool_name;
    summary = gate_summary g;
    keeper = Some g.keeper;
    created_at_unix = None;
  }

let entry_of_ask (a : Wire_approvals.ask_row) : entry option =
  match a.resolution with
  | Wire_approvals.Ask_answered _ | Wire_approvals.Ask_withdrawn _ -> None
  | Wire_approvals.Ask_open ->
      let summary =
        match a.questions with
        | q :: _ -> q.prompt
        | [] -> (
            match a.context with
            | Some c -> c
            | None -> a.ask_id)
      in
      Some
        {
          id = ask_id ~keeper:a.keeper ~ask_id:a.ask_id;
          kind = Health.Pending_ask { ask_id = a.ask_id; keeper = a.keeper };
          payload = Payload_ask a;
          title = a.keeper ^ " · Ask";
          summary;
          keeper = Some a.keeper;
          created_at_unix = Some a.asked_at;
        }

let entry_of_goal (g : Wire_goals.goal) : entry option =
  match g.phase with
  | Wire_goals.Awaiting_confirmation ->
      Some
        {
          id = "goal:" ^ g.id;
          kind = Health.Goal_confirmation { goal_id = g.id };
          payload = Payload_goal_confirmation g;
          title = g.title;
          summary = g.measure;
          keeper = None;
          created_at_unix = None;
        }
  | Wire_goals.Executing
  | Wire_goals.Verifying
  | Wire_goals.Completed
  | Wire_goals.Dropped
  | Wire_goals.Paused _
  | Wire_goals.Blocked _ ->
      None

let index_of_id id (xs : entry list) =
  let rec loop i = function
    | [] -> None
    | (e : entry) :: rest ->
        if String.equal e.id id then Some i else loop (i + 1) rest
  in
  loop 0 xs

let selected_index items t =
  match t.selected_id, items with
  | Some id, _ -> index_of_id id items
  | None, [] -> None
  | None, _ :: _ -> Some (Text_util.clamp_index (List.length items) t.triage_index)

let position_selection ?viewport_rows t = function
  | None -> { t with triage_index = 0; triage_scroll_offset = 0 }
  | Some triage_index ->
      let triage_scroll_offset =
        adjust_scroll ?viewport_rows ~scroll:t.triage_scroll_offset triage_index
      in
      { t with triage_index; triage_scroll_offset }

let reanchor_unfiltered items t =
  position_selection { t with items } (selected_index items t)

let rebuild ~asks ~tool_approvals ~gate_pending ~goals t =
  let raw =
    List.map entry_of_tool_approval tool_approvals
    @ List.map entry_of_gate gate_pending
    @ List.filter_map entry_of_ask asks
    @ List.filter_map entry_of_goal goals
  in
  let items = sort_and_dedup raw in
  (* The snapshot can temporarily omit a row while its POST is pending.
     Only a write response or an epoch change can release the submission. *)
  reanchor_unfiltered items t

let remove_by_id id t =
  let items =
    List.filter (fun (x : entry) -> not (String.equal x.id id)) t.items
  in
  let in_flight_ids =
    List.filter (fun x -> not (String.equal x id)) t.in_flight_ids
  in
  reanchor_unfiltered items { t with in_flight_ids }

let is_in_flight ~id t = List.exists (String.equal id) t.in_flight_ids

let is_checking ~id t =
  List.exists (String.equal id) t.ask_reads.checking
  || List.exists (String.equal id) t.tool_reads.checking

let busy ~id t = is_in_flight ~id t || is_checking ~id t

let mark_in_flight ~id t =
  if is_in_flight ~id t then t
  else { t with in_flight_ids = id :: t.in_flight_ids }

let clear_in_flight ~id t =
  {
    t with
    in_flight_ids =
      List.filter (fun x -> not (String.equal x id)) t.in_flight_ids;
  }

let detach_epoch t =
  let wait reads id = { reads with checking = id :: reads.checking } in
  let pending next (entry : entry) =
    if not (is_in_flight ~id:entry.id t) then next
    else
      match entry.payload with
      | Payload_ask _ -> { next with ask_reads = wait next.ask_reads entry.id }
      | Payload_tool_approval _ -> { next with tool_reads = wait next.tool_reads entry.id }
      | Payload_gate _ | Payload_goal_confirmation _ -> next
  in
  match t.in_flight_ids with
  | [] -> t
  | _ :: _ -> List.fold_left pending { t with in_flight_ids = [] } t.items

let filtered_items ~query t =
  let q = String.trim query in
  if String.equal q "" then t.items
  else
    List.filter
      (fun (e : entry) ->
        Text_util.contains_ci ~needle:q e.title
        || Text_util.contains_ci ~needle:q e.summary
        || Text_util.contains_ci ~needle:q e.id
        ||
        match e.keeper with
        | Some k -> Text_util.contains_ci ~needle:q k
        | None -> false)
      t.items

let top_fast_path ?(query = "") ?(eligible = fun _ -> true) t =
  List.find_opt
    (fun (e : entry) -> not (busy ~id:e.id t) && eligible e)
    (filtered_items ~query t)

let selected_index_in_filtered ~query t = selected_index (filtered_items ~query t) t

let current_filtered_item ~query t =
  let items = filtered_items ~query t in
  Option.bind (selected_index items t) (List.nth_opt items)

let current_triage_item t = current_filtered_item ~query:"" t

let sync_selection ~query t =
  position_selection t (selected_index_in_filtered ~query t)

let select_from_items ?viewport_rows idx items t =
  match List.nth_opt items idx with
  | None -> position_selection t None
  | Some entry ->
      position_selection ?viewport_rows { t with selected_id = Some entry.id }
        (Some idx)

let move_triage ?(query = "") ?viewport_rows ~delta t =
  let items = filtered_items ~query t in
  let index =
    match selected_index items t with
    | Some idx -> Text_util.clamp_index (List.length items) (idx + delta)
    | None -> 0
  in
  select_from_items ?viewport_rows index items t

let select_triage_index ?(query = "") idx t =
  let items = filtered_items ~query t in
  select_from_items (Text_util.clamp_index (List.length items) idx) items t

let set_auto_advance auto_advance t = { t with auto_advance }

let advance_past_in_flight ?(query = "") t =
  if not t.auto_advance then t
  else
    let xs = filtered_items ~query t in
    let len = List.length xs in
    match selected_index xs t with
    | None -> t
    | Some cur_idx -> (
        match List.nth_opt xs cur_idx with
        | Some cur when busy ~id:cur.id t -> (
            let rec find_next offset =
              if offset >= len then None
              else
                let idx = (cur_idx + offset) mod len in
                match List.nth_opt xs idx with
                | Some e when not (busy ~id:e.id t) -> Some idx
                | Some _ | None -> find_next (offset + 1)
            in
            match find_next 1 with
            | Some idx -> select_from_items idx xs t
            | None -> t)
        | Some _ | None -> t)

let advance_after_resolution ?(query = "") ~resolved_id t =
  let t =
    match current_filtered_item ~query t with
    | Some entry when String.equal entry.id resolved_id ->
        t |> mark_in_flight ~id:resolved_id |> advance_past_in_flight ~query
    | Some _ | None -> t
  in
  (* A matching action receipt can release the resolved selection even when
     an inventory refresh removed the row before its receipt arrived. *)
  let t =
    if t.auto_advance && Option.equal String.equal t.selected_id (Some resolved_id)
    then position_selection { t with selected_id = None } None
    else t
  in
  t |> remove_by_id resolved_id |> sync_selection ~query

let count t = List.length t.items
let is_empty t = match t.items with [] -> true | _ :: _ -> false
