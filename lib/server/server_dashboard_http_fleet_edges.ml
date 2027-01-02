module Context = Server_auth_context
module Readers = Server_keeper_event_readers
module Response = Http_server_eio.Response
module Days = Dated_jsonl_kept_days
module Names = Set.Make (String)
module Sender_turns = Map.Make (struct
  type t = string * string
  let compare = Stdlib.compare
end)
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

type 'a visit_decision =
  | Ignore_invisible
  | Skip_visible
  | Keep_visible of 'a

type 'a recent_scan =
  { rows : 'a list
  ; truncated : bool
  ; degraded : bool
  }

(* Read at most two UTC dates per store, in reverse chunks. Classify rows in
   the caller's visible scope before charging [max_scanned] or [limit] so
   private activity in shared or cross-account ledgers never displaces visible
   rows, changes weights, flips [truncated], or alters validators. Visible
   excluded rows still charge [max_scanned] so day files filled with visible
   non-causal or excluded rows stop cleanly instead of scanning to byte 0. *)
let recent ~range:(since, until) ~limit ~max_scanned store ~decode ~report_damage
    ?(on_admitted = fun _ -> ()) ~classify =
  let rows = ref [] and count = ref 0 and scanned = ref 0 and degraded = ref false in
  let meter = Eio_guard.create_yield_meter () in
  let damaged entry =
    if not (report_damage entry) then None
    else if !scanned >= max_scanned then Some ()
    else (
      incr scanned;
      degraded := true;
      None)
  in
  let visit entry =
    Eio_guard.yield_step meter;
    match entry with
    | Dated_jsonl.Malformed_json _ -> damaged entry
    | Dated_jsonl.Parsed json ->
      match decode json with
      | Error _ -> damaged entry
      | Ok row ->
        match classify row with
        | Ignore_invisible -> None
        | Skip_visible ->
          if !scanned >= max_scanned then Some ()
          else (
            incr scanned;
            on_admitted row;
            None)
        | Keep_visible value ->
          if !scanned >= max_scanned || !count = limit then Some ()
          else (
            incr scanned;
            incr count;
            on_admitted row;
            rows := value :: !rows;
            None)
  in
  (* A quiet day has no file. Only a file missing after selection is a
     failed read. Opening every possible date directly conflates the two. *)
  match Dated_jsonl.range_day_file_paths_result store ~since ~until with
  | Error _ -> { rows = []; truncated = false; degraded = true }
  | Ok files ->
    let truncated =
      List.exists (fun file ->
        match Dated_jsonl.find_latest_entry_in_file_result file visit with
        | Error _ -> degraded := true; false
        | Ok found -> Option.is_some found) (List.rev files)
    in
    { rows = !rows; truncated; degraded = !degraded }

(* Turn references are local to the Keeper that recorded them. Never use
   uniqueness within a time window, page or caller's view as proof of identity. *)
let decode_turn keeper json =
  let open Result.Syntax in
  let* row = Turn_record.of_json json in
  if not (String.equal keeper row.keeper) then Error "turn record belongs to another Keeper"
  else if not (Float.is_finite row.ts) then Error "invalid turn timestamp"
  else Ok row

type witness = Explicit | Tool_turn of (string * string)

let passage_source (envelope : Patchbay_signal.trigger_envelope) origin_turn_ref =
  let open Patchbay_signal in
  match envelope.source with
  | FC.Mod_keeper keeper -> Some (keeper, Patchbay, Explicit)
  | Mod_verifier | Mod_tool _ ->
    (match envelope.fact with
     | Verification_verdict { producer = Some keeper; _ }
       when FC.equal_module_addr envelope.source FC.Mod_verifier ->
       Some (keeper, Verification, Explicit)
     | Tool_succeeded { tool_name } | Tool_failed { tool_name }
       when FC.equal_module_addr envelope.source (FC.Mod_tool tool_name) ->
       (* Only Tool_settled declares its actor to be the Keeper that called
          this tool. Require its turn in the same Keeper's own store as well. *)
       (match envelope.actor, origin_turn_ref with
        | Some keeper, Some turn ->
          Some (keeper, Patchbay, Tool_turn (keeper, Ids.Turn_ref.to_string turn))
        | None, _ | _, None -> None)
     | Verification_verdict _ | Tool_called _ | Tool_succeeded _ | Tool_failed _
     | Turn_closed | Approval _ | Task_submitted | Task_created
     | Task_transitioned _ | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed
     | Addon_output_committed _ | Addon_exact_requested _ | Addon_action_completed _
     | Schedule_tick _ | Group_all_idle | Board_post_published | Board_comment_published
     | Board_upvoted | Panel_settled | Panel_degraded | Walk_ended _ | Check_ended _
     | Connector_message _ | Connector_answer _ | Owner_mentioned _ | Tool_input _ -> None)
  | Mod_tasks | Mod_group _ | Mod_goal _ | Mod_panel _ | Mod_board _ | Mod_schedule _
  | Mod_addon _ | Mod_utility _ | Mod_walk _ -> None

(* A delivery requiring a matching sender turn stops counting as soon
   as either record leaves the window. Keep only the two extrema needed
   for ordering and expiry, even for large groups. *)
type aggregate = { weight : int; latest : float; oldest : float }

let add_with_source edges ~depends_on (key, at) =
  let oldest = Float.min at depends_on in
  Edges.update key (function
    | None -> Some { weight = 1; latest = at; oldest }
    | Some previous ->
      Some { weight = previous.weight + 1; latest = Float.max previous.latest at
           ; oldest = Float.min previous.oldest oldest }) edges

let add edges ((_, at) as link) = add_with_source edges ~depends_on:at link

let answer { window_s; max_edges } ~truncated ~degraded_sources edges =
  let newest (left, a) (right, b) =
    let by_time = Float.compare b.latest a.latest in
    if by_time = 0 then Stdlib.compare left right else by_time
  in
  let selected = Edges.bindings edges |> List.sort newest |> List.take max_edges in
  let nodes =
    List.fold_left (fun names ((source, target, _), _) ->
      Names.add source (Names.add target names)) Names.empty selected
  in
  let expiry =
    match selected with
    | [] -> None
    | (_, first) :: rest ->
      let oldest = List.fold_left (fun at (_, group) -> Float.min at group.oldest)
          first.oldest rest in
      Some (oldest +. float_of_int window_s)
  in
  let edge ((source, target, kind), { weight; latest = last_at; oldest = _ }) =
    `Assoc [ "source", `String source; "target", `String target
           ; "kind", `String (kind_name kind); "weight", `Int weight; "last_at", `Float last_at ]
  in
  nodes, expiry,
  `Assoc [ "window_s", `Int window_s; "max_edges", `Int max_edges
         ; "scope_notice", `String "현재 권한 범위 내 협업만 표시"
         ; "truncated", `Bool (truncated || Edges.cardinal edges > max_edges)
         ; "degraded_sources", Json_encode.string_list degraded_sources
         ; "nodes", Json_encode.string_list (Names.elements nodes)
         ; "edges", `List (List.map edge selected) ]

let max_stores = 128
let turns_per_page = 256
let max_deliveries = 4096
let max_scanned_turns_per_keeper = 8192
let max_total_scanned_turns = 65536
let max_scanned_passages = 32768

(* The durable request binds the submitting worker, task and turn. Keep
   only those fields, request each id at most once and never enumerate
   the verification directory. *)
let submissions = Verification.listing ~max_entries:max_deliveries ~project:(fun request ->
  Ok (request.task_id, request.origin_turn_ref, request.worker)) ()

let read_turns ~(config : Workspace.config) ~range ~in_window ~reads_keeper ~visible ~cited names =
  let selected_names = List.take max_stores names in
  let cut = ref (List.length names > max_stores) and bad = ref false in
  (* Divide the total turn-scan budget equally across readable Keepers so
     order-independent fair sharing prevents early noisy Keepers from starving
     later Keepers' edges or [cited] sender-turn confirmations. *)
  let per_keeper_budget =
    Int.min max_scanned_turns_per_keeper
      (max_total_scanned_turns / Int.max 1 (List.length selected_names))
  in
  let confirmed = ref Sender_turns.empty in
  let requests = Hashtbl.create turns_per_page in
  let submission id =
    match Hashtbl.find_opt requests id with
    | Some prior -> prior
    | None when Hashtbl.length requests = max_deliveries -> cut := true; None
    | None ->
      let result = Verification.list_projected_ids submissions config.base_path [id] in
      if result.named.unreadable <> [] then bad := true;
      let value = List.nth_opt result.named.readable 0 in
      Hashtbl.add requests id value;
      value
  in
  let collect edges name =
    let store = Keeper_types_support.keeper_turn_record_store config name in
    let classify (turn : Turn_record.t) =
      let key = name, Ids.Turn_ref.to_string turn.turn_ref in
      let is_cited = in_window turn.ts && Sender_turns.mem key cited in
      match turn.causal_origin with
      | Some (Causal_origin.Delegated_turn { parent_keeper; _ }) ->
        if not (reads_keeper parent_keeper) then
          if is_cited then Skip_visible else Ignore_invisible
        else if in_window turn.ts && visible (parent_keeper, name, Delegation) then
          Keep_visible ((parent_keeper, name, Delegation), turn.ts)
        else Skip_visible
      | Some (Verification_followup { task_id; verification_id; origin_turn_ref = Some origin }) ->
        if not (in_window turn.ts) then Ignore_invisible
        else
          (match submission verification_id with
           | Some (task, Some recorded, worker)
             when reads_keeper worker
                  && String.equal task task_id
                  && Ids.Turn_ref.equal recorded origin
                  && visible (worker, name, Verification) ->
             Keep_visible ((worker, name, Verification), turn.ts)
           | Some (_, _, worker) when reads_keeper worker -> Skip_visible
           | Some _ | None -> if is_cited then Skip_visible else Ignore_invisible)
      | Some (Verification_followup { origin_turn_ref = None; _ }) ->
        if is_cited then Skip_visible else Ignore_invisible
      | Some (Delegate_completion { child_keeper; _ }) ->
        if reads_keeper child_keeper || is_cited then Skip_visible else Ignore_invisible
      | None
      | Some (Patchbay_passage _ | Direct_message _ | Scheduled _
             | Event_wake _ | Autonomous_cadence) ->
        Skip_visible
    in
    let on_admitted (turn : Turn_record.t) =
      if in_window turn.ts then (
        let key = name, Ids.Turn_ref.to_string turn.turn_ref in
        if Sender_turns.mem key cited then
          (* Any remaining match suffices if the same turn appears twice. *)
          confirmed := Sender_turns.update key (function
            | None -> Some turn.ts
            | Some at -> Some (Float.max at turn.ts)) !confirmed)
    in
    let scan =
      recent ~range ~limit:turns_per_page ~max_scanned:per_keeper_budget store
        ~decode:(decode_turn name) ~report_damage:(fun _ -> true)
        ~on_admitted ~classify
    in
    if scan.truncated then cut := true;
    if scan.degraded then bad := true;
    List.fold_left add edges scan.rows
  in
  let edges = List.fold_left collect Edges.empty selected_names in
  edges, !confirmed, !cut, !bad

let read_passages ~range ~in_window ~reads_keeper ~visible store =
  let edge at target envelope origin_turn_ref =
    if not (in_window at && reads_keeper target) then None
    else match passage_source envelope origin_turn_ref with
    | Some (source, kind, proof) when visible (source, target, kind) ->
      Some (proof, ((source, target, kind), at))
    | Some _ | None -> None
  in
  (* A single inbox delivery can traverse several cables. Count it once,
     at the delivery boundary, never again when its recipient's turn runs.
     Only charge [max_scanned_passages] for passages whose source and target
     are both readable by this caller so invisible private activity in the
     shared ledger can never perturb [truncated], weights, or validators. *)
  let seen = ref Passage.Row_map.empty in
  let classify (line : Passage.t) =
    match line.receiver with
    | Passage.Keeper { name = target; _ } when reads_keeper target ->
      (match passage_source line.envelope line.origin_turn_ref with
       | Some (source, kind, proof) when reads_keeper source ->
         (match Passage.delivered_row line with
          | Some id
            when in_window line.at
                 && visible (source, target, kind)
                 && not (Passage.Row_map.mem id !seen) ->
            Keep_visible (proof, ((source, target, kind), line.at))
          | Some _ | None -> Skip_visible)
       | Some _ | None -> Ignore_invisible)
    | Passage.Keeper _
    | Addon_refresh _ | Addon_act _ | Panel _ | Walk _ | Connector_turn _
    | Connector_reply _ | Tool_run _ | Cable_end _ -> Ignore_invisible
  in
  let on_admitted (line : Passage.t) =
    match Passage.delivered_row line with
    | Some ((target, _) as id) when in_window line.at && reads_keeper target ->
      (match passage_source line.envelope line.origin_turn_ref with
       | Some (source, kind, _) when visible (source, target, kind) ->
         seen := Passage.Row_map.add id () !seen
       | Some _ | None -> ())
    | Some _ | None -> ()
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
          (match edge route.at name route.envelope route.origin_turn_ref with
           | Some (Explicit, _) -> true
           | Some (Tool_turn _, _) | None -> false)
        | Addon_refresh _ | Addon_act _ | Panel _ | Walk _ | Connector_turn _
        | Connector_reply _ | Tool_run _ | Cable_end _ -> false
  in
  let scan =
    recent ~range ~limit:max_deliveries ~max_scanned:max_scanned_passages store
      ~decode:Passage.of_yojson ~report_damage ~on_admitted ~classify
  in
  scan.rows, scan.truncated, scan.degraded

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
  let passages, truncated, bad_passages = read_passages ~range ~in_window ~reads_keeper ~visible store in
  let cited = List.fold_left (fun set -> function
    | Explicit, _ -> set
    | Tool_turn key, _ -> Sender_turns.add key () set) Sender_turns.empty passages
  in
  let edges, confirmed, cut, bad_turns =
    read_turns ~config ~range ~in_window ~reads_keeper ~visible ~cited names
  in
  let add_passage edges = function
    | Explicit, link -> add edges link
    | Tool_turn key, link ->
      match Sender_turns.find_opt key confirmed with
      | Some depends_on -> add_with_source edges ~depends_on link
      | None -> edges
  in
  let degraded_sources =
    (if bad_turns then ["turn_records"] else [])
    @ (if bad_passages then ["patchbay_passages"] else [])
  in
  answer query ~truncated:(cut || truncated) ~degraded_sources (List.fold_left add_passage edges passages)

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
      let nodes, expiry, json =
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
      if not (Readers.still_admitted access) then refuse ()
      else
        let extra_headers =
          match expiry with
          | None -> []
          | Some at ->
            (* [in_window] includes the lower bound. Re-read just past it. *)
            let seconds = Float.min (float_of_int bounds.window_s)
                (Float.max 0. (at -. Time_compat.now ())) in
            let ms = 1 + int_of_float (seconds *. 1000.) in
            [Server_auth.revalidate_after_ms_header, string_of_int ms]
        in
        Response.json_value ~request ~extra_headers json reqd
