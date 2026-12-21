module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope
module Registry = Keeper_runtime_setting_registry

let error_result ?field ?extra code message =
  Error (Env.error_status code, Env.error_json ?field ?extra ~code message)
;;

(* ================================================================ *)
(* 4A. Fleet Candle Ledger (GET /api/v1/candle/ledger)              *)
(* ================================================================ *)

let candle_time_of_float now =
  match Ptime.of_float_s now with
  | Some pt -> Candle_time.of_ptime pt
  | None -> Candle_time.of_ptime Ptime.epoch
;;

let float_of_candle_time ct = Ptime.to_float_s (Candle_time.to_ptime ct)

let half_life_to_json = function
  | Candle_decay.Off ->
    `Assoc [ "mode", `String "off"; "half_life_hours", `Null; "half_life_sec", `Null ]
  | Candle_decay.Hours h ->
    `Assoc
      [ "mode", `String "decay"
      ; "half_life_hours", `Int h
      ; "half_life_sec", `Float (float_of_int (h * 3600))
      ]
;;

let equipment_to_json eq =
  `Assoc
    (List.map
       (fun slot ->
          let item_json =
            match Keeper_portrait_item.in_slot eq slot with
            | Some item -> `String (Keeper_portrait_item.id item)
            | None -> `Null
          in
          Keeper_portrait_item.slot_id slot, item_json)
       Keeper_portrait_item.slots)
;;

let unattributed_reason_label = function
  | Candle_event.No_candidates -> "no_candidates"
  | Candle_event.All_unrelated _ -> "all_unrelated"
  | Candle_event.No_related_keepers _ -> "no_related_keepers"
  | Candle_event.Window_released -> "window_released"
;;

let diagnostic_hint_for_unattributed ~linked_task_count = function
  | Candle_event.No_candidates ->
    if linked_task_count = 0
    then
      "0 tasks linked to this Goal in backlog; link tasks via goal_id to enable payout attribution."
    else
      Printf.sprintf
        "%d linked task(s) exist, but none were completed by an eligible Keeper inside the attribution window."
        linked_task_count
  | Candle_event.All_unrelated _ ->
    "Appraiser judged all candidate tasks unrelated to the Goal's success measure."
  | Candle_event.No_related_keepers _ ->
    "Related tasks had no eligible Keeper assignee."
  | Candle_event.Window_released ->
    "Held candidate window was released by operator while linked-task ambiguity remained."
;;

type goal_snapshot_info =
  { title : string
  ; linked_task_count : int
  }

type candidate_info =
  { fenced : bool
  ; candidate_task_count : int
  ; candidate_keeper_count : int
  }

let candle_ledger_json ?(now = Time_compat.now ()) ?(limit = 100) ?keeper ~base_path () =
  let limit = Server_utils.clamp ~min_v:1 ~max_v:500 limit in
  let cfg = Candle_config.load ~base_path in
  let config_state, disabled_reason, cfg_half_life, pricing_mode =
    match cfg with
    | Candle_config.Off -> "off", None, None, "off"
    | Candle_config.Disabled { reason } -> "disabled", Some reason, None, "disabled"
    | Candle_config.Enabled policy ->
      let pricing =
        match policy.pricing with
        | Candle_config.Fixed -> "fixed"
        | Candle_config.Supply_scaled _ -> "supply_scaled"
      in
      "enabled", None, Some policy.half_life, pricing
  in
  match Candle_ledger.read ~base_path with
  | Error read_err ->
    error_result Env.Store_unavailable (Candle_ledger.read_error_to_string read_err)
  | Ok view ->
    let events = Candle_ledger.events view in
    let ledger_state = if Candle_ledger.is_missing view then "missing" else "present" in
    let at = candle_time_of_float now in
    let balance_res = Candle_balance.of_events ~at events in
    let effective_half_life =
      match balance_res with
      | Ok bal ->
        (match Candle_balance.half_life bal with
         | Some hl -> Some hl
         | None -> cfg_half_life)
      | Error _ -> cfg_half_life
    in
    let policy_json =
      `Assoc
        [ "configuration", `String config_state
        ; "disabled_reason", Json_util.string_opt_to_json disabled_reason
        ; "pricing_mode", `String pricing_mode
        ; ( "half_life"
          , match effective_half_life with
            | Some hl -> half_life_to_json hl
            | None -> half_life_to_json Candle_decay.Off )
        ; ( "half_life_sec"
          , match effective_half_life with
            | Some (Candle_decay.Hours h) -> `Float (float_of_int (h * 3600))
            | Some Candle_decay.Off | None -> `Null )
        ]
    in
    let supply_json, balances_json, balance_error =
      match balance_res with
      | Error err ->
        ( `Assoc
            [ "issued_milli", `String "0"
            ; "burned_milli", `String "0"
            ; "circulating_milli", `String "0"
            ; "total_supply_milli", `String "0"
            ; "active_keepers", `Int 0
            ]
        , []
        , Some (Candle_balance.error_to_string err) )
      | Ok bal ->
        let supply = Candle_balance.supply bal in
        let summary = Candle_balance.supply_summary bal in
        let keepers_seen = Hashtbl.create 32 in
        List.iter
          (fun (k, _, _) -> Hashtbl.replace keepers_seen k ())
          (Candle_balance.decaying_balances bal);
        List.iter
          (fun (ev : Candle_event.t) ->
             match ev.body with
             | Candle_event.Paid p ->
               List.iter
                 (fun (a : Candle_payment.allocation) ->
                    Hashtbl.replace keepers_seen a.keeper ())
                 p.allocations
             | Candle_event.Purchased { keeper = k; _ }
             | Candle_event.Granted { keeper = k; _ }
             | Candle_event.Equipped { keeper = k; _ } ->
               Hashtbl.replace keepers_seen k ()
             | Candle_event.Gifted { from_keeper; to_keeper; _ }
             | Candle_event.Gifted_item { from_keeper; to_keeper; _ } ->
               Hashtbl.replace keepers_seen from_keeper ();
               Hashtbl.replace keepers_seen to_keeper ()
             | Candle_event.Half_life_set _
             | Candle_event.Snapshot _
             | Candle_event.Payout_owed _
             | Candle_event.Candidates _
             | Candle_event.Candidates_fenced _
             | Candle_event.Candidate_window_held _
             | Candle_event.Candidate_window_released _
             | Candle_event.Unattributed _
             | Candle_event.Payout_failed _ -> ())
          events;
        let rows =
          Hashtbl.fold (fun k () acc -> k :: acc) keepers_seen []
          |> List.filter (fun k ->
               match keeper with
               | None -> true
               | Some wanted -> String.equal k wanted)
          |> List.map (fun k ->
               let bal_m = Candle_balance.balance bal ~keeper:k in
               let dec_m = Candle_balance.decayed_milli bal ~keeper:k in
               let last_at =
                 Candle_balance.last_event_at bal ~keeper:k
                 |> Option.map float_of_candle_time
               in
               let owned =
                 Candle_balance.owned bal ~keeper:k
                 |> List.map (fun item -> `String (Keeper_portrait_item.id item))
               in
               let equipped =
                 equipment_to_json (Candle_balance.equipment bal ~keeper:k)
               in
               ( bal_m
               , k
               , `Assoc
                   [ "keeper", `String k
                   ; "balance_milli", `Int bal_m
                   ; "decayed_milli", `String (Z.to_string dec_m)
                   ; "last_event_unix", Json_util.float_opt_to_json last_at
                   ; "owned_items", `List owned
                   ; "equipped", equipped
                   ] ))
          |> List.sort (fun (ba, ka, _) (bb, kb, _) ->
               let c = Int.compare bb ba in
               if c <> 0 then c else String.compare ka kb)
          |> List.map (fun (_, _, j) -> j)
        in
        ( `Assoc
            [ "issued_milli", `String supply.issued_milli
            ; "burned_milli", `String supply.burned_milli
            ; "circulating_milli", `String supply.circulating_milli
            ; "total_supply_milli", `String (Z.to_string summary.total_supply_milli)
            ; "active_keepers", `Int summary.active_keepers
            ]
        , rows
        , None )
    in
    (* Correlate Snapshot, Candidates/Candidates_fenced, Held, Unattributed *)
    let snapshots_tbl : (string * string * string, goal_snapshot_info) Hashtbl.t =
      Hashtbl.create 16
    in
    let candidates_tbl : (string * string * string, candidate_info) Hashtbl.t =
      Hashtbl.create 16
    in
    let unattributed_count = ref 0 in
    let backlog_fenced_count = ref 0 in
    let zero_linked_goals = ref 0 in
    let held_windows_count = ref 0 in
    let diagnostic_items = ref [] in
    List.iter
      (fun (ev : Candle_event.t) ->
         match ev.body with
         | Candle_event.Snapshot s ->
           let linked_task_count = List.length s.linked_task_ids in
           if linked_task_count = 0 then incr zero_linked_goals;
           Hashtbl.replace
             snapshots_tbl
             (s.goal_id, s.request_id, s.verification_run_id)
             { title = s.title; linked_task_count }
         | Candle_event.Candidates c ->
           Hashtbl.replace
             candidates_tbl
             (c.goal_id, c.request_id, c.verification_run_id)
             { fenced = false
             ; candidate_task_count = List.length c.candidate_task_ids
             ; candidate_keeper_count = List.length c.candidate_keepers
             }
         | Candle_event.Candidates_fenced c ->
           incr backlog_fenced_count;
           Hashtbl.replace
             candidates_tbl
             (c.goal_id, c.request_id, c.verification_run_id)
             { fenced = true
             ; candidate_task_count = List.length c.candidate_task_ids
             ; candidate_keeper_count = List.length c.candidate_keepers
             }
         | Candle_event.Candidate_window_held h ->
           incr held_windows_count;
           let key = h.goal_id, h.request_id, h.verification_run_id in
           let title, linked_cnt =
             match Hashtbl.find_opt snapshots_tbl key with
             | Some s -> Some s.title, s.linked_task_count
             | None -> None, List.length h.tasks
           in
           diagnostic_items
           := `Assoc
                [ "goal_id", `String h.goal_id
                ; "title", Json_util.string_opt_to_json title
                ; "kind", `String "candidate_window_held"
                ; "observation", `String "held_for_operator_release"
                ; "linked_task_count", `Int linked_cnt
                ; "at_unix", `Float (float_of_candle_time ev.at)
                ; ( "diagnostic_hint"
                  , `String
                      "Linked task ordering or status was ambiguous; inspect goal candle detail or release hold." )
                ]
              :: !diagnostic_items
         | Candle_event.Unattributed u ->
           incr unattributed_count;
           let key = u.goal_id, u.request_id, u.verification_run_id in
           let title, linked_cnt =
             match Hashtbl.find_opt snapshots_tbl key with
             | Some s -> Some s.title, s.linked_task_count
             | None -> None, 0
           in
           let cand = Hashtbl.find_opt candidates_tbl key in
           let observation =
             match cand with
             | Some { fenced = true; _ } -> "backlog_fenced"
             | Some { fenced = false; _ } -> "candidates_observed"
             | None -> "no_candidates_record"
           in
           let cand_tasks =
             match cand with
             | Some c -> c.candidate_task_count
             | None -> 0
           in
           let cand_keepers =
             match cand with
             | Some c -> c.candidate_keeper_count
             | None -> 0
           in
           let hint =
             diagnostic_hint_for_unattributed ~linked_task_count:linked_cnt u.reason
           in
           diagnostic_items
           := `Assoc
                [ "goal_id", `String u.goal_id
                ; "title", Json_util.string_opt_to_json title
                ; "kind", `String "unattributed"
                ; "reason", `String (unattributed_reason_label u.reason)
                ; "observation", `String observation
                ; "linked_task_count", `Int linked_cnt
                ; "candidate_task_count", `Int cand_tasks
                ; "candidate_keeper_count", `Int cand_keepers
                ; "at_unix", `Float (float_of_candle_time ev.at)
                ; "diagnostic_hint", `String hint
                ]
              :: !diagnostic_items
         | Candle_event.Half_life_set _
         | Candle_event.Payout_owed _
         | Candle_event.Candidate_window_released _
         | Candle_event.Paid _
         | Candle_event.Purchased _
         | Candle_event.Granted _
         | Candle_event.Gifted _
         | Candle_event.Gifted_item _
         | Candle_event.Equipped _
         | Candle_event.Payout_failed _ -> ())
      events;
    let indexed_events =
      events
      |> List.mapi (fun idx ev -> idx + 1, ev)
      |> List.rev
      |> (match keeper with
          | None -> Fun.id
          | Some name -> List.filter (fun (_, event) ->
              match Candle_observe.event_touches event with
              | Every_keeper -> true
              | Keepers names -> List.mem name names))
      |> Server_utils.take limit
      |> List.map (fun (seq, (ev : Candle_event.t)) ->
           let base =
             [ "seq", `Int seq
             ; "at_unix", `Float (float_of_candle_time ev.at)
             ; "at_rfc3339", `String (Candle_time.to_rfc3339 ev.at)
             ; "kind", `String (Candle_event.kind ev.body)
             ]
           in
           let extra =
             match ev.body with
             | Candle_event.Candidates_fenced c ->
               [ "goal_id", `String c.goal_id
               ; "observation", `String "backlog_fenced"
               ; "candidate_task_count", `Int (List.length c.candidate_task_ids)
               ; "candidate_keeper_count", `Int (List.length c.candidate_keepers)
               ]
             | Candle_event.Candidates c ->
               [ "goal_id", `String c.goal_id
               ; "observation", `String "candidates"
               ; "candidate_task_count", `Int (List.length c.candidate_task_ids)
               ; "candidate_keeper_count", `Int (List.length c.candidate_keepers)
               ]
             | Candle_event.Unattributed u ->
               let key = u.goal_id, u.request_id, u.verification_run_id in
               let linked_cnt =
                 match Hashtbl.find_opt snapshots_tbl key with
                 | Some s -> s.linked_task_count
                 | None -> 0
               in
               let obs =
                 match Hashtbl.find_opt candidates_tbl key with
                 | Some { fenced = true; _ } -> "backlog_fenced"
                 | Some { fenced = false; _ } -> "candidates"
                 | None -> "unattributed"
               in
               [ "goal_id", `String u.goal_id
               ; "reason", `String (unattributed_reason_label u.reason)
               ; "observation", `String obs
               ; ( "diagnostic_hint"
                 , `String
                     (diagnostic_hint_for_unattributed
                        ~linked_task_count:linked_cnt
                        u.reason) )
               ]
             | Candle_event.Snapshot s ->
               [ "goal_id", `String s.goal_id
               ; "title", `String s.title
               ; "linked_task_count", `Int (List.length s.linked_task_ids)
               ]
             | Candle_event.Payout_owed p -> [ "goal_id", `String p.goal_id ]
             | Candle_event.Candidate_window_held h ->
               [ "goal_id", `String h.goal_id
               ; "task_count", `Int (List.length h.tasks)
               ]
             | Candle_event.Candidate_window_released r ->
               [ "goal_id", `String r.goal_id ]
             | Candle_event.Paid p ->
               [ "goal_id", `String p.identity.goal_id
               ; "total_milli", `Int p.total_milli
               ; ( "allocations"
                 , `List
                     (List.map
                        (fun (a : Candle_payment.allocation) ->
                           `Assoc
                             [ "keeper", `String a.keeper
                             ; "amount_milli", `Int a.amount_milli
                             ; "weight", `Int a.weight
                             ])
                        p.allocations) )
               ]
             | Candle_event.Purchased p ->
               [ "keeper", `String p.keeper
               ; "item", `String (Keeper_portrait_item.id p.item)
               ; "amount_milli", `Int p.amount_milli
               ; "equipped", `Bool p.equipped
               ]
             | Candle_event.Granted g ->
               [ "keeper", `String g.keeper
               ; "amount_milli", `Int g.amount_milli
               ; "reason", `String g.reason
               ]
             | Candle_event.Gifted g ->
               [ "from_keeper", `String g.from_keeper
               ; "to_keeper", `String g.to_keeper
               ; "amount_milli", `Int g.amount_milli
               ; "reason", `String g.reason
               ]
             | Candle_event.Gifted_item g ->
               [ "from_keeper", `String g.from_keeper
               ; "to_keeper", `String g.to_keeper
               ; "item", `String (Keeper_portrait_item.id g.item)
               ]
             | Candle_event.Equipped e ->
               [ "keeper", `String e.keeper
               ; "slot", `String (Keeper_portrait_item.slot_id e.slot)
               ; ( "choice"
                 , match e.choice with
                   | Candle_event.Default -> `String "default"
                   | Candle_event.Item item -> `String (Keeper_portrait_item.id item) )
               ]
             | Candle_event.Half_life_set hl -> [ "half_life", half_life_to_json hl ]
             | Candle_event.Payout_failed f ->
               [ "goal_id", `String f.goal_id; "due_date", `String f.due_date ]
           in
           `Assoc (base @ extra))
    in
    let data =
      `Assoc
        [ "ledger_state", `String ledger_state
        ; "total_events", `Int (List.length events)
        ; "balance_error", Json_util.string_opt_to_json balance_error
        ; "policy", policy_json
        ; "supply", supply_json
        ; "balances", `List balances_json
        ; ( "diagnostics"
          , `Assoc
              [ "unattributed_count", `Int !unattributed_count
              ; "backlog_fenced_count", `Int !backlog_fenced_count
              ; "zero_linked_tasks_goals", `Int !zero_linked_goals
              ; "held_windows_count", `Int !held_windows_count
              ; "items", `List !diagnostic_items
              ] )
        ; "recent_events", `List indexed_events
        ]
    in
    Ok (Env.ok ~now data)
;;

(* ================================================================ *)
(* 4B. Categorized TOML Schema & Atomic Patch API                   *)
(* ================================================================ *)

type config_target = Config_schema_projection.config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create
  | Target_group of string

type config_category = Config_schema_projection.config_category =
  | Cat_runtime_providers
  | Cat_routing_failover
  | Cat_keepers_autonomy
  | Cat_sandbox_infra
  | Cat_memory_knowledge
  | Cat_economy_connectors
  | Cat_observability_ops

let all_config_categories = Config_schema_projection.all_config_categories
let config_category_to_string = Config_schema_projection.config_category_to_string

type provenance = Config_schema_projection.provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

let provenance_to_string = Config_schema_projection.provenance_to_string

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

let reload_scope_to_string = Config_schema_projection.reload_scope_to_string
let strip_toml_quotes = Config_schema_projection.strip_toml_quotes
let split_dotted_key_segments = Config_schema_projection.split_dotted_key_segments
let split_table_key = Config_schema_projection.split_table_key
let is_secret_key = Config_schema_projection.is_secret_key
let redact_value_secrets = Config_schema_projection.redact_value_secrets
let collect_provider_ids_union = Config_schema_projection.collect_provider_ids_union
let group_file_has_header = Config_schema_projection.group_file_has_header
let classify_runtime_key_reload_scope = Config_schema_projection.classify_runtime_key_reload_scope
let parse_target = Config_schema_projection.parse_target

let assignment_lhs_of_line (line : string) : (string * int) option =
  let len = String.length line in
  let i = ref 0 in
  while !i < len && (line.[!i] = ' ' || line.[!i] = '\t') do
    incr i
  done;
  if !i >= len || line.[!i] = '#' || line.[!i] = '['
  then None
  else (
    let start = !i in
    let in_dq = ref false in
    let in_sq = ref false in
    let escaped = ref false in
    let found_eq = ref None in
    while !i < len && Option.is_none !found_eq do
      let c = line.[!i] in
      if !escaped
      then escaped := false
      else if !in_dq
      then (if c = '\\' then escaped := true else if c = '"' then in_dq := false)
      else if !in_sq
      then (if c = '\'' then in_sq := false)
      else (
        match c with
        | '"' -> in_dq := true
        | '\'' -> in_sq := true
        | '#' -> i := len
        | '=' -> found_eq := Some !i
        | _ -> ());
      incr i
    done;
    match !found_eq with
    | None -> None
    | Some eq_idx ->
      let lhs = String.sub line start (eq_idx - start) |> String.trim in
      if String.equal lhs "" then None else Some (lhs, eq_idx))
;;

let leading_whitespace (line : string) : string =
  let len = String.length line in
  let i = ref 0 in
  while !i < len && (line.[!i] = ' ' || line.[!i] = '\t') do
    incr i
  done;
  String.sub line 0 !i
;;

(* Redact [secret_key = <value>] entries inside TOML inline tables [{ ... }]. *)
let rec redact_inline_table_secrets (line : string) : string =
  if not (String.contains line '{')
  then line
  else (
    let len = String.length line in
    let out = Buffer.create len in
    let skip_value pos =
      let p = ref pos in
      while !p < len && (line.[!p] = ' ' || line.[!p] = '\t') do
        incr p
      done;
      if !p >= len
      then !p
      else (
        match line.[!p] with
        | '"' ->
          incr p;
          let esc = ref false in
          while !p < len && (!esc || line.[!p] <> '"') do
            if !esc then esc := false else if line.[!p] = '\\' then esc := true;
            incr p
          done;
          if !p < len then incr p;
          !p
        | '\'' ->
          incr p;
          while !p < len && line.[!p] <> '\'' do
            incr p
          done;
          if !p < len then incr p;
          !p
        | '[' | '{' ->
          let close = if line.[!p] = '[' then ']' else '}' in
          let open_c = line.[!p] in
          let depth = ref 1 in
          let in_dq = ref false in
          let in_sq = ref false in
          let esc = ref false in
          incr p;
          while !p < len && !depth > 0 do
            let c = line.[!p] in
            if !esc then esc := false
            else if !in_dq then (if c = '\\' then esc := true else if c = '"' then in_dq := false)
            else if !in_sq then (if c = '\'' then in_sq := false)
            else if c = '"' then in_dq := true
            else if c = '\'' then in_sq := true
            else if c = open_c then incr depth
            else if c = close then decr depth;
            incr p
          done;
          !p
        | _ ->
          while !p < len && line.[!p] <> ',' && line.[!p] <> '}' && line.[!p] <> '#' do
            incr p
          done;
          !p)
    in
    let rec scan i depth in_dq in_sq esc =
      if i >= len
      then ()
      else (
        let c = line.[i] in
        if esc
        then (
          Buffer.add_char out c;
          scan (i + 1) depth in_dq in_sq false)
        else if in_dq
        then (
          Buffer.add_char out c;
          scan (i + 1) depth (c <> '"') false (c = '\\'))
        else if in_sq
        then (
          Buffer.add_char out c;
          scan (i + 1) depth false (c <> '\'') false)
        else if c = '#'
        then Buffer.add_substring out line i (len - i)
        else if c = '"' && depth = 0
        then (
          Buffer.add_char out c;
          scan (i + 1) depth true false false)
        else if c = '\'' && depth = 0
        then (
          Buffer.add_char out c;
          scan (i + 1) depth false true false)
        else if c = '{'
        then (
          Buffer.add_char out c;
          scan_inline_entry (i + 1) (depth + 1))
        else if c = '}' && depth > 0
        then (
          Buffer.add_char out c;
          scan (i + 1) (depth - 1) false false false)
        else (
          Buffer.add_char out c;
          scan (i + 1) depth false false false))
    and scan_inline_entry i depth =
      let p = ref i in
      while !p < len && (line.[!p] = ' ' || line.[!p] = '\t') do
        Buffer.add_char out line.[!p];
        incr p
      done;
      if !p >= len
      then ()
      else if line.[!p] = '}'
      then (
        Buffer.add_char out '}';
        scan (!p + 1) (depth - 1) false false false)
      else (
        (* Read key up to '=' or ',' or '}' *)
        let kstart = !p in
        let in_dq = ref false in
        let in_sq = ref false in
        let esc = ref false in
        while
          !p < len
          && (!in_dq || !in_sq || (line.[!p] <> '=' && line.[!p] <> ',' && line.[!p] <> '}'))
        do
          let c = line.[!p] in
          if !esc then esc := false
          else if !in_dq then (if c = '\\' then esc := true else if c = '"' then in_dq := false)
          else if !in_sq then (if c = '\'' then in_sq := false)
          else if c = '"' then in_dq := true
          else if c = '\'' then in_sq := true;
          incr p
        done;
        let key_raw = String.sub line kstart (!p - kstart) in
        Buffer.add_string out key_raw;
        if !p < len && line.[!p] = '='
        then (
          Buffer.add_char out '=';
          let after_eq = !p + 1 in
          if is_secret_key (String.trim key_raw)
          then (
            Buffer.add_string out " \"[REDACTED]\"";
            let next_i = skip_value after_eq in
            if next_i < len && line.[next_i] = ','
            then (
              Buffer.add_char out ',';
              scan_inline_entry (next_i + 1) depth)
            else if next_i < len && line.[next_i] = '}'
            then (
              Buffer.add_char out '}';
              scan (next_i + 1) (depth - 1) false false false)
            else scan next_i depth false false false)
          else (
            (* Non-secret value: recursively scan so nested inline tables are also checked *)
            let v_end = skip_value after_eq in
            let v_slice = String.sub line after_eq (v_end - after_eq) in
            Buffer.add_string out (redact_inline_table_secrets v_slice);
            if v_end < len && line.[v_end] = ','
            then (
              Buffer.add_char out ',';
              scan_inline_entry (v_end + 1) depth)
            else if v_end < len && line.[v_end] = '}'
            then (
              Buffer.add_char out '}';
              scan (v_end + 1) (depth - 1) false false false)
            else scan v_end depth false false false))
        else scan !p depth false false false)
    in
    scan 0 0 false false false;
    Buffer.contents out)
;;

let redact_toml_lines (lines : string list) : string array =
  let structural = Toml_line_editor.structural_lines lines in
  let in_secret_multiline = ref false in
  let redacted =
    List.map2
      (fun line is_struct ->
         if is_struct
         then (
           in_secret_multiline := false;
           match assignment_lhs_of_line line with
           | Some (lhs, eq_idx) when is_secret_key lhs ->
             in_secret_multiline := true;
             String.sub line 0 (eq_idx + 1) ^ " \"[REDACTED]\""
           | Some _ | None ->
             line |> redact_inline_table_secrets |> redact_value_secrets)
         else if !in_secret_multiline
         then leading_whitespace line ^ "\"[REDACTED]\""
         else line |> redact_inline_table_secrets |> redact_value_secrets)
      lines
      structural
  in
  Array.of_list redacted
;;

(* Deterministic LCS-based line-level unified diff with 3-line context and structural secret redaction *)
let compute_unified_diff ~before_label ~after_label ~before ~after =
  let a_lines = fst (Toml_line_editor.split_lines before) in
  let b_lines = fst (Toml_line_editor.split_lines after) in
  let a = Array.of_list a_lines in
  let b = Array.of_list b_lines in
  let a_red = redact_toml_lines a_lines in
  let b_red = redact_toml_lines b_lines in
  let m = Array.length a in
  let n = Array.length b in
  (* Trim common prefix and suffix to keep DP table tiny even on 4000-line runtime.toml *)
  let p = ref 0 in
  while !p < m && !p < n && String.equal a.(!p) b.(!p) do
    incr p
  done;
  let s = ref 0 in
  while
    !s < m - !p
    && !s < n - !p
    && String.equal a.(m - 1 - !s) b.(n - 1 - !s)
  do
    incr s
  done;
  let mm = m - !p - !s in
  let nn = n - !p - !s in
  let mid_ops =
    if mm = 0 && nn = 0
    then []
    else if mm * nn > 400_000
    then
      (* Fallback for huge unrelated rewrites: delete old mid, insert new mid *)
      List.init mm (fun k -> `Del (!p + k))
      @ List.init nn (fun k -> `Add (!p + k))
    else (
      let dp = Array.make_matrix (mm + 1) (nn + 1) 0 in
      for i = mm - 1 downto 0 do
        for j = nn - 1 downto 0 do
          if String.equal a.(!p + i) b.(!p + j)
          then dp.(i).(j) <- dp.(i + 1).(j + 1) + 1
          else dp.(i).(j) <- Int.max dp.(i + 1).(j) dp.(i).(j + 1)
        done
      done;
      let rec backtrack i j acc =
        if i = mm && j = nn
        then List.rev acc
        else if i < mm && j < nn && String.equal a.(!p + i) b.(!p + j)
        then backtrack (i + 1) (j + 1) (`Eq (!p + i) :: acc)
        else if i < mm && (j = nn || dp.(i + 1).(j) >= dp.(i).(j + 1))
        then backtrack (i + 1) j (`Del (!p + i) :: acc)
        else backtrack i (j + 1) (`Add (!p + j) :: acc)
      in
      backtrack 0 0 [])
  in
  let has_changes =
    List.exists
      (function
        | `Add _ | `Del _ -> true
        | `Eq _ -> false)
      mid_ops
  in
  if not has_changes
  then "", []
  else (
    let ctx = 3 in
    let ctx_before_start = Int.max 0 (!p - ctx) in
    let ctx_before =
      List.init (!p - ctx_before_start) (fun k -> `Eq (ctx_before_start + k))
    in
    let ctx_after_len = Int.min ctx !s in
    let ctx_after =
      List.init ctx_after_len (fun k -> `Eq (m - !s + k))
    in
    let hunk_ops = ctx_before @ mid_ops @ ctx_after in
    let old_start = ctx_before_start + 1 in
    let new_start = ctx_before_start + 1 in
    let old_count =
      List.fold_left
        (fun acc op ->
           match op with
           | `Eq _ | `Del _ -> acc + 1
           | `Add _ -> acc)
        0
        hunk_ops
    in
    let new_count =
      List.fold_left
        (fun acc op ->
           match op with
           | `Eq _ | `Add _ -> acc + 1
           | `Del _ -> acc)
        0
        hunk_ops
    in
    let rendered_lines =
      List.map
        (function
          | `Eq idx -> " " ^ a_red.(idx)
          | `Del idx -> "-" ^ a_red.(idx)
          | `Add idx -> "+" ^ b_red.(idx))
        hunk_ops
    in
    let header =
      Printf.sprintf "@@ -%d,%d +%d,%d @@" old_start old_count new_start new_count
    in
    let full_text =
      String.concat
        "\n"
        ([ "--- " ^ before_label; "+++ " ^ after_label; header ] @ rendered_lines)
    in
    let hunk_json =
      `Assoc
        [ "old_start", `Int old_start
        ; "old_count", `Int old_count
        ; "new_start", `Int new_start
        ; "new_count", `Int new_count
        ; "header", `String header
        ; "lines", `List (List.map (fun l -> `String l) rendered_lines)
        ]
    in
    full_text, [ hunk_json ])
;;


let projection_error_result = function
  | Config_schema_projection.Refused msg -> error_result Env.Unauthorized msg
  | Config_schema_projection.Not_found msg -> error_result Env.Not_found msg
  | Config_schema_projection.Validation_failed msg -> error_result Env.Validation_failed msg
  | Config_schema_projection.Store_unavailable msg -> error_result Env.Store_unavailable msg
;;

let config_schema_json ?(now = Time_compat.now ()) ~base_path ~target () =
  match Config_schema_projection.read ~base_path ~target () with
  | Ok data -> Ok (Env.ok ~now (Config_schema_projection.schema_data_to_json data))
  | Error error -> projection_error_result error
;;

(* Patch parsing and application *)
type patch_value =
  | Val_string of string
  | Val_int of int
  | Val_float of float
  | Val_bool of bool
  | Val_string_list of string list

type patch_op =
  | Op_set of
      { table : string
      ; key : string
      ; value : patch_value
      }
  | Op_remove of
      { table : string
      ; key : string
      }

let parse_patch_value ~op_kind json =
  match op_kind, json with
  | ("set_scalar" | "set_string"), `String s -> Ok (Val_string s)
  | ("set_scalar" | "set_string"), _ -> Error "expected a string value"
  | "set_int", `Int i -> Ok (Val_int i)
  | "set_int", _ -> Error "expected an integer value"
  | "set_float", `Float f ->
    if Float.is_finite f then Ok (Val_float f) else Error "float must be finite"
  | "set_float", `Int i -> Ok (Val_float (float_of_int i))
  | "set_float", _ -> Error "expected a numeric value"
  | "set_bool", `Bool b -> Ok (Val_bool b)
  | "set_bool", _ -> Error "expected a boolean value"
  | "set_string_array", `List items ->
    let rec loop acc = function
      | [] -> Ok (Val_string_list (List.rev acc))
      | `String s :: rest -> loop (s :: acc) rest
      | _ :: _ -> Error "string array elements must be strings"
    in
    loop [] items
  | "set_string_array", _ -> Error "expected a JSON array of strings"
  | "set", `String s -> Ok (Val_string s)
  | "set", `Int i -> Ok (Val_int i)
  | "set", `Float f ->
    if Float.is_finite f then Ok (Val_float f) else Error "float must be finite"
  | "set", `Bool b -> Ok (Val_bool b)
  | "set", `List items ->
    let rec loop acc = function
      | [] -> Ok (Val_string_list (List.rev acc))
      | `String s :: rest -> loop (s :: acc) rest
      | _ :: _ -> Error "array elements must be strings"
    in
    loop [] items
  | "set", _ -> Error "unsupported JSON value type for set"
  | other, _ -> Error (Printf.sprintf "unknown op %S" other)
;;

let is_valid_toml_bare_segment (s : string) : bool =
  let len = String.length s in
  if len = 0
  then false
  else (
    let ok = ref true in
    for i = 0 to len - 1 do
      match s.[i] with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> ()
      | _ -> ok := false
    done;
    !ok)
;;

let is_valid_toml_quoted_segment (s : string) : bool =
  let len = String.length s in
  if len < 3
  then false
  else (
    let q = s.[0] in
    if (q <> '"' && q <> '\'') || s.[len - 1] <> q
    then false
    else (
      let inner = String.sub s 1 (len - 2) in
      let ok = ref (String.length inner > 0) in
      let escaped = ref false in
      for i = 0 to String.length inner - 1 do
        let c = inner.[i] in
        if !escaped
        then escaped := false
        else if q = '"' && c = '\\'
        then escaped := true
        else if c = q || Char.code c < 0x20 || Char.code c = 0x7f
        then ok := false
      done;
      !ok && not !escaped))
;;

let is_valid_toml_table_segment (s : string) : bool =
  is_valid_toml_bare_segment s || is_valid_toml_quoted_segment s
;;

let is_valid_table_path (table : string) : bool =
  if String.equal table ""
  then true
  else (
    let segs = split_dotted_key_segments table in
    segs <> []
    && List.for_all is_valid_toml_table_segment segs
    &&
    match Otoml.Parser.from_string_result ("[" ^ table ^ "]") with
    | Ok _ -> true
    | Error _ -> false)
;;

let parse_patch_op idx = function
  | `Assoc fields ->
    let field_s name =
      match List.assoc_opt name fields with
      | Some (`String s) -> Some (String.trim s)
      | _ -> None
    in
    let op_kind =
      match field_s "op" with
      | Some s -> s
      | None -> "set"
    in
    let table_opt = field_s "table" in
    let key_opt = field_s "key" in
    let full_key_opt = field_s "full_key" in
    let table, key =
      match table_opt, key_opt, full_key_opt with
      | Some t, Some k, _ when not (String.equal k "") -> t, k
      | None, None, Some fk when not (String.equal fk "") -> split_table_key fk
      | None, Some k, _ when String.contains k '.' -> split_table_key k
      | Some t, Some k, _ -> t, k
      | None, Some k, _ -> "", k
      | _ -> "", ""
    in
    if String.equal key ""
    then Error (Printf.sprintf "changes[%d]" idx, "key is required")
    else if not (is_valid_table_path table)
    then
      Error
        ( Printf.sprintf "changes[%d].table" idx
        , Printf.sprintf
            "invalid TOML table path %S; expected dot-separated bare [A-Za-z0-9_-] or quoted TOML segments"
            table )
    else if not (is_valid_toml_bare_segment key)
    then
      Error
        ( Printf.sprintf "changes[%d].key" idx
        , Printf.sprintf
            "invalid TOML key %S; only [A-Za-z0-9_-] characters are allowed"
            key )
    else (
      match op_kind with
      | "remove" | "remove_key" -> Ok (Op_remove { table; key })
      | _ ->
        (match List.assoc_opt "value" fields with
         | None -> Error (Printf.sprintf "changes[%d].value" idx, "value is required")
         | Some `Null -> Ok (Op_remove { table; key })
         | Some vjson ->
           (match parse_patch_value ~op_kind vjson with
            | Ok value -> Ok (Op_set { table; key; value })
            | Error msg -> Error (Printf.sprintf "changes[%d].value" idx, msg))))
  | _ -> Error (Printf.sprintf "changes[%d]" idx, "each change must be a JSON object")
;;

let parse_target_json fields =
  match List.assoc_opt "target" fields with
  | Some (`String raw) ->
    (match parse_target ~target:(Some raw) ~keeper:None with
     | Ok Target_keeper_create ->
       (match List.assoc_opt "keeper_name" fields with
        | Some (`String name) when Keeper_config.validate_name (String.trim name) ->
          Ok (Target_keeper_create, Some (String.trim name))
        | _ ->
          Error
            ( "keeper_name"
            , "valid keeper_name is required when target is keeper_create" ))
     | Ok ((Target_runtime | Target_keeper _ | Target_group _) as t) -> Ok (t, None)
     | Error err -> Error err)
  | Some (`Assoc tfields) ->
    (match List.assoc_opt "kind" tfields with
     | Some (`String "runtime_toml") | Some (`String "runtime") -> Ok (Target_runtime, None)
     | Some (`String "keeper_toml") | Some (`String "keeper") ->
       (match List.assoc_opt "keeper" tfields with
        | Some (`String k) when Keeper_config.validate_name (String.trim k) ->
          Ok (Target_keeper (String.trim k), None)
        | _ -> Error ("target.keeper", "valid keeper name is required"))
     | Some (`String "keeper_create") ->
       (match List.assoc_opt "keeper" tfields with
        | Some (`String k) when Keeper_config.validate_name (String.trim k) ->
          Ok (Target_keeper_create, Some (String.trim k))
        | _ -> Error ("target.keeper", "valid keeper name is required"))
     | _ -> Error ("target.kind", "unknown target kind"))
  | _ -> Error ("target", "target is required")
;;

let apply_patch_op ~target text op =
  let closed = Result.map_error Toml_line_editor.refusal_message in
  let edit_string ~table ~key ~value =
    match target with
    | Target_runtime | Target_group _ ->
      closed (Toml_line_editor.edit_table_scalar text ~path:table ~key ~value)
    | Target_keeper _ | Target_keeper_create ->
      (match Toml_line_editor.key_path_of_line (table ^ " = true") with
       | None -> Error (Printf.sprintf "invalid TOML table path %S" table)
       | Some path ->
         Toml_line_editor.edit_nested_scalar text ~path ~key
           ~value:(Option.map (fun s -> Toml_line_editor.String s) value)
         |> Result.map_error Toml_line_editor.nested_edit_error_message)
  in
  (* A group file without its [[group]] header cannot be edited by the editors
     below. It is refused before any op is applied, so no op of the request
     runs and the file is left as it is. *)
  match target with
  | Target_group _ when not (group_file_has_header text) ->
    Error
      "the group file is written without a [group] header, so it cannot be edited here; rewrite it with a [group] header"
  | Target_runtime | Target_keeper _ | Target_keeper_create | Target_group _ ->
  match op with
  | Op_remove { table; key } ->
    if String.equal table ""
    then Error "removing a root-level key is not supported; specify table"
    else edit_string ~table ~key ~value:None
  | Op_set { table; key; value } ->
    if String.equal table ""
    then (
      match value with
      | Val_bool b -> closed (Toml_line_editor.edit_root_bool text ~key ~value:b)
      | Val_string _ | Val_int _ | Val_float _ | Val_string_list _ ->
        Error "table is required for non-boolean root keys")
    else (
      match value with
      | Val_string s ->
        edit_string ~table ~key ~value:(Some s)
      | Val_int i -> closed (Toml_line_editor.edit_table_int text ~path:table ~key ~value:i)
      | Val_float f -> closed (Toml_line_editor.edit_table_float text ~path:table ~key ~value:f)
      | Val_bool b -> closed (Toml_line_editor.edit_table_bool text ~path:table ~key ~value:b)
      | Val_string_list xs ->
        closed (Toml_line_editor.edit_table_multiline_array text ~path:table ~key ~values:xs))
;;

let reload_scope_for_ops ?known_provider_ids ~target ops =
  List.fold_left
    (fun acc op ->
       let table, key =
         match op with
         | Op_set { table; key; _ } | Op_remove { table; key } -> table, key
       in
       let full_key = if String.equal table "" then key else table ^ "." ^ key in
       let step =
         match target with
         | Target_runtime ->
           (match Registry.find_by_toml_key full_key with
            | Some (_ : Registry.setting) -> Restart_required
            | None ->
              classify_runtime_key_reload_scope ?known_provider_ids full_key)
         | Target_group _ ->
           (* A group file is read again when a member's next system prompt is built. *)
           Next_turn
         | Target_keeper _ | Target_keeper_create ->
           (match key with
            | "voice_always_allow" -> Hot_reload
            | "name" -> Restart_required
            | _ -> Next_turn)
       in
       Shared_types.Config_reload_scope.combine acc step)
    Hot_reload
    ops
;;

(* Whether a patch writes [keeper.group]. A create writes the whole file. A
   patch on an existing Keeper writes it only when it carries a [keeper.group]
   op; a group the patch leaves in place was not stored by this call, and the
   Patchbay view reports it when it names no group file. The writer resolves
   [table] with [Toml_line_editor.key_path_of_line], which reads a quoted
   segment ("keeper", 'keeper') as the table the bare spelling names, so the
   predicate resolves it the same way. *)
let patch_stores_group ~target file_ops =
  match target with
  | Target_runtime | Target_group _ -> false
  | Target_keeper_create -> true
  | Target_keeper _ ->
      List.exists
        (function
          | Op_set { table; key = "group"; _ } ->
              Toml_line_editor.key_path_of_line (table ^ " = true") = Some [ "keeper" ]
          | Op_set _ | Op_remove _ -> false)
        file_ops
;;

(* RFC keeper-group D6: the patched text has to be a group file the one reader
   accepts, and its goals have to exist, exactly as a group saved through
   GraphQL is checked. A refusal here leaves the file as it was. *)
let exact_op_segments = function
  | Op_set { table; key; _ } | Op_remove { table; key } ->
    let full_key = if String.equal table "" then key else table ^ "." ^ key in
    split_dotted_key_segments full_key
    |> List.map strip_toml_quotes
;;

let ops_touch_runtime_key ~ops target_segs =
  List.exists (fun op -> exact_op_segments op = target_segs) ops
;;

(* RFC a-production-template-brings-qualified-desks-and-typed-checks D2: the
   services are checked only when this patch writes [[requires].identity], so a
   service a later release stops shipping does not block an edit of the name.
   Goals are checked on every write, as before. *)
let validate_patched_group ~config ~id ~ops ~after_text =
  match Patchbay_first_class.validate_slug id with
  | Error reason -> Error ("invalid group id: " ^ reason)
  | Ok gid -> (
      match Keeper_group_config.parse_toml ~id:gid after_text with
      | Error err ->
        Error
          (Printf.sprintf
             "group config parse failed: %s"
             (Keeper_group_config.read_error_to_string err))
      | Ok group -> (
          match Graphql_patchbay.check_group_goals ~config group.goals with
          | Graphql_patchbay.Group_goals_exist -> (
              if not (ops_touch_runtime_key ~ops [ "requires"; "identity" ])
              then Ok []
              else
                match
                  Graphql_patchbay.unknown_group_identities
                    group.required_identities
                with
                | [] -> Ok []
                | _ :: _ as unknown ->
                    Error (Graphql_patchbay.unknown_group_identities_message unknown))
          | Graphql_patchbay.Group_goals_missing missing ->
            Error
              (Printf.sprintf
                 "[group].goals names goal ids that do not exist: %s"
                 (String.concat ", " missing))
          | Graphql_patchbay.Group_goals_unverifiable err ->
            Error
              (Printf.sprintf
                 "cannot verify [group].goals: %s"
                 (Goal_store.unavailable_to_string err))))
;;

let validate_connector_runtime_ops ~ops toml =
  let open Result.Syntax in
  let slack_table = Runtime_toml_namespace.(key Slack) in
  let discord_table = Runtime_toml_namespace.(key Discord) in
  let telegram_table = Runtime_toml_namespace.(key Telegram) in
  let imessage_table = Runtime_toml_namespace.(key Imessage) in
  let validate_bool_key ~table ~key =
    if not (ops_touch_runtime_key ~ops [ table; key ])
    then Ok ()
    else (
      match Field_resolution.resolve_bool toml [ table; key ] with
      | Field_resolution.Missing | Field_resolution.Present _ -> Ok ()
      | Field_resolution.Type_mismatch { expected; message; _ } ->
        Error (Printf.sprintf "%s.%s expected %s: %s" table key expected message))
  in
  let* () = validate_bool_key ~table:slack_table ~key:"enabled" in
  let* () = validate_bool_key ~table:discord_table ~key:"enabled" in
  let* () = validate_bool_key ~table:telegram_table ~key:"enabled" in
  let* () = validate_bool_key ~table:imessage_table ~key:"enabled" in
  let* () =
    if not (ops_touch_runtime_key ~ops [ "slack"; "trigger_policy" ])
    then Ok ()
    else (
      match Field_resolution.resolve_string toml [ slack_table; "trigger_policy" ] with
      | Field_resolution.Missing -> Ok ()
      | Field_resolution.Type_mismatch { expected; message; _ } ->
        Error (Printf.sprintf "slack.trigger_policy expected %s: %s" expected message)
      | Field_resolution.Present raw ->
        let trimmed = String.trim raw in
        if String.equal trimmed ""
        then Ok ()
        else (
          match Slack_gateway_state.parse_trigger_policy trimmed with
          | Ok _ -> Ok ()
          | Error detail -> Error ("invalid slack.trigger_policy: " ^ detail)))
  in
  let* () =
    if not (ops_touch_runtime_key ~ops [ "discord"; "trigger_policy" ])
    then Ok ()
    else (
      match Field_resolution.resolve_string toml [ discord_table; "trigger_policy" ] with
      | Field_resolution.Missing -> Ok ()
      | Field_resolution.Type_mismatch { expected; message; _ } ->
        Error (Printf.sprintf "discord.trigger_policy expected %s: %s" expected message)
      | Field_resolution.Present raw ->
        let trimmed = String.trim raw in
        if String.equal trimmed ""
        then Ok ()
        else (
          match Discord_gateway_state.parse_trigger_policy trimmed with
          | Ok _ -> Ok ()
          | Error detail -> Error ("invalid discord.trigger_policy: " ^ detail)))
  in
  let touched_any_imessage_config =
    ops_touch_runtime_key ~ops [ "imessage"; "reply_mode" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "poll_interval_sec" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "chat_db_path" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "self_chat_guid" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "cursor_path" ]
  in
  (* A value that is not a boolean still runs the config check below; the
     key's own type check reports it. *)
  let enabling_imessage =
    ops_touch_runtime_key ~ops [ imessage_table; "enabled" ]
    &&
    match
      Server_connector_credentials.resolve_enabled_flag
        ~path:Config_dir_resolver.runtime_toml_filename
        ~namespace:Runtime_toml_namespace.Imessage (Some toml)
    with
    | Ok enabled -> enabled
    | Error _ -> true
  in
  if not (touched_any_imessage_config || enabling_imessage)
  then Ok ()
  else
    Server_connector_credentials.parse_imessage_runtime_config toml
    |> Result.map ignore
;;

let sync_runtime_connector_hot_reload ~base_path ~actor ~ops ~commit_order committed_text =
  let touched_slack_enabled = ops_touch_runtime_key ~ops [ "slack"; "enabled" ] in
  let touched_slack_policy = ops_touch_runtime_key ~ops [ "slack"; "trigger_policy" ] in
  let touched_discord_enabled = ops_touch_runtime_key ~ops [ "discord"; "enabled" ] in
  let touched_discord_policy = ops_touch_runtime_key ~ops [ "discord"; "trigger_policy" ] in
  let touched_telegram_enabled = ops_touch_runtime_key ~ops [ "telegram"; "enabled" ] in
  let touched_imessage_enabled = ops_touch_runtime_key ~ops [ "imessage"; "enabled" ] in
  let touched_imessage_config =
    ops_touch_runtime_key ~ops [ "imessage"; "reply_mode" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "poll_interval_sec" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "chat_db_path" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "self_chat_guid" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "cursor_path" ]
  in
  if
    not
      (touched_slack_enabled
       || touched_slack_policy
       || touched_discord_enabled
       || touched_discord_policy
       || touched_telegram_enabled
       || touched_imessage_enabled
       || touched_imessage_config)
  then Ok ()
  else (
    match Otoml.Parser.from_string_result committed_text with
    | Error detail ->
      Error ("committed runtime.toml could not be reparsed for live sync: " ^ detail)
    | Ok toml ->
      let actor =
        let trimmed = String.trim actor in
        if String.equal trimmed "" then "operator" else trimmed
      in
      let slack_table = Runtime_toml_namespace.(key Slack) in
      let discord_table = Runtime_toml_namespace.(key Discord) in
      let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
      (* The same reading as boot: a key the file leaves out takes this build's
         config/runtime.toml value. A value that is not a boolean keeps the
         connector off. *)
      let resolve_enabled namespace =
        match
          Server_connector_credentials.resolve_enabled_flag ~path:runtime_path ~namespace
            (Some toml)
        with
        | Ok enabled -> enabled
        | Error _ -> false
      in
      if touched_slack_policy
      then (
        let policy =
          match Field_resolution.resolve_string toml [ slack_table; "trigger_policy" ] with
          | Field_resolution.Present raw ->
            let trimmed = String.trim raw in
            if String.equal trimmed ""
            then Some (Server_slack_in_process_gateway.default_trigger_policy ())
            else (
              match Slack_gateway_state.parse_trigger_policy trimmed with
              | Ok parsed -> Some parsed
              | Error _ -> None)
          | Field_resolution.Missing ->
            Some (Server_slack_in_process_gateway.default_trigger_policy ())
          | Field_resolution.Type_mismatch _ -> None
        in
        Option.iter
          (fun parsed ->
             Server_slack_in_process_gateway.apply_trigger_policy
               ~commit_order ~clear_override_for_base_path:base_path ~actor parsed)
          policy);
      if touched_discord_policy
      then (
        let policy =
          match Field_resolution.resolve_string toml [ discord_table; "trigger_policy" ] with
          | Field_resolution.Present raw ->
            let trimmed = String.trim raw in
            if String.equal trimmed ""
            then Some (Server_discord_in_process_gateway.default_trigger_policy ())
            else (
              match Discord_gateway_state.parse_trigger_policy trimmed with
              | Ok parsed -> Some parsed
              | Error _ -> None)
          | Field_resolution.Missing ->
            Some (Server_discord_in_process_gateway.default_trigger_policy ())
          | Field_resolution.Type_mismatch _ -> None
        in
        Option.iter
          (fun parsed ->
             Server_discord_in_process_gateway.apply_trigger_policy
               ~commit_order ~clear_override_for_base_path:base_path ~actor parsed)
          policy);
      let errors = ref [] in
      let record = function
        | Ok () -> ()
        | Error detail -> errors := detail :: !errors
      in
      if touched_slack_enabled
      then
        record
          (Server_slack_in_process_gateway.set_enabled
             ~commit_order ~enabled:(resolve_enabled Runtime_toml_namespace.Slack) ());
      if touched_discord_enabled
      then
        record
          (Server_discord_in_process_gateway.set_enabled
             ~commit_order ~enabled:(resolve_enabled Runtime_toml_namespace.Discord) ());
      if touched_telegram_enabled
      then
        record
          (Server_telegram_in_process_gateway.set_enabled
             ~commit_order ~enabled:(resolve_enabled Runtime_toml_namespace.Telegram) ());
      if touched_imessage_enabled || touched_imessage_config
      then (
        if touched_imessage_enabled
        then (
          let enabled = resolve_enabled Runtime_toml_namespace.Imessage in
          if enabled
          then (
            if touched_imessage_config
            then (
              match Server_connector_credentials.parse_imessage_runtime_config toml with
              | Error detail -> record (Error detail)
              | Ok runtime_config ->
                record
                  (Server_imessage_in_process_gateway.reload_config
                     ~commit_order ~base_path ~runtime_config ()));
            record
              (Server_imessage_in_process_gateway.set_enabled
                 ~commit_order ~base_path ~enabled:true ()))
          else (
            record
              (Server_imessage_in_process_gateway.set_enabled
                 ~commit_order ~base_path ~enabled:false ());
            if touched_imessage_config
            then (
              match Server_connector_credentials.parse_imessage_runtime_config toml with
              | Error detail -> record (Error detail)
              | Ok runtime_config ->
                record
                  (Server_imessage_in_process_gateway.reload_config
                     ~commit_order ~base_path ~runtime_config ()))))
        else if touched_imessage_config
        then (
          match Server_connector_credentials.parse_imessage_runtime_config toml with
          | Error detail -> record (Error detail)
          | Ok runtime_config ->
            record
              (Server_imessage_in_process_gateway.reload_config
                 ~commit_order ~base_path ~runtime_config ())));
      match List.rev !errors with
      | [] -> Ok ()
      | errs -> Error (String.concat "; " errs))
;;

(* A Keeper made here starts on its first boot: a create is refused for any
   sandbox fact boot refuses it for, in boot's words
   ([Keeper_meta_contract.sandbox_profile_admission]). An edit of an existing
   Keeper still saves a profile staged over several patches; boot and keeper
   up judge it later. *)
let create_boot_sandbox_error ~target ~keeper_name defaults =
  match target with
  | Target_runtime | Target_keeper _ | Target_group _ -> None
  | Target_keeper_create ->
    (match Keeper_meta_contract.sandbox_profile_admission ~keeper_name defaults with
     | Ok (_ : Keeper_types_profile.sandbox_profile) -> None
     | Error reason -> Some reason)
;;

let validate_patched_toml ~target ~expected_keeper_name ~after_text ~target_path
    ~config ~config_root ~stores_group ~ops =
  (* Step 1: Parse TOML 1.0 syntax strictly with Otoml *)
  match Otoml.Parser.from_string after_text with
  | exception Otoml.Parse_error (_, msg) ->
    Error ("patched TOML failed to parse: " ^ msg)
  | toml ->
    (match target with
     | Target_group id -> validate_patched_group ~config ~id ~ops ~after_text
     | Target_runtime ->
       (match Keeper_runtime_config.validate_source_text after_text with
        | Error msg -> Error ("runtime config validation failed: " ^ msg)
        | Ok report ->
          if not (Keeper_runtime_config.validation_report_is_valid report)
          then (
            let first_err =
              match
                List.find_opt
                  (fun (issue : Keeper_runtime_config.validation_issue) ->
                     issue.severity = Keeper_runtime_config.Error)
                  report.issues
              with
              | Some i -> Printf.sprintf "%s: %s" i.key i.detail
              | None -> "runtime setting validation failed"
            in
            Error first_err)
          else (
            match validate_connector_runtime_ops ~ops toml with
            | Error msg -> Error msg
            | Ok () ->
              (match
                 Runtime.validate_config_text ~runtime_config_path:target_path after_text
               with
               | Ok () -> Ok []
               | Error msg -> Error ("runtime validation failed: " ^ msg))))
     | Target_keeper _ | Target_keeper_create ->
       (match Keeper_toml_loader.parse_toml after_text with
        | Error msg -> Error ("keeper TOML parse failed: " ^ msg)
        | Ok doc ->
          let unknown = Keeper_types_profile.detect_unknown_keeper_toml_keys doc in
          if unknown <> []
          then
            Error
              ("unknown keeper TOML keys: " ^ String.concat ", " unknown)
          else (
            (* Verify keeper.name matches target filename and passes validate_name *)
            let name_check =
              match List.assoc_opt "keeper.name" doc, expected_keeper_name with
              | Some (Keeper_toml_loader.Toml_string actual_name), Some expected ->
                let trimmed = String.trim actual_name in
                if not (Keeper_config.validate_name trimmed)
                then Error (Printf.sprintf "invalid keeper.name %S" actual_name)
                else if not (String.equal trimmed expected)
                then
                  Error
                    (Printf.sprintf
                       "keeper.name %S must match target keeper %S"
                       trimmed
                       expected)
                else Ok trimmed
              | Some (Keeper_toml_loader.Toml_string actual_name), None ->
                let trimmed = String.trim actual_name in
                if Keeper_config.validate_name trimmed
                then Ok trimmed
                else Error (Printf.sprintf "invalid keeper.name %S" actual_name)
              | ( Some
                    ( Keeper_toml_loader.Toml_int _
                    | Keeper_toml_loader.Toml_float _
                    | Keeper_toml_loader.Toml_bool _
                    | Keeper_toml_loader.Toml_string_array _
                    | Keeper_toml_loader.Toml_array _
                    | Keeper_toml_loader.Toml_table _
                    | Keeper_toml_loader.Toml_inline_table _
                    | Keeper_toml_loader.Toml_table_array _
                    | Keeper_toml_loader.Toml_offset_datetime _
                    | Keeper_toml_loader.Toml_local_datetime _
                    | Keeper_toml_loader.Toml_local_date _
                    | Keeper_toml_loader.Toml_local_time _ )
                , _ ) -> Error "keeper.name must be a string"
              | None, Some expected ->
                Error
                  (Printf.sprintf
                     "keeper.name is required and must equal %S"
                     expected)
              | None, None -> Error "keeper.name is required"
            in
            match name_check with
            | Error msg -> Error msg
            | Ok keeper_name ->
              (match Keeper_types_profile.profile_defaults_of_toml doc with
               | Error msg -> Error ("keeper profile validation failed: " ^ msg)
               | Ok defaults ->
                 match create_boot_sandbox_error ~target ~keeper_name defaults with
                 | Some msg -> Error msg
                 | None ->
                 (* A [keeper.group] this patch stores has to name a group
                    file that exists and reads, like one stored by any other
                    Keeper write. *)
                 let group_check =
                   if not stores_group then
                     Ok ()
                   else
                     match defaults.group with
                     | None -> Ok ()
                     | Some group -> (
                         match
                           Keeper_group_config.resolve_stored_group ~config_root group
                         with
                         | Ok _ -> Ok ()
                         | Error error ->
                             Error
                               ( "keeper.group: "
                               ^ Keeper_group_config.stored_group_error_to_string
                                   error ))
                 in
                 (match group_check with
                  | Error _ as error -> error
                  | Ok () ->
                    let unknown_deny =
                      Keeper_types_profile.unknown_deny_tools defaults.tool_deny
                    in
                    if unknown_deny <> []
                    then
                      Error
                        ("unknown keeper.tools.deny tools: "
                         ^ String.concat ", " unknown_deny)
                    else Ok [])))))
;;

let max_retained_config_snapshots = 32

let is_config_snapshot_filename name =
  String.starts_with ~prefix:"snap-" name
  && String.ends_with ~suffix:".toml" name
;;

let prune_config_snapshots ~snaps_dir ~keep =
  let keep = max 0 keep in
  match Sys.readdir snaps_dir with
  | exception Sys_error _ -> 0
  | exception Unix.Unix_error _ -> 0
  | entries ->
    let candidates =
      Array.fold_left
        (fun acc name ->
           if not (is_config_snapshot_filename name)
           then acc
           else (
             let path = Filename.concat snaps_dir name in
             match Unix.lstat path with
             | exception Unix.Unix_error _ -> acc
             | st ->
               (match st.Unix.st_kind with
                | Unix.S_REG -> (st.Unix.st_mtime, name, path) :: acc
                | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK
                | Unix.S_FIFO | Unix.S_SOCK ->
                  acc)))
        []
        entries
    in
    let sorted =
      List.sort
        (fun (mtime_a, name_a, _) (mtime_b, name_b, _) ->
           match Float.compare mtime_b mtime_a with
           | 0 -> String.compare name_b name_a
           | cmp -> cmp)
        candidates
    in
    let to_remove = List.drop keep sorted in
    List.fold_left
      (fun removed (_, _, path) ->
         match Unix.unlink path with
         | () -> removed + 1
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> removed
         | exception Unix.Unix_error (code, fn, arg) ->
           Log.Dashboard.warn
             "config patch: failed to prune old snapshot %S (%s(%s): %s)"
             path
             fn
             arg
             (Unix.error_message code);
           removed)
      0
      to_remove
;;

let snapshots_dir_for_base_path ~base_path =
  let res = Config_dir_resolver.resolve_for_base_path ~base_path in
  Filename.concat res.config_root.path "snapshots"
;;

let config_patch_json ?(now = Time_compat.now ()) ~config ~actor ~caller ~body_str () =
  let base_path = config.Workspace.base_path in
  match Yojson.Safe.from_string body_str with
  | exception Yojson.Json_error msg ->
    error_result Env.Invalid_param ("invalid JSON: " ^ msg)
  | `Assoc fields ->
    let parsed =
      let open Result.Syntax in
      let* target, create_name_opt = parse_target_json fields in
      let* expected_sha256 =
        match List.assoc_opt "expected_sha256" fields with
        | None | Some `Null -> Ok None
        | Some (`String s) ->
          let trimmed = String.lowercase_ascii (String.trim s) in
          if String_util.is_lowercase_sha256_hex trimmed
          then Ok (Some trimmed)
          else Error ("expected_sha256", "expected_sha256 must be 64 lowercase hex characters")
        | Some _ -> Error ("expected_sha256", "expected_sha256 must be a string")
      in
      let* dry_run =
        match List.assoc_opt "dry_run" fields with
        | None -> Ok true
        | Some (`Bool b) -> Ok b
        | Some _ -> Error ("dry_run", "dry_run must be a boolean")
      in
      let* raw_ops =
        match List.assoc_opt "changes" fields, List.assoc_opt "ops" fields with
        | Some (`List xs), None | None, Some (`List xs) -> Ok xs
        | Some _, Some _ -> Error ("changes", "provide either changes or ops, not both")
        | None, None -> Error ("changes", "changes array is required")
        | Some _, None | None, Some _ -> Error ("changes", "changes must be a JSON array")
      in
      let* () =
        if raw_ops = [] && target <> Target_keeper_create
        then Error ("changes", "changes must not be empty")
        else Ok ()
      in
      let* ops =
        let rec loop idx acc = function
          | [] -> Ok (List.rev acc)
          | item :: rest ->
            let* op = parse_patch_op idx item in
            loop (idx + 1) (op :: acc) rest
        in
        loop 0 [] raw_ops
      in
      let* () =
        match target with
        | Target_keeper _ ->
          let mutates_name =
            List.exists
              (function
                | Op_set { table = "keeper"; key = "name"; _ }
                | Op_remove { table = "keeper"; key = "name" } -> true
                | Op_set _ | Op_remove _ -> false)
              ops
          in
          if mutates_name
          then Error ("changes", "keeper.name is immutable for existing keepers")
          else Ok ()
        | Target_runtime | Target_keeper_create | Target_group _ -> Ok ()
      in
      Ok (target, create_name_opt, expected_sha256, dry_run, ops)
    in
    (* A preview answers with the lines around the change, so a definition
       this editor does not open is refused before the file is read. *)
    let opened =
      match parsed with
      | Error (field, msg) -> error_result ~field Env.Validation_failed msg
      | Ok ((target, _, _, _, _) as request) ->
        (match Config_schema_projection.open_target target with
         | Ok () -> Ok request
         | Error error -> projection_error_result error)
    in
    (match opened with
     | Error refusal -> Error refusal
     | Ok (target, create_name_opt, expected_sha256, dry_run, ops) ->
       let create_name = Option.value ~default:"new-keeper" create_name_opt in
       let target_path, target_label, expected_keeper_name =
         match target with
         | Target_runtime ->
           Config_dir_resolver.runtime_toml_path_for_base_path ~base_path, "runtime.toml", None
         | Target_keeper name ->
           ( Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
           , Printf.sprintf "keepers/%s.toml" name
           , Some name )
         | Target_keeper_create ->
           let name = create_name in
           ( Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
           , Printf.sprintf "keepers/%s.toml" name
           , Some name )
        | Target_group id ->
          let config_root =
            Config_dir_resolver.config_root_path_for_base_path ~base_path
          in
          ( Filename.concat (Keeper_group_config.groups_dir ~config_root) (id ^ ".toml")
          , Printf.sprintf "groups/%s.toml" id
          , None )
       in
       (* A Keeper made here is an operator Keeper, and the engine runs one only
          when the authorization log names its owner. A commit records the
          owner after every check has passed and before the definition is
          written; a refused patch records nothing. *)
       let register_created_owner () =
         match target with
         | Target_keeper_create ->
           (match Server_operator_keeper_owner.ensure_registered caller create_name with
            | Ok () -> Ok ()
            | Error Server_operator_keeper_owner.Server_starting ->
              error_result Env.Store_unavailable "the server is still starting"
            | Error Server_operator_keeper_owner.No_caller ->
              error_result Env.Store_unavailable "no authenticated caller is bound to this request"
            | Error Server_operator_keeper_owner.Person_keeper ->
              error_result
                ~field:"keeper_name"
                Env.Conflict_cas
                (Printf.sprintf "a person's Keeper is named %s" create_name)
            | Error Server_operator_keeper_owner.Not_admin_session ->
              error_result
                Env.Unauthorized
                "Operator Keeper registration requires an active Admin session"
            | Error (Server_operator_keeper_owner.Invalid_name detail) ->
              error_result ~field:"keeper_name" Env.Invalid_param detail
            | Error (Server_operator_keeper_owner.Not_recorded detail) ->
              error_result Env.Store_unavailable detail)
         (* No other target writes a new Keeper. *)
         | Target_runtime | Target_keeper _ | Target_group _ -> Ok ()
       in
       let committed_runtime_commit = ref None in
       let missing_target () =
         error_result Env.Not_found (Printf.sprintf "%s does not exist" target_label)
       in
       let run_patch () =
         let exists = Sys.file_exists target_path in
         if target = Target_keeper_create && exists
         then
           error_result
             Env.Conflict_cas
             (Printf.sprintf "keeper config %s already exists" target_label)
         else (
           (* Separate real on-disk pre-image (hashed for CAS & saved as snapshot)
              from the edit template synthesized for Target_keeper_create. *)
           let preimage_res =
             match target, exists with
             | Target_keeper_create, false ->
               let name = create_name in
               let template =
                 Printf.sprintf "[keeper]\nname = \"%s\"\n" (Toml_line_editor.escape_string name)
               in
               Ok ("", template)
             | (Target_keeper _ | Target_group _), false -> missing_target ()
             | Target_runtime, false -> Ok ("", "")
             | _, true ->
               (match Fs_compat.load_file target_path with
                | content -> Ok (content, content)
                | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                | exception Sys_error msg ->
                  error_result Env.Store_unavailable ("config read failed: " ^ msg))
           in
           match preimage_res with
           | Error _ as err -> err
           | Ok (disk_preimage, edit_base_text) ->
             let before_sha256 = Env.sha256_hex disk_preimage in
             let cas_check =
               match expected_sha256 with
               | Some exp ->
                 if String.equal exp before_sha256
                 then Ok ()
                 else
                   error_result
                     Env.Conflict_cas
                     ~extra:[ "current_sha256", `String before_sha256 ]
                     "configuration changed on disk since last read; reload before patching"
               | None ->
                 if (not dry_run) && exists
                 then
                   error_result
                     Env.Conflict_cas
                     ~extra:[ "current_sha256", `String before_sha256 ]
                     "expected_sha256 is required when committing changes to an existing config"
                 else Ok ()
             in
             match cas_check with
             | Error _ as err -> err
             | Ok () ->
               let is_keeper_assignment_op ~keeper_name = function
                 | Op_set { table = "runtime.assignments"; key; _ }
                 | Op_remove { table = "runtime.assignments"; key } ->
                   String.equal key "runtime" || String.equal key keeper_name
                 | Op_set { table = "keeper"; key = "runtime"; _ }
                 | Op_remove { table = "keeper"; key = "runtime" } -> true
                 | Op_set _ | Op_remove _ -> false
               in
               let assignment_ops, file_ops =
                 match target, expected_keeper_name with
                 | (Target_keeper _ | Target_keeper_create), Some keeper_name ->
                   List.partition (is_keeper_assignment_op ~keeper_name) ops
                 | Target_runtime, _ | Target_group _, _
                 | (Target_keeper _ | Target_keeper_create), None ->
                   [], ops
               in
               let assignment_target_res =
                 match assignment_ops with
                 | [] -> Ok None
                 | _ ->
                   List.fold_left
                     (fun acc op ->
                        match acc with
                        | Error _ as err -> err
                        | Ok _ ->
                          (match op with
                           | Op_remove _ -> Ok (Some None)
                           | Op_set { value = Val_string s; _ } ->
                             let trimmed = String.trim s in
                             if String.equal trimmed ""
                             then Ok (Some None)
                             else Ok (Some (Some trimmed))
                           | Op_set
                               { value =
                                   Val_int _
                                   | Val_float _
                                   | Val_bool _
                                   | Val_string_list _
                               ; _
                               } ->
                             Error
                               "keeper runtime assignment must be a string runtime/lane ID"))
                     (Ok None)
                     assignment_ops
               in
               let prepared_res =
                 let open Result.Syntax in
                 let* desired_assignment_opt = assignment_target_res in
                 let* after_text =
                   List.fold_left
                     (fun acc op ->
                        let* txt = acc in
                        apply_patch_op ~target txt op)
                     (Ok edit_base_text)
                     file_ops
                 in
                 let* runtime_assign_preview =
                   match desired_assignment_opt, expected_keeper_name with
                   | None, _ | _, None -> Ok None
                   | Some assign_val, Some keeper_name ->
                     let runtime_path =
                       Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
                     in
                     if not (Sys.file_exists runtime_path)
                     then
                       Error "runtime.toml does not exist; cannot assign keeper runtime"
                     else (
                       match Fs_compat.load_file runtime_path with
                       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                       | exception Sys_error msg ->
                         Error ("runtime.toml read failed: " ^ msg)
                       | rt_before ->
                         let rt_before_sha = Env.sha256_hex rt_before in
                         let* rt_after =
                           Toml_line_editor.edit_table_scalar
                             rt_before
                             ~path:"runtime.assignments"
                             ~key:keeper_name
                             ~value:assign_val
                           |> Result.map_error (fun refusal ->
                             "runtime assignment edit refused: "
                             ^ Toml_line_editor.refusal_message refusal)
                         in
                         let* () =
                           Runtime.validate_config_text
                             ~runtime_config_path:runtime_path
                             rt_after
                           |> Result.map_error (fun msg ->
                             "runtime assignment validation failed: " ^ msg)
                         in
                         let rt_diff, rt_hunks =
                           compute_unified_diff
                             ~before_label:"a/runtime.toml"
                             ~after_label:"b/runtime.toml"
                             ~before:rt_before
                             ~after:rt_after
                         in
                         let rt_changed = not (String.equal rt_before rt_after) in
                         Ok
                           (Some
                              ( runtime_path
                              , keeper_name
                              , assign_val
                              , rt_before_sha
                              , rt_changed
                              , rt_diff
                              , rt_hunks )))
                 in
                 let* warnings =
                   if file_ops = []
                      && target <> Target_keeper_create
                      && Option.is_some runtime_assign_preview
                   then Ok []
                   else
                     validate_patched_toml
                       ~target
                       ~expected_keeper_name
                       ~after_text
                       ~target_path
                       ~config
                       ~config_root:
                         (Config_dir_resolver.config_root_path_for_base_path
                            ~base_path)
                       ~stores_group:(patch_stores_group ~target file_ops)
                       ~ops:file_ops
                 in
                 Ok (after_text, warnings, runtime_assign_preview)
               in
               (match prepared_res with
                | Error msg -> error_result Env.Validation_failed msg
                | Ok (after_text, warnings, runtime_assign_preview) ->
                  (let after_sha256 = Env.sha256_hex after_text in
                   let file_changed =
                     target = Target_keeper_create
                     || not (String.equal disk_preimage after_text)
                   in
                   let rt_changed, rt_diff, rt_hunks =
                     match runtime_assign_preview with
                     | None -> false, "", []
                     | Some (_, _, _, _, c, d, h) -> c, d, h
                   in
                   let changed = file_changed || rt_changed in
                   let file_diff, file_hunks =
                     if file_changed
                     then
                       compute_unified_diff
                         ~before_label:("a/" ^ target_label)
                         ~after_label:("b/" ^ target_label)
                         ~before:disk_preimage
                         ~after:after_text
                     else "", []
                   in
                   let diff_text =
                     match String.equal file_diff "", String.equal rt_diff "" with
                     | true, true -> ""
                     | false, true -> file_diff
                     | true, false -> rt_diff
                     | false, false -> file_diff ^ "\n" ^ rt_diff
                   in
                   let diff_hunks = file_hunks @ rt_hunks in
                   let known_provider_ids =
                     match target with
                     | Target_runtime ->
                       Some (collect_provider_ids_union [ disk_preimage; after_text ])
                     | Target_keeper _ | Target_keeper_create | Target_group _ -> None
                   in
                   let r_scope =
                     reload_scope_for_ops ?known_provider_ids ~target ops
                   in
                     if dry_run
                     then
                       Ok
                         (Env.ok
                            ~now
                            (`Assoc
                              [ "applied", `Bool false
                              ; "dry_run", `Bool true
                              ; "target", `String target_label
                              ; "changed", `Bool changed
                              ; "before_sha256", `String before_sha256
                              ; "new_sha256", `String after_sha256
                              ; "snapshot_id", `Null
                              ; "reload_scope", `String (reload_scope_to_string r_scope)
                              ; "unified_diff", `String diff_text
                              ; "diff_hunks", `List diff_hunks
                              ; ( "validation_warnings"
                                , `List (List.map (fun w -> `String w) warnings) )
                              ]))
                     else (
                       match register_created_owner () with
                       | Error _ as refused -> refused
                       | Ok () ->
                       (* Commit path: snapshot backup of true disk_preimage + atomic commit *)
                       let parent_dir = Filename.dirname target_path in
                       let snaps_dir = snapshots_dir_for_base_path ~base_path in
                       let snapshot_id =
                         Printf.sprintf
                           "snap-%d-%s"
                           (int_of_float now)
                           (String.sub before_sha256 0 12)
                       in
                       let snap_path =
                         Filename.concat snaps_dir (snapshot_id ^ ".toml")
                       in
                       match
                         Fs_compat.mkdir_p parent_dir;
                         Fs_compat.mkdir_p snaps_dir
                       with
                       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                       | exception exn ->
                         error_result
                           Env.Store_unavailable
                           ("config directory preparation failed: " ^ Printexc.to_string exn)
                       | () ->
                         (match Fs_compat.save_file_atomic snap_path disk_preimage with
                          | Error msg ->
                            error_result
                              Env.Store_unavailable
                              ("snapshot backup write failed: " ^ msg)
                          | Ok () ->
                            let write_res =
                              match target with
                              | Target_runtime ->
                                (* Already holding [Runtime.with_config_lock]: validate,
                                   atomically replace, republish live Runtime registry, and
                                   bump [config_text_revision] for [Server_runtime_config_broadcast]. *)
                                (match
                                   Runtime.commit_config_text_locked
                                     ~runtime_config_path:target_path
                                     after_text
                                 with
                                 | Ok receipt ->
                                   committed_runtime_commit :=
                                     Some (after_text, receipt.Runtime.order);
                                   Workspace_dataset_event.announce
                                     Workspace_dataset_event.Runtime_config;
                                   Ok ()
                                 | Error (Runtime.Config_commit_refused detail) ->
                                   error_result Env.Validation_failed detail
                                 | Error (Runtime.Config_commit_write_failed failure) ->
                                   error_result
                                     Env.Store_unavailable
                                     ("runtime config commit failed: "
                                      ^ Fs_compat.atomic_replace_failure_to_string failure))
                              (* A group file takes the Keeper file's path here:
                                 snapshot, atomic replace, rollback on a later
                                 failure. *)
                              | Target_keeper _ | Target_keeper_create | Target_group _ ->
                                let should_write_keeper =
                                  file_ops <> [] || target = Target_keeper_create
                                in
                                let write_keeper () =
                                  if not should_write_keeper
                                  then Ok ()
                                  else (
                                    match Fs_compat.save_file_atomic target_path after_text with
                                    | Error msg ->
                                      error_result
                                        Env.Store_unavailable
                                        ("atomic config write failed: " ^ msg)
                                    | Ok () ->
                                      Keeper_types_profile.invalidate_keeper_profile_snapshots ();
                                      Ok ())
                                in
                                let rollback_keeper () =
                                  if should_write_keeper
                                  then (
                                    (if target = Target_keeper_create && not exists
                                     then (
                                       try Unix.unlink target_path with
                                       | Unix.Unix_error _ -> ())
                                     else ignore (Fs_compat.save_file_atomic target_path disk_preimage));
                                    Keeper_types_profile.invalidate_keeper_profile_snapshots ())
                                in
                                (match runtime_assign_preview with
                                 | None -> write_keeper ()
                                 | Some (runtime_path, keeper_name, assign_val, rt_before_sha, _, _, _) ->
                                   (match
                                      Runtime.with_config_lock
                                        ~runtime_config_path:runtime_path
                                        (fun () ->
                                           let res =
                                             match Fs_compat.load_file runtime_path with
                                             | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                                             | exception Sys_error msg ->
                                               error_result
                                                 Env.Store_unavailable
                                                 ("runtime.toml read failed: " ^ msg)
                                             | cur_rt ->
                                               let cur_rt_sha = Env.sha256_hex cur_rt in
                                               if not (String.equal cur_rt_sha rt_before_sha)
                                               then
                                                 error_result
                                                   ~extra:
                                                     [ "current_runtime_sha256", `String cur_rt_sha ]
                                                   Env.Conflict_cas
                                                   "runtime.toml changed concurrently during keeper assignment patch; reload and retry"
                                               else (
                                                 match
                                                   Toml_line_editor.edit_table_scalar
                                                     cur_rt
                                                     ~path:"runtime.assignments"
                                                     ~key:keeper_name
                                                     ~value:assign_val
                                                 with
                                                 | Error refusal ->
                                                   error_result
                                                     Env.Validation_failed
                                                     (Toml_line_editor.refusal_message refusal)
                                                 | Ok rt_after ->
                                                 match write_keeper () with
                                                 | Error _ as err -> err
                                                 | Ok () ->
                                                   (match
                                                      Runtime.commit_config_text_locked
                                                        ~runtime_config_path:runtime_path
                                                        rt_after
                                                    with
                                                    | Ok _ ->
                                                      Workspace_dataset_event.announce
                                                        Workspace_dataset_event.Runtime_config;
                                                      Ok ()
                                                    | Error (Runtime.Config_commit_refused detail) ->
                                                      rollback_keeper ();
                                                      error_result Env.Validation_failed detail
                                                    | Error (Runtime.Config_commit_write_failed failure) ->
                                                      rollback_keeper ();
                                                      error_result
                                                        Env.Store_unavailable
                                                        ("runtime config commit failed: "
                                                         ^ Fs_compat.atomic_replace_failure_to_string failure)))
                                           in
                                           Ok res)
                                    with
                                    | Ok res -> res
                                    | Error detail ->
                                      error_result
                                        Env.Store_unavailable
                                        ("runtime config lock error: " ^ detail)))
                            in
                            (match write_res with
                             | Error _ as err -> err
                             | Ok () ->
                               ignore
                                 (prune_config_snapshots
                                    ~snaps_dir
                                    ~keep:max_retained_config_snapshots
                                  : int);
                               (match target with
                                | Target_keeper _ | Target_keeper_create when file_changed ->
                                  Keeper_row_broadcast.roster_changed ()
                                | Target_runtime | Target_keeper _ | Target_keeper_create
                                | Target_group _ -> ());
                               Audit_log.log_action
                                 config
                                 ~agent_id:
                                   (let a = String.trim actor in
                                    if String.equal a "" then "operator" else a)
                                 ~action:Audit_log.RuntimeConfigWrite
                                 ~details:
                                   (`Assoc
                                     [ "target", `String target_label
                                     ; "snapshot_id", `String snapshot_id
                                     ; "before_sha256", `String before_sha256
                                     ; "after_sha256", `String after_sha256
                                     ; "op_count", `Int (List.length ops)
                                     ; "reload_scope", `String (reload_scope_to_string r_scope)
                                     ])
                                 ~outcome:Audit_log.Success
                                 ();
                               Ok
                                 (Env.ok
                                    ~now
                                    (`Assoc
                                      [ "applied", `Bool true
                                      ; "dry_run", `Bool false
                                      ; "target", `String target_label
                                      ; "changed", `Bool changed
                                      ; "before_sha256", `String before_sha256
                                      ; "new_sha256", `String after_sha256
                                      ; "snapshot_id", `String snapshot_id
                                      ; "snapshot_path", `String snap_path
                                      ; "reload_scope", `String (reload_scope_to_string r_scope)
                                      ; "unified_diff", `String diff_text
                                      ; "diff_hunks", `List diff_hunks
                                      ; ( "validation_warnings"
                                        , `List (List.map (fun w -> `String w) warnings) )
                                      ]))))))))
       in
       if dry_run
       then run_patch ()
       else (
         match target with
         | Target_runtime ->
           (* Share Runtime's authoritative config write lock with [/api/v1/runtime/config]
              and CLI writers. *)
           let parent_dir = Filename.dirname target_path in
           (match Fs_compat.mkdir_p parent_dir with
            | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
            | exception exn ->
              error_result
                Env.Store_unavailable
                ("config directory error: " ^ Printexc.to_string exn)
            | () ->
              (match
                 Runtime.with_config_lock ~runtime_config_path:target_path (fun () ->
                   Ok (run_patch ()))
               with
               | Ok (Ok response_json) ->
                 (* Live connector hot-reload runs outside [Runtime.with_config_lock]
                    so owner-domain switch dispatch never nests inside the config file lock. *)
                 (match !committed_runtime_commit with
                  | None -> Ok response_json
                  | Some (committed_text, commit_order) ->
                    (match
                       sync_runtime_connector_hot_reload
                         ~base_path ~actor ~ops ~commit_order committed_text
                     with
                     | Ok () -> Ok response_json
                     | Error detail ->
                       error_result
                         Env.Store_unavailable
                         ("runtime.toml was saved, but live connector sync failed: " ^ detail)))
               | Ok (Error _ as err) -> err
               | Error detail ->
                 error_result
                   Env.Store_unavailable
                   ("runtime config lock failed: " ^ detail)))
         | Target_keeper _ | Target_keeper_create | Target_group _ ->
           let lock_path = Config_dir_resolver.config_patch_lock_path ~base_path in
           (* A Keeper file is written under its manifest lock too. Every
              server write of a Keeper file's contents but startup recovery
              holds that lock while it reads the file it writes over and
              while it writes. Without it, a preset restore that read the
              file before this patch could write back a group this patch
              changed, after a delete had removed that group's file
              ([proofs/group_membership], B5). Lock order: the group config
              lock, then this lock, then the runtime config lock that
              [run_patch] takes for a runtime assignment. A patch of a
              Keeper whose file is missing is refused before the lock, so an
              unknown name leaves no lock file behind; [run_patch] checks
              again under it. A create takes the lock first, as keeper_up
              does, and a refused create leaves its lock file. *)
           let run_patch_locked () =
             match target with
             | Target_group _ | Target_runtime -> run_patch ()
             | Target_keeper _ when not (Sys.file_exists target_path) ->
               missing_target ()
             | Target_keeper _ | Target_keeper_create ->
               (match Fs_compat.mkdir_p (Filename.dirname target_path) with
                | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                | exception exn ->
                  error_result
                    Env.Store_unavailable
                    ("config directory error: " ^ Printexc.to_string exn)
                | () ->
                  (match
                     File_lock_eio.with_durable_lock_observed
                       ~lock_path:(File_lock_eio.lock_file_path target_path)
                       run_patch
                   with
                   | File_lock_eio.Lock_not_acquired error ->
                     error_result
                       Env.Store_unavailable
                       ("Keeper manifest lock failed: "
                        ^ File_lock_eio.durable_lock_error_to_string error)
                   | File_lock_eio.Body_completed { value; release_error } ->
                     Option.iter
                       (fun error ->
                         Log.Dashboard.warn
                           "config patch: Keeper manifest lock release unconfirmed: %s"
                           (File_lock_eio.durable_lock_error_to_string error))
                       release_error;
                     value))
           in
           (match Fs_compat.mkdir_p (Filename.dirname lock_path) with
            | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
            | exception exn ->
              error_result
                Env.Store_unavailable
                ("lock directory error: " ^ Printexc.to_string exn)
            | () ->
              (match File_lock_eio.with_durable_lock ~lock_path run_patch_locked with
               | Ok res -> res
               | Error err ->
                 error_result
                   Env.Store_unavailable
                   ("config patch lock failed: "
                    ^ File_lock_eio.durable_lock_error_to_string err)))))
  | _ -> error_result Env.Invalid_param "request body must be a JSON object"
;;

let respond_result ~req reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd
  | Error (status, json) ->
    Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/candle/ledger"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let limit = Server_utils.int_query_param req "limit" ~default:100 in
          let keeper =
            Server_utils.query_param req "keeper"
            |> Option.map String.trim
            |> Fun.flip Option.bind (fun s -> if String.equal s "" then None else Some s)
          in
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              candle_ledger_json ~limit ?keeper ~base_path ())
          in
          respond_result ~req reqd result)
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/config/schema"
       (fun state _actor req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let result =
            match
              parse_target
                ~target:(Server_utils.query_param req "target")
                ~keeper:(Server_utils.query_param req "keeper")
            with
            | Error (field, msg) -> error_result ~field Env.Invalid_param msg
            | Ok target ->
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                config_schema_json ~base_path ~target ())
          in
          respond_result ~req reqd result)
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/config/patch"
       (fun state actor req reqd ->
          Http.Request.read_body_async reqd (fun body_str ->
            let config = Mcp_server.workspace_config state in
            (* Read on the request fiber: the pool domain below has no binding. *)
            let caller = Server_auth_context.current () in
            let result =
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                config_patch_json ~config ~actor ~caller ~body_str ())
            in
            respond_result ~req reqd result))
;;
