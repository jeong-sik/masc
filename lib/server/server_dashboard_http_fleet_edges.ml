module Context = Server_auth_context
module Readers = Server_keeper_event_readers
module Response = Http_server_eio.Response
module Days = Dated_jsonl_kept_days
module Names = Set.Make (String)
module Origins = Map.Make (String)
module Passage = Patchbay_passage
module FC = Patchbay_first_class

type kind = Delegation | Patchbay | Verification

let kind_name = function
  | Delegation -> "delegation"
  | Patchbay -> "patchbay"
  | Verification -> "verification"

module Edges = Map.Make (struct
  type t = string * string * kind
  let compare = Stdlib.compare
end)

type query = { window_s : int; max_edges : int }

let query request =
  let open Result.Syntax in
  let bounded name ~default ~low ~high =
    let* raw =
      Server_utils.single_query_param request name
      |> Result.map_error (fun (`Duplicate key) -> key ^ " must occur once")
    in
    let+ value = Server_utils.int_param ~name raw in
    Server_utils.clamp ~min_v:low ~max_v:high (Option.value value ~default)
  in
  let* window_s = bounded "window_s" ~default:3600 ~low:300 ~high:86400 in
  let+ max_edges = bounded "max_edges" ~default:200 ~low:1 ~high:200 in
  { window_s; max_edges }

(* A shared-pool Person Keeper can pass Private_read. Start with only the
   caller's own Person Keepers and registered Operator Keepers, then apply
   the credential's actual read decision to each name, including operators. *)
let readable_names ({ Context.state; caller } : Context.caller_context) =
  let operators =
    Authz_keeper_state.operator_engine_names state.Authz_state.keepers
    |> List.map Authz_types.Engine_name.to_string
  in
  Keeper_access.owned_keeper_names ~state caller @ operators
  |> List.filter (fun keeper ->
    Keeper_config.validate_name keeper && Context.can_read_keeper_private ~state caller ~keeper)
  |> List.sort_uniq String.compare

(* Read at most two UTC dates per store, in reverse chunks. Select before
   charging the limit so private passages cannot displace the caller's rows,
   change their weights or set [truncated]. *)
let recent ~range:(since, until) ~limit store ~decode ~report_damage ~select =
  let rows = ref [] and count = ref 0 and degraded = ref false in
  let damaged entry =
    if report_damage entry then degraded := true;
    None
  in
  let visit = function
    | Dated_jsonl.Malformed_json _ as entry -> damaged entry
    | Dated_jsonl.Parsed json as entry ->
      match decode json with
      | Error _ -> damaged entry
      | Ok row ->
        match select row with
        | None -> None
        | Some _ when !count = limit -> Some ()
        | Some value ->
          incr count;
          rows := value :: !rows;
          None
  in
  (* A quiet day has no file. Only a file missing after selection is a
     failed read. Opening every possible date directly conflates the two. *)
  match Dated_jsonl.range_day_file_paths_result store ~since ~until with
  | Error _ -> [], false, true
  | Ok files ->
    let truncated =
      List.exists (fun file ->
        match Dated_jsonl.find_latest_entry_in_file_result file visit with
        | Error _ -> degraded := true; false
        | Ok found -> Option.is_some found) (List.rev files)
    in
    !rows, truncated, !degraded

(* A Turn_ref does not encode a Keeper name. Never guess the author from
   text, an actor hint or a trace prefix. Ambiguous joins give no edge. *)
type turn =
  { keeper : string
  ; turn_ref : Ids.Turn_ref.t
  ; at : float
  ; origin : Causal_origin.t option
  }

let decode_turn keeper json =
  let open Result.Syntax in
  let* row = Turn_record.of_json json in
  if not (String.equal keeper row.keeper) then Error "turn record belongs to another Keeper"
  else if not (Float.is_finite row.ts) then Error "invalid turn timestamp"
  else Ok { keeper; turn_ref = row.turn_ref; at = row.ts; origin = row.causal_origin }

let index_turn index { keeper; turn_ref; _ } =
  Origins.update (Ids.Turn_ref.to_string turn_ref) (function
    | None -> Some (Some keeper)
    | Some (Some prior) when String.equal prior keeper -> Some (Some keeper)
    | Some (None | Some _) -> Some None) index

let resolve index turn_ref =
  Origins.find_opt (Ids.Turn_ref.to_string turn_ref) index |> Option.join

let turn_edge resolve_author { keeper; at; origin; _ } =
  match origin with
  | Some (Causal_origin.Delegated_turn { parent_keeper; _ }) ->
    Some ((parent_keeper, keeper, Delegation), at)
  | Some (Verification_followup { origin_turn_ref = Some turn_ref; _ }) ->
    Option.map (fun source -> (source, keeper, Verification), at) (resolve_author turn_ref)
  | None | Some (Verification_followup { origin_turn_ref = None; _ }
                | Patchbay_passage _ | Direct_message _ | Scheduled _
                | Delegate_completion _ | Event_wake _ | Autonomous_cadence) -> None

let passage_source resolve_author (envelope : Patchbay_signal.trigger_envelope) origin_turn_ref =
  let from_turn () = Option.bind origin_turn_ref resolve_author in
  match envelope.source with
  | FC.Mod_keeper keeper -> Some (keeper, Patchbay)
  | Mod_verifier ->
    (* The verdict names the producer whose work the recipient hears about.
       The standalone verifier itself is not a Keeper. *)
    let open Patchbay_signal in
    (match envelope.fact with
     | Verification_verdict { producer = Some keeper; _ } -> Some (keeper, Verification)
     | Verification_verdict { producer = None; _ } ->
       Option.map (fun keeper -> keeper, Verification) (from_turn ())
     | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed | Approval _
     | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
     | Goal_measured | Goal_criterion_reviewed | Addon_output_committed _
     | Addon_exact_requested _ | Addon_action_completed _ | Schedule_tick _
     | Group_all_idle | Board_post_published | Board_comment_published | Board_upvoted
     | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
     | Connector_message _ | Connector_answer _ | Owner_mentioned _ | Tool_input _ -> None)
  | Mod_tasks | Mod_group _ | Mod_goal _ | Mod_panel _ | Mod_board _ | Mod_schedule _
  | Mod_addon _ | Mod_tool _ | Mod_utility _ | Mod_walk _ ->
    let kind =
      match Patchbay_signal.verification_id envelope with
      | Some _ -> Verification
      | None -> Patchbay
    in
    Option.map (fun keeper -> keeper, kind) (from_turn ())

let add edges (key, at) =
  Edges.update key (function
    | None -> Some (1, at)
    | Some (weight, latest) -> Some (weight + 1, Float.max latest at)) edges

let answer { window_s; max_edges } ~truncated ~degraded_sources edges =
  let newest (left, (_, a)) (right, (_, b)) =
    let by_time = Float.compare b a in
    if by_time = 0 then Stdlib.compare left right else by_time
  in
  let selected = Edges.bindings edges |> List.sort newest |> List.take max_edges in
  let nodes =
    List.fold_left (fun names ((source, target, _), _) ->
      Names.add source (Names.add target names)) Names.empty selected
  in
  let edge ((source, target, kind), (weight, last_at)) =
    `Assoc [ "source", `String source; "target", `String target
           ; "kind", `String (kind_name kind); "weight", `Int weight; "last_at", `Float last_at ]
  in
  nodes,
  `Assoc [ "window_s", `Int window_s; "max_edges", `Int max_edges
         ; "scope_notice", `String "현재 권한 범위 내 협업만 표시"
         ; "truncated", `Bool (truncated || Edges.cardinal edges > max_edges)
         ; "degraded_sources", Json_encode.string_list degraded_sources
         ; "nodes", Json_encode.string_list (Names.elements nodes)
         ; "edges", `List (List.map edge selected) ]

let max_stores = 128
let turns_per_page = 256
let max_deliveries = 4096

(* A busy store may hold a whole page of private incoming wakes. Charge
   its sender page only for turns cited by readable recipients. Resolve
   in batches, keeping the newest matches across batches in store order. *)
let index_cited_senders ~scan_references ~read_wakes overflow (index, cut, bad) =
  let pages = ref (List.map (fun store -> store, [], false, false) overflow) in
  let pending = Hashtbl.create turns_per_page in
  let flush () =
    let select_senders (store, previous, cut, bad) =
      let retained = List.fold_left (fun acc turn ->
        Names.add (Ids.Turn_ref.to_string turn.turn_ref) acc) Names.empty previous in
      let turns, more, error = read_wakes store (fun turn ->
        let key = Ids.Turn_ref.to_string turn.turn_ref in
        Hashtbl.mem pending key || Names.mem key retained) in
      store, turns, cut || more, bad || error
    in
    pages := List.map select_senders !pages;
    Hashtbl.clear pending
  in
  let remember turn_ref =
    Hashtbl.replace pending (Ids.Turn_ref.to_string turn_ref) ();
    if Hashtbl.length pending = max_deliveries then flush ();
    None
  in
  let turn_error, passage_error = scan_references remember in
  if Hashtbl.length pending > 0 then flush ();
  let extend (index, cut, bad) (_, turns, more, error) =
    List.fold_left index_turn index turns, cut || more, bad || error
  in
  List.fold_left extend (index, cut, bad || turn_error) !pages, passage_error

let read_turns ~config ~range ~in_window ~reads_keeper ~visible ~read_passages names =
  (* Keep a separate page for wakes so private incoming traffic cannot
     displace the Keeper's other turns. Neither page needs an upstream join. *)
  let primary turn =
    match turn.origin with
    | Some (Causal_origin.Delegated_turn { parent_keeper; _ }) -> reads_keeper parent_keeper
    | Some (Delegate_completion { child_keeper; _ }) -> reads_keeper child_keeper
    | Some (Verification_followup _ | Patchbay_passage _) -> false
    | None | Some (Direct_message _ | Scheduled _ | Event_wake _ | Autonomous_cadence) -> true
  in
  let read_page name store select =
    recent ~range ~limit:turns_per_page store ~decode:(decode_turn name)
      ~report_damage:(fun _ -> true)
      ~select:(fun turn -> if in_window turn.at then select turn else None)
  in
  let scan name =
    let store = Keeper_types_support.keeper_turn_record_store config name in
    let replay = ref [] and size = ref 0 in
    let select turn =
      if !size < turns_per_page then replay := turn :: !replay;
      incr size;
      if primary turn then Some turn else None
    in
    let origins, cut, degraded = read_page name store select in
    let cached = if !size > turns_per_page then None else Some !replay in
    (name, store, cached), origins, cut, degraded
  in
  let stores = List.map scan (List.take max_stores names) in
  let page (name, store, cached) select =
    match cached with
    | Some turns -> List.filter_map select turns, false, false
    | None -> read_page name store select
  in
  let links resolve_author store =
    page store (fun turn ->
      match turn_edge resolve_author turn with
      | Some (key, at) when visible key -> Some (key, at)
      | Some _ | None -> None)
  in
  let read_wakes store accept =
    page store (fun turn -> if not (primary turn) && accept turn then Some turn else None)
  in
  let authors (index, overflow, cut, bad) (store, origins, more, degraded) =
    let index = List.fold_left index_turn index origins in
    let wakes, full, error = read_wakes store (fun _ -> true) in
    let index, overflow =
      if full then index, store :: overflow
      else List.fold_left index_turn index wakes, overflow
    in
    index, overflow, cut || more, bad || degraded || error
  in
  let index, overflow, cut, bad =
    List.fold_left authors (Origins.empty, [], List.length names > max_stores, false) stores
  in
  let (index, cut, bad), passage_error =
    match overflow with
    | [] -> (index, cut, bad), false
    | _ :: _ ->
      let scan_references remember =
        let scan_links failed (store, _, _, _) =
          let _, _, error = links remember store in
          failed || error
        in
        let turn_error = List.fold_left scan_links false stores in
        let _, _, passage_error = read_passages remember in
        turn_error, passage_error
      in
      index_cited_senders ~scan_references ~read_wakes overflow (index, cut, bad)
  in
  let collect (edges, cut, bad) (store, _, _, _) =
    let found, truncated, error = links (resolve index) store in
    List.fold_left add edges found, cut || truncated, bad || error
  in
  let ambiguous = Origins.exists (fun _ author -> Option.is_none author) index in
  index, List.fold_left collect (Edges.empty, cut, bad || ambiguous) stores, passage_error

let read_passages ~range ~in_window ~reads_keeper ~visible store resolve_author =
  let edge at target envelope origin_turn_ref =
    if not (in_window at && reads_keeper target) then None
    else match passage_source resolve_author envelope origin_turn_ref with
    | Some (source, kind) when visible (source, target, kind) -> Some ((source, target, kind), at)
    | Some _ | None -> None
  in
  (* A single inbox delivery can traverse several cables. Count it once,
     at the delivery boundary, never again when its recipient's turn runs. *)
  let seen = ref Passage.Row_map.empty in
  let select (line : Passage.t) =
    match Passage.delivered_row line with
    | Some ((target, _) as id) when not (Passage.Row_map.mem id !seen) ->
      Option.map (fun link ->
        seen := Passage.Row_map.add id () !seen;
        link) (edge line.at target line.envelope line.origin_turn_ref)
    | Some _ | None -> None
  in
  (* The shared store has no caller scope of its own. A damaged row needs
     the same proof of both endpoints as an edge, even for metadata. *)
  let report_damage = function
    | Dated_jsonl.Malformed_json _ -> false
    | Dated_jsonl.Parsed json ->
      match Passage.routing_of_yojson json with
      | Error _ -> false
      | Ok route ->
        match route.receiver with
        | Passage.Keeper { name; _ } ->
          Option.is_some (edge route.at name route.envelope route.origin_turn_ref)
        | Addon_refresh _ | Addon_act _ | Panel _ | Walk _ | Connector_turn _
        | Connector_reply _ | Tool_run _ | Cable_end _ -> false
  in
  recent ~range ~limit:max_deliveries store ~decode:Passage.of_yojson ~report_damage ~select

let read ~config ~now ~names query =
  let since = now -. float_of_int query.window_s in
  let range = (Days.day_of since).date, (Days.day_of now).date in
  let in_window at = since <= at && at <= now in
  let allowed = Names.of_list names in
  let reads_keeper name = Names.mem name allowed in
  let visible (source, target, _) =
    not (String.equal source target) && reads_keeper source && reads_keeper target
  in
  let store =
    Dated_jsonl.open_store
      Dated_jsonl.Store.(at (Workspace.dated_store_root config) Root.Patchbay_passages)
  in
  let read_passages = read_passages ~range ~in_window ~reads_keeper ~visible store in
  let index, (edges, cut, bad_turns), passage_error =
    read_turns ~config ~range ~in_window ~reads_keeper ~visible ~read_passages names
  in
  let passages, truncated, bad_passages = read_passages (resolve index) in
  let degraded_sources =
    (if bad_turns then ["turn_records"] else [])
    @ (if passage_error || bad_passages then ["patchbay_passages"] else [])
  in
  answer query ~truncated:(cut || truncated) ~degraded_sources (List.fold_left add edges passages)

let handle_get state request reqd =
  let refuse () =
    Context.respond reqd (Context.refused Login_routes.Forbidden_403 "Keeper read access required")
  in
  match Context.current (), Readers.current () with
  | None, _ | Some _, None -> refuse ()
  | Some context, Some admission ->
    match query request with
    | Error detail -> Context.respond reqd (Context.refused Login_routes.Bad_request_400 detail)
    | Ok bounds ->
      let config = Mcp_server.workspace_config state in
      let names = readable_names context in
      let now = Time_compat.now () in
      let nodes, json =
        match names with
        | [] | [_] -> answer bounds ~truncated:false ~degraded_sources:[] Edges.empty
        | _ :: _ :: _ ->
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            read ~config ~now ~names bounds)
      in
      let access = Names.fold (fun keeper reader ->
        Readers.on_keeper reader ~scope:Context.Private_read ~keeper) nodes admission
      in
      (* Read_auth binds Response.with_caller_cache_scope including the authz
         ledger head. Keep that binding on the request fiber for 200 and 304. *)
      if Readers.still_admitted access then Response.json_value ~request json reqd
      else refuse ()
