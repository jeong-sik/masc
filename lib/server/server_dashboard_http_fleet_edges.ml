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
let recent ~range:(since, until) ~limit store ~decode ~select =
  let rows = ref [] and count = ref 0 and degraded = ref false in
  let visit = function
    | Dated_jsonl.Malformed_json _ -> degraded := true; None
    | Dated_jsonl.Parsed json ->
      match decode json with
      | Error _ -> degraded := true; None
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

let turn_edge index { keeper; at; origin; _ } =
  match origin with
  | Some (Causal_origin.Delegated_turn { parent_keeper; _ }) ->
    Some ((parent_keeper, keeper, Delegation), at)
  | Some (Verification_followup { origin_turn_ref = Some turn_ref; _ }) ->
    Option.map (fun source -> (source, keeper, Verification), at) (resolve index turn_ref)
  | None | Some (Verification_followup { origin_turn_ref = None; _ }
                | Patchbay_passage _ | Direct_message _ | Scheduled _
                | Delegate_completion _ | Event_wake _ | Autonomous_cadence) -> None

let passage_source index (line : Passage.t) =
  let from_turn () = Option.bind line.origin_turn_ref (resolve index) in
  match line.envelope.source with
  | FC.Mod_keeper keeper -> Some (keeper, Patchbay)
  | Mod_verifier ->
    (* The verdict names the producer whose work the recipient hears about.
       The standalone verifier itself is not a Keeper. *)
    let open Patchbay_signal in
    (match line.envelope.fact with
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
      match Patchbay_signal.verification_id line.envelope with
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

let read_turns ~config ~range ~in_window ~reads_keeper ~visible names =
  (* First find turns with a known, readable origin. A wake that only names
     an opaque Turn_ref cannot occupy this page or displace a visible issuer.
     Keep a small replay buffer to avoid a second file read on quiet stores. *)
  let scan name =
    let store = Keeper_types_support.keeper_turn_record_store config name in
    let replay = ref [] and size = ref 0 in
    let select turn =
      if not (in_window turn.at) then None
      else begin
        if !size < turns_per_page then replay := turn :: !replay;
        incr size;
        match turn.origin with
        | Some (Causal_origin.Delegated_turn { parent_keeper; _ }) ->
          if reads_keeper parent_keeper then Some turn else None
        | Some (Delegate_completion { child_keeper; _ }) ->
          if reads_keeper child_keeper then Some turn else None
        | Some (Verification_followup _ | Patchbay_passage _) -> None
        | None | Some (Direct_message _ | Scheduled _ | Event_wake _ | Autonomous_cadence) ->
          Some turn
      end
    in
    let origins, cut, degraded =
      recent ~range ~limit:turns_per_page store ~decode:(decode_turn name) ~select
    in
    let cached = if !size > turns_per_page then None else Some !replay in
    (name, store, cached), origins, cut, degraded
  in
  let stores = List.map scan (List.take max_stores names) in
  let page (name, store, cached) select =
    match cached with
    | Some turns -> List.filter_map select turns, false, false
    | None -> recent ~range ~limit:turns_per_page store ~decode:(decode_turn name)
                ~select:(fun turn -> if in_window turn.at then select turn else None)
  in
  let roots =
    List.fold_left (fun acc (_, turns, _, _) -> List.fold_left index_turn acc turns)
      Origins.empty stores
  in
  (* A resolved wake may itself originate another passage or verification.
     Keep this join one hop deep, independent of Keeper traversal order. *)
  let joined turn =
    match turn.origin with
    | Some (Causal_origin.Verification_followup { origin_turn_ref; _ }
           | Patchbay_passage { origin_turn_ref; _ }) ->
      Option.map (fun _ -> turn) (Option.bind origin_turn_ref (resolve roots))
    | None | Some (Direct_message _ | Delegated_turn _ | Scheduled _
                  | Delegate_completion _ | Event_wake _ | Autonomous_cadence) -> None
  in
  let extend (index, cut, bad) (store, _, more, degraded) =
    let turns, truncated, error = page store joined in
    List.fold_left index_turn index turns, cut || more || truncated, bad || degraded || error
  in
  let index, cut, bad =
    List.fold_left extend (roots, List.length names > max_stores, false) stores
  in
  let link turn =
    match turn_edge index turn with
    | Some (key, at) when visible key -> Some (key, at)
    | Some _ | None -> None
  in
  let collect (edges, cut, bad) (store, _, _, _) =
    let links, truncated, error = page store link in
    List.fold_left add edges links, cut || truncated, bad || error
  in
  let ambiguous = Origins.exists (fun _ author -> Option.is_none author) index in
  index, List.fold_left collect (Edges.empty, cut, bad || ambiguous) stores

let read ~config ~now ~names query =
  let since = now -. float_of_int query.window_s in
  let range = (Days.day_of since).date, (Days.day_of now).date in
  let in_window at = since <= at && at <= now in
  let allowed = Names.of_list names in
  let reads_keeper name = Names.mem name allowed in
  let visible (source, target, _) =
    not (String.equal source target) && reads_keeper source && reads_keeper target
  in
  let index, (edges, cut, bad_turns) =
    read_turns ~config ~range ~in_window ~reads_keeper ~visible names
  in
  (* A single inbox delivery can traverse several cables. Count it once,
     at the delivery boundary, never again when its recipient's turn runs. *)
  let seen = ref Passage.Row_map.empty in
  let select (line : Passage.t) =
    if not (in_window line.at) then None
    else match Passage.delivered_row line, passage_source index line with
    | Some ((target, _) as id), Some (source, kind)
      when visible (source, target, kind) && not (Passage.Row_map.mem id !seen) ->
      seen := Passage.Row_map.add id () !seen;
      Some ((source, target, kind), line.at)
    | (Some _ | None), (Some _ | None) -> None
  in
  let store =
    Dated_jsonl.open_store
      Dated_jsonl.Store.(at (Workspace.dated_store_root config) Root.Patchbay_passages)
  in
  let passages, truncated, bad_passages =
    recent ~range ~limit:max_deliveries store ~decode:Passage.of_yojson ~select
  in
  let degraded_sources =
    (if bad_turns then ["turn_records"] else [])
    @ (if bad_passages then ["patchbay_passages"] else [])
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
