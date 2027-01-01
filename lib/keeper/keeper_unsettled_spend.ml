module Spend = Keeper_turn_spend
module Usage = Keeper_usage_resolution

module Receipt = Keeper_spend_publication
module Ledger = Keeper_turn_spend_ledger

type pending =
  { interrupted : ((string * int) * Spend.attempt list) list
  ; retry : Receipt.t list
  }

let empty = { interrupted = []; retry = [] }

type outcome =
  { scanned_rows : int
  ; settled_turns : int
  ; settled_readings : int
  ; unplaced_rows : int
  ; pending : pending
  ; undecodable : string list
  ; unwritten_turns : int
  }

let belongs_to ~agent_name json =
  match Json_util.assoc_member_opt "agent" json with
  | Some (`String agent) -> String.equal agent agent_name
  | Some _ | None -> false
;;

(* A manual cost entry has no inference identity. It cannot close a Keeper
   execution even if it names the same agent and was appended later. *)
let collect_until_settlement ~agent_name ~collect json =
  if not (belongs_to ~agent_name json) then None
  else match Cost_ledger.of_json json with
    | Ok { source = Manual_cli; _ } -> None
    | Ok { source = Auto_trajectory _; usage_projection = Resolved_delta | Resolved_attempt_delta _; _ } -> Some ()
    | Ok { source = Auto_trajectory _; usage_projection = Raw_observation _; _ }
    | Error _ -> collect json; None
;;

let unsettled_rows ~agent_name newest_first =
  let rows = ref [] in
  let collect json = rows := json :: !rows in
  ignore (List.find_map (collect_until_settlement ~agent_name ~collect) newest_first);
  !rows
;;

type placed =
  { turn : string * int
  ; task_id : string option
  ; attempt : string * string * int
  ; observation : Keeper_spend_observation.t
  }

let int_member key json =
  match Keeper_metric_usage.values key json with
  | [ `Int value ] when value >= 0 -> Some value
  | _ -> None
;;

let string_member key json =
  match Keeper_metric_usage.values key json with
  | [ `String value ] when not (String.equal (String.trim value) "") -> Some value
  | _ -> None
;;

let attempt_of_json json =
  match
    string_member "routing_run_id" json, string_member "runtime_id" json,
    int_member "lane_attempt_index" json
  with
  | Some run, Some runtime, Some index -> Some (run, runtime, index)
  | _ -> None
;;

(* The producer writes the observation it consumed and a scope next to
   it. A conflicting scope must not turn a running count into a request,
   or move the cursor of a different conversation. *)
let observation_of_json ~scope json =
  let open Result.Syntax in
  match Keeper_metric_usage.values Keeper_spend_observation.field json with
  | [] | [ `Null ] -> Ok None
  | _ :: _ :: _ -> Error "duplicate spend_observation"
  | [ observation_json ] ->
    let* observation = Keeper_spend_observation.of_json observation_json
      |> Result.map_error (Printf.sprintf "%s: %s" Keeper_spend_observation.field) in
    match observation with
    | Agent_core_response _ ->
      if scope = Runtime_usage_scope.Per_request then Ok (Some observation)
      else Error "response and cost row scopes differ"
    | Client_report report ->
      if scope <> report.usage_scope then Error "client and cost row scopes differ"
      else if scope = Runtime_usage_scope.Conversation_cumulative &&
              (String.equal (String.trim report.conversation_id) ""
               || Keeper_metric_usage.values "conversation_id" json <> [ `String report.conversation_id ]
               || Keeper_metric_usage.values "conversation_position" json <>
                  [ `String (Usage.position_to_string report.position) ])
      then Error "client and cost row conversation identities differ"
      else Ok (Some observation)
;;

type placement =
  | Placed of placed
  | Unplaced
  | Undecodable of string

let place json =
  match Cost_ledger.of_json json with
  | Error error -> Undecodable (Cost_ledger.decode_error_to_string error)
  | Ok row ->
    (match row.source, row.usage_projection with
     | Cost_ledger.Auto_trajectory identity, Cost_ledger.Raw_observation scope ->
       (match observation_of_json ~scope json, attempt_of_json json with
        | Error error, _ -> Undecodable error
        | Ok (Some observation), Some attempt ->
          Placed
            { turn = identity.trace_id, identity.keeper_turn_id
            ; task_id = row.task_id
            ; attempt
            ; observation
            }
        | Ok None, _ | Ok (Some _), None -> Unplaced)
     | Cost_ledger.Manual_cli, _
     | Cost_ledger.Auto_trajectory _, (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _)
       -> Unplaced)
;;

(* Keys in order of first appearance, each with its values in order. *)
let group_in_order key_of values =
  let keys_rev, table =
    List.fold_left
      (fun (keys_rev, table) value ->
         let key = key_of value in
         match List.assoc_opt key table with
         | Some members -> keys_rev, (key, value :: members) :: List.remove_assoc key table
         | None -> key :: keys_rev, (key, [ value ]) :: table)
      ([], [])
      values
  in
  List.rev_map (fun key -> key, List.rev (List.assoc key table)) keys_rev
;;

let spend_of_attempts attempts =
  List.fold_left
    (fun spend ((routing_run_id, runtime_id, lane_attempt_index), rows) ->
       let started =
         Keeper_turn_spend.start_attempt spend ~routing_run_id ~runtime_id ~lane_attempt_index
       in
       List.fold_left
         (fun spend placed ->
            match Keeper_spend_observation.observe ~task_id:placed.task_id spend placed.observation with
            | Ok spend -> spend
            (* Unreachable: the attempt was started just above. *)
            | Error Keeper_turn_spend.No_attempt_started -> spend)
         started
         rows)
    Keeper_turn_spend.empty
    attempts
;;

let settle_rows ~masc_root ~agent_name ~observed_at rows =
  let placements = List.map place rows in
  let placed =
    List.filter_map
      (function
        | Placed placed -> Some placed
        | Unplaced | Undecodable _ -> None)
      placements
  in
  let undecodable =
    List.filter_map
      (function
        | Undecodable reason -> Some reason
        | Placed _ | Unplaced -> None)
      placements
  in
  let turns =
    group_in_order (fun placed -> placed.turn) placed
    |> List.map (fun (key, turn_rows) ->
         let attempts = group_in_order (fun placed -> placed.attempt) turn_rows in
         key, Spend.attempts (spend_of_attempts attempts))
  in
  let needs_cursor (row : placed) =
    match row.observation with
    | Client_report { usage_scope = Conversation_cumulative; _ } -> true
    | Agent_core_response _
    | Client_report { usage_scope = Per_request | Turn_total | Usage_scope_unavailable; _ } -> false
  in
  (* The newest resolved row ends the reverse scan. Writing a neighbouring
     request early would hide an uncommitted counter on a second restart. *)
  let pending, immediate =
    if List.exists needs_cursor placed then turns, [] else [], turns in
  let settled_readings, unwritten_turns =
    List.fold_left
      (fun (settled, unwritten) ((trace_id, keeper_turn_id), attempts) ->
         let resolved, _ = Spend.resolve ~cursor:Usage.empty_cursors ~observed_at attempts in
         let written = Keeper_turn_spend_ledger.write
             ~masc_root ~agent_name ~trace_id ~keeper_turn_id resolved in
         ( settled + List.length resolved
         , match written with
           | Ok () -> unwritten
           | Error (_ : Keeper_hooks_agent_core.append_failure) -> unwritten + 1 ))
      (0, 0) immediate
  in
  { scanned_rows = List.length rows
  ; settled_turns = List.length immediate
  ; settled_readings
  ; pending = { interrupted = pending; retry = [] }
  ; unplaced_rows = List.length rows - List.length placed - List.length undecodable
  ; undecodable
  ; unwritten_turns
  }
;;

(* A process can die after committing both positions and spend but before
   all the rows land. Reconcile the committed keys against the ledger in
   the same reverse walk. Only the suffix above the first settlement is
   raw work. Do not write a retry in front of a newer cancelled execution. *)
let settle ~masc_root ~agent_name ~cursor ~born_at ~observed_at =
  let store = Cost_ledger.store_of_masc_root masc_root in
  let scanned = ref 0 in
  let rows_oldest_first = ref [] in
  let committed = Usage.publications cursor
    |> List.filter (fun (r : Receipt.t) -> String.equal r.agent agent_name) in
  let missing = ref committed in
  let at_suffix = ref true in
  let stop_at_newest_resolved = function
    | Dated_jsonl.Malformed_json _ -> None
    | Dated_jsonl.Parsed json ->
      incr scanned;
      if belongs_to ~agent_name json then (
        match Cost_ledger.of_json json with
        | Ok { source = Manual_cli; _ } -> ()
        | Ok ({ source = Auto_trajectory _; usage_projection =
                   (Resolved_delta | Resolved_attempt_delta _); _ } as row) ->
          at_suffix := false;
          Option.iter (fun key ->
            missing := List.filter (fun (r : Receipt.t) ->
              Cost_ledger.compare_inference_key r.key key <> 0) !missing)
            (Cost_ledger.inference_key row)
        | Ok { source = Auto_trajectory turn; usage_projection = Raw_observation _; _ }
          when List.exists (fun receipt -> Receipt.covers receipt turn) committed -> ()
        | Ok { source = Auto_trajectory _; usage_projection = Raw_observation _; _ }
        | Error _ ->
          if !at_suffix then rows_oldest_first := json :: !rows_oldest_first);
      if not !at_suffix && List.is_empty !missing then Some () else None
  in
  (* A row lands in the day file of the moment it is appended, and the Keeper
     appends nothing before it is created, so its rows are all in the day
     files from its creation day to the day it is observed. *)
  let rec visit_newest_first = function
    | [] -> Ok ()
    | path :: older ->
      (match Dated_jsonl.find_latest_entry_in_file_result path stop_at_newest_resolved with
       | Error _ as error -> error
       | Ok (Some ()) -> Ok ()
       | Ok None -> visit_newest_first older)
  in
  (* A missing sibling need not scan past the day of the oldest
     pending publication. A later raw observation cannot predate it. *)
  let since =
    match committed with
    | [] -> Jsonl_writer.day_key ~ts:born_at
    | h :: rest ->
      List.fold_left (fun first (r : Receipt.t) ->
        if String.compare first r.day <= 0 then first else r.day) h.day rest
  in
  match
    Dated_jsonl.range_day_file_paths_result store
      ~since
      ~until:(Jsonl_writer.day_key ~ts:observed_at)
  with
  | Error error -> Error error
  | Ok days_oldest_first ->
    (match visit_newest_first (List.rev days_oldest_first) with
     | Error error -> Error error
     | Ok () ->
       let outcome = settle_rows ~masc_root ~agent_name ~observed_at !rows_oldest_first in
       let retry =
         if not (List.is_empty outcome.pending.interrupted) || outcome.unwritten_turns > 0
         then !missing
         else List.filter (fun receipt ->
           Result.is_error
             (Keeper_hooks_agent_core_cost_events.retry_publication ~masc_root receipt)) !missing
       in
       Ok { outcome with scanned_rows = !scanned
          ; pending = { outcome.pending with retry } })
;;

(* The Keepers whose newest execution in this process handed its
   [settled_start] back, by masc root and name, holding the [created_at] of
   the Keeper that did. A Keeper re-created under the same name has another
   [created_at], so it reads the ledger again. An entry is taken out when an
   execution starts: the execution writes raw rows from then on, and only its
   own commit puts the entry back. *)
let committed_keepers : (string * string, string) Hashtbl.t = Hashtbl.create 64
let committed_keepers_lock = Mutex.create ()

type settled_start =
  { keeper : string * string
  ; created_at : string
  ; pending : pending
  }

let take_committed keeper =
  Mutex.protect committed_keepers_lock (fun () ->
    let committed = Hashtbl.find_opt committed_keepers keeper in
    Hashtbl.remove committed_keepers keeper;
    committed)
;;

let record_committed { keeper; created_at; pending = _ } =
  Mutex.protect committed_keepers_lock (fun () ->
    Hashtbl.replace committed_keepers keeper created_at)
;;

let read_and_settle ~masc_root ~agent_name ~cursor ~created_at (start : settled_start) =
  match Workspace_resilience.Time.parse_iso8601_opt created_at with
  | None ->
    Log.Keeper.warn ~keeper_name:agent_name
      "spend a cancelled execution left out is not settled: created_at %S is not an ISO 8601 time"
      created_at;
    None
  | Some born_at ->
  match settle ~masc_root ~agent_name ~cursor ~born_at ~observed_at:(Time_compat.now ()) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Keeper.warn ~keeper_name:agent_name
      "settling a cancelled execution's spend raised: %s" (Printexc.to_string exn);
    None
  | Ok outcome ->
    if outcome.settled_readings > 0 || outcome.unplaced_rows > 0
    then
      Log.Keeper.info ~keeper_name:agent_name
        "settled spend a cancelled execution left out: turns=%d readings=%d unplaced=%d scanned=%d"
        outcome.settled_turns outcome.settled_readings outcome.unplaced_rows outcome.scanned_rows;
    (match outcome.undecodable with
     | [] -> ()
     | oldest :: _ ->
       Log.Keeper.warn ~keeper_name:agent_name
         "%d raw cost rows a cancelled execution left do not decode and were not settled; oldest: %s"
         (List.length outcome.undecodable) oldest);
    if outcome.unwritten_turns > 0
    then (
      Log.Keeper.warn ~keeper_name:agent_name
        "settling a cancelled execution's spend left a resolved row of %d turns out of the ledger; the next execution reads the ledger again"
        outcome.unwritten_turns;
      None)
    else Some { start with pending = outcome.pending }
  | Error error ->
    Log.Keeper.warn ~keeper_name:agent_name
      "could not read the cost ledger to settle a cancelled execution's spend: %s"
      (Dated_jsonl.read_error_to_string error);
    None
;;

let settle_before_execution ~masc_root ~agent_name ~created_at ~cursor =
  let keeper = masc_root, agent_name in
  let start = { keeper; created_at; pending = empty } in
  match take_committed keeper with
  | Some committed_created_at when String.equal committed_created_at created_at ->
    Some start
  | Some _ | None -> read_and_settle ~masc_root ~agent_name ~cursor ~created_at start
;;

type recovery =
  { cursor : Usage.cursors
  ; turns : ((string * int) * Spend.resolved list) list
  ; retry : Receipt.t list
  }

let prepare (start : settled_start option) ~cursor ~observed_at =
  match start with
  | None -> { cursor; turns = []; retry = [] }
  | Some { pending; _ } ->
    let cursor, turns =
      List.fold_left_map
        (fun cursor (key, attempts) ->
           let resolved, next = Spend.resolve ~cursor ~observed_at attempts in
           next, (key, resolved))
        (Usage.with_publications cursor []) pending.interrupted
    in
    { cursor; turns; retry = pending.retry }
;;

let cursor recovery = recovery.cursor
let readings recovery = List.concat_map snd recovery.turns

type publication =
  { agent_name : string
  ; events : Ledger.event list
  ; outstanding : Receipt.t list
  }

let stage recovery ~agent_name ~cursor ~live events =
  let open Result.Syntax in
  let previous =
    List.concat_map (fun ((trace_id, keeper_turn_id), rows) ->
      Ledger.attempts ~agent_name ~trace_id ~keeper_turn_id rows) recovery.turns
  in
  let events = previous @ events in
  let advances_counter (r : Spend.resolved) =
    match r.resolution.basis with
    | Conversation_counter _ -> true
    | Per_request | Turn_total | Unavailable -> false
  in
  (* Retain the complete commit when one of its rows moves a counter.
     A partially published batch must not turn a surviving raw observation
     into a new attempt. The next acknowledged start retires the batch. *)
  let* saved =
    if List.is_empty previous && not (List.exists advances_counter live)
    then Ok []
    else
      let* rev = List.fold_left (fun result (event : Ledger.event) ->
        let* saved = result in
        let* row = Receipt.of_json event.payload in
        if String.equal row.agent agent_name then Ok (row :: saved)
        else Error "cost publication belongs to a different Keeper")
        (Ok []) events in
      Ok (List.rev rev)
  in
  let receipts = Usage.publications cursor @ recovery.retry @ saved in
  Ok (Usage.with_publications cursor receipts,
      { agent_name; events; outstanding = recovery.retry })
;;

let publish ~masc_root { agent_name; events; outstanding } =
  let retry = List.fold_left (fun result row ->
    let written = Keeper_hooks_agent_core_cost_events.retry_publication ~masc_root row in
    match result with Ok () -> written | Error _ -> result) (Ok ()) outstanding
  in
  let latest = Ledger.publish ~masc_root ~agent_name events in
  match retry with Ok () -> latest | Error _ -> retry
;;
