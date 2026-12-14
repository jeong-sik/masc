module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope
module Registry = Keeper_runtime_setting_registry
module Sandbox_profile = Keeper_types_profile_sandbox
module Config_field_kind = Shared_types.Config_field_kind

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

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create
  | Target_group of string

type config_category =
  | Cat_runtime_providers
  | Cat_routing_failover
  | Cat_keepers_autonomy
  | Cat_sandbox_infra
  | Cat_memory_knowledge
  | Cat_economy_connectors
  | Cat_observability_ops

let all_config_categories =
  [ Cat_runtime_providers
  ; Cat_routing_failover
  ; Cat_keepers_autonomy
  ; Cat_sandbox_infra
  ; Cat_memory_knowledge
  ; Cat_economy_connectors
  ; Cat_observability_ops
  ]
;;

let config_category_to_string = function
  | Cat_runtime_providers -> "runtime_providers"
  | Cat_routing_failover -> "routing_failover"
  | Cat_keepers_autonomy -> "keepers_autonomy"
  | Cat_sandbox_infra -> "sandbox_infra"
  | Cat_memory_knowledge -> "memory_knowledge"
  | Cat_economy_connectors -> "economy_connectors"
  | Cat_observability_ops -> "observability_ops"
;;

let config_category_title = function
  | Cat_runtime_providers -> "Providers & Models"
  | Cat_routing_failover -> "Routing & Failover Lanes"
  | Cat_keepers_autonomy -> "Keepers & Autonomy"
  | Cat_sandbox_infra -> "Sandbox, microVM & SSH"
  | Cat_memory_knowledge -> "Board, Memory & Candle"
  | Cat_economy_connectors -> "Voice & Integrations"
  | Cat_observability_ops -> "General, UI & Observability"
;;

let category_of_registry_category : Registry.category -> config_category = function
  | Registry.Turn | Registry.Bootstrap | Registry.Lifecycle | Registry.Heartbeat ->
    Cat_keepers_autonomy
  | Registry.Sandbox | Registry.Transport | Registry.Session | Registry.Lane_addons
  | Registry.Host_pressure ->
    Cat_sandbox_infra
  | Registry.Memory | Registry.Web_search | Registry.Board -> Cat_memory_knowledge
  | Registry.Media | Registry.Voice -> Cat_economy_connectors
  | Registry.Diagnostics | Registry.Supervisor | Registry.Metrics | Registry.Otel
  | Registry.Dashboard | Registry.Maintenance | Registry.Operator ->
    Cat_observability_ops
;;

type provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

let provenance_to_string = function
  | Prov_default -> "default"
  | Prov_global -> "global"
  | Prov_project -> "project"
  | Prov_keeper -> "keeper"
  | Prov_env_override -> "env_override"
;;

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

let reload_scope_to_string = Shared_types.Config_reload_scope.to_string

(* A registry row names its value kind and, apart from it, the range the value
   must fall in. A range of the other number kind cannot bound the value, so
   such a row reports its kind without bounds. *)
let registry_row_kind (row : Registry.setting) : Config_field_kind.t =
  match row.value_kind, row.value_range with
  | Registry.Boolean, (Registry.Unbounded | Registry.Integer_range _ | Registry.Float_range _)
    -> Config_field_kind.Boolean
  | Registry.Integer, Registry.Integer_range { min_inclusive; max_inclusive } ->
    Config_field_kind.Integer { min_inclusive; max_inclusive }
  | Registry.Integer, (Registry.Unbounded | Registry.Float_range _) ->
    Config_field_kind.Integer { min_inclusive = None; max_inclusive = None }
  | Registry.Float, Registry.Float_range { min_inclusive; min_exclusive; max_inclusive } ->
    Config_field_kind.Float { min_inclusive; min_exclusive; max_inclusive }
  | Registry.Float, (Registry.Unbounded | Registry.Integer_range _) ->
    Config_field_kind.Float { min_inclusive = None; min_exclusive = None; max_inclusive = None }
  | Registry.String, (Registry.Unbounded | Registry.Integer_range _ | Registry.Float_range _)
    -> Config_field_kind.Line
;;

(* The generic editor writes one value per key. A table or an array of tables
   is edited in the file itself. *)
let kind_is_writable : Config_field_kind.t -> bool = function
  | Config_field_kind.Structured -> false
  | Config_field_kind.Boolean
  | Config_field_kind.Integer _
  | Config_field_kind.Float _
  | Config_field_kind.Line
  | Config_field_kind.Text
  | Config_field_kind.Enum _
  | Config_field_kind.Runtime_target _
  | Config_field_kind.String_list
  | Config_field_kind.Secret -> true
;;

let strip_toml_quotes (s : string) : string =
  let t = String.trim s in
  let len = String.length t in
  if len >= 2
     && ((t.[0] = '"' && t.[len - 1] = '"') || (t.[0] = '\'' && t.[len - 1] = '\''))
  then String.sub t 1 (len - 2)
  else t
;;

let split_dotted_key_segments (raw : string) : string list =
  let len = String.length raw in
  let buf = Buffer.create len in
  let acc = ref [] in
  let in_dq = ref false in
  let in_sq = ref false in
  let escaped = ref false in
  for i = 0 to len - 1 do
    let c = raw.[i] in
    if !escaped
    then (
      Buffer.add_char buf c;
      escaped := false)
    else if !in_dq
    then (
      Buffer.add_char buf c;
      if c = '\\' then escaped := true else if c = '"' then in_dq := false)
    else if !in_sq
    then (
      Buffer.add_char buf c;
      if c = '\'' then in_sq := false)
    else (
      match c with
      | '"' ->
        in_dq := true;
        Buffer.add_char buf c
      | '\'' ->
        in_sq := true;
        Buffer.add_char buf c
      | '.' ->
        acc := Buffer.contents buf :: !acc;
        Buffer.clear buf
      | _ -> Buffer.add_char buf c)
  done;
  acc := Buffer.contents buf :: !acc;
  List.rev !acc
;;

let normalize_key_separators (s : string) : string =
  String.map (function '-' -> '_' | c -> c) s
;;

let is_secret_key raw_key =
  let segments = split_dotted_key_segments raw_key in
  let leaf =
    match List.rev segments with
    | last :: _ -> strip_toml_quotes last
    | [] -> strip_toml_quotes raw_key
  in
  Secret_patterns.is_sensitive_config_key leaf
;;

(* Redact secret query-string parameters ([?key=...], [&token=...], [?api_key=...],
   etc.) while preserving the parameter name and URL structure. Compiled once at
   module init; [Re] is thread-safe across Eio fibers and domains. *)
let url_query_secret_re =
  let secret_param =
    Re.alt
      [ Re.str "api_key"
      ; Re.str "api-key"
      ; Re.str "apikey"
      ; Re.str "access_key"
      ; Re.str "access-key"
      ; Re.str "access_token"
      ; Re.str "access-token"
      ; Re.str "auth_token"
      ; Re.str "auth-token"
      ; Re.str "refresh_token"
      ; Re.str "refresh-token"
      ; Re.str "id_token"
      ; Re.str "id-token"
      ; Re.str "session_token"
      ; Re.str "session-token"
      ; Re.str "session_id"
      ; Re.str "session-id"
      ; Re.str "bearer_token"
      ; Re.str "bearer-token"
      ; Re.str "signature"
      ; Re.str "password"
      ; Re.str "passwd"
      ; Re.str "secret"
      ; Re.str "session"
      ; Re.str "token"
      ; Re.str "auth"
      ; Re.str "hmac"
      ; Re.str "sig"
      ; Re.str "key"
      ]
  in
  Re.compile
    (Re.seq
       [ Re.group (Re.seq [ Re.set "?&"; Re.no_case secret_param; Re.char '=' ])
       ; Re.rep1 (Re.compl [ Re.set "&# \t\r\n\"'" ])
       ])
;;

let redact_url_query_secrets (text : string) : string =
  if not (String.contains text '?') && not (String.contains text '&')
  then text
  else
    Re.replace
      url_query_secret_re
      ~f:(fun g -> Re.Group.get g 1 ^ "[REDACTED]")
      text
;;

let redact_value_secrets (text : string) : string =
  text |> Secret_patterns.redact_text |> redact_url_query_secrets
;;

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

let parse_target ~target ~keeper =
  let trim_opt = function
    | None -> None
    | Some s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t
  in
  match trim_opt target, trim_opt keeper with
  | None, _ ->
    Error
      ( "target"
      , "target query parameter is required (runtime | keeper:<name> | keeper_create | group:<id>)" )
  | Some "runtime", None -> Ok Target_runtime
  | Some "runtime", Some _ -> Error ("keeper", "keeper parameter is not valid for target=runtime")
  | Some "keeper_create", None -> Ok Target_keeper_create
  | Some "keeper_create", Some _ ->
    Error ("keeper", "keeper parameter is not valid for target=keeper_create")
  | Some "keeper", Some k ->
    if Keeper_config.validate_name k
    then Ok (Target_keeper k)
    else Error ("keeper", Printf.sprintf "invalid keeper name %S" k)
  | Some "keeper", None -> Error ("keeper", "keeper parameter is required when target=keeper")
  | Some raw, None when String.starts_with ~prefix:"keeper:" raw ->
    let name =
      String.sub raw 7 (String.length raw - 7) |> String.trim
    in
    if Keeper_config.validate_name name
    then Ok (Target_keeper name)
    else Error ("target", Printf.sprintf "invalid keeper name %S" name)
  | Some raw, None when String.starts_with ~prefix:"group:" raw ->
    let id = String.sub raw 6 (String.length raw - 6) |> String.trim in
    (match Patchbay_first_class.validate_slug id with
     | Ok _ -> Ok (Target_group id)
     | Error reason ->
       Error ("target", Printf.sprintf "invalid group id %S: %s" id reason))
  | Some raw, Some _ when String.starts_with ~prefix:"group:" raw ->
    Error ("keeper", "keeper parameter is not valid for target=group")
  | Some raw, _ ->
    Error
      ( "target"
      , Printf.sprintf
          "unknown target %S; expected runtime, keeper:<name>, keeper_create, or group:<id>"
          raw )
;;

let split_table_key full_key =
  match List.rev (split_dotted_key_segments full_key) with
  | [] -> "", ""
  | [ leaf ] -> "", leaf
  | leaf :: rev_prefix -> String.concat "." (List.rev rev_prefix), leaf
;;

let toml_value_to_json ~secret = function
  | _ when secret ->
    `Assoc
      [ "kind", `String "secret_state"
      ; "configured", `Bool true
      ; "masked", `String "[REDACTED]"
      ; "source", `String "inline_redacted"
      ]
  | Keeper_toml_loader.Toml_string s -> `String (redact_value_secrets s)
  | Keeper_toml_loader.Toml_int i -> `Int i
  | Keeper_toml_loader.Toml_float f -> `Float f
  | Keeper_toml_loader.Toml_bool b -> `Bool b
  | Keeper_toml_loader.Toml_string_array xs ->
    `List (List.map (fun s -> `String (redact_value_secrets s)) xs)
  | Keeper_toml_loader.Toml_array _
  | Keeper_toml_loader.Toml_table _
  | Keeper_toml_loader.Toml_inline_table _
  | Keeper_toml_loader.Toml_table_array _
  | Keeper_toml_loader.Toml_offset_datetime _
  | Keeper_toml_loader.Toml_local_datetime _
  | Keeper_toml_loader.Toml_local_date _
  | Keeper_toml_loader.Toml_local_time _ -> `String "<structured>"
;;

let secret_state_json ~configured ~source =
  `Assoc
    [ "kind", `String "secret_state"
    ; "configured", `Bool configured
    ; "masked", `String (if configured then "[REDACTED]" else "")
    ; "source", `String source
    ]
;;

let is_unset_effective_display (s : string) : bool =
  let trimmed = String.trim s in
  String.equal trimmed ""
  || String.equal trimmed Registry.provider_default_display
  ||
  match String.lowercase_ascii trimmed with
  | "(none)" | "none" | "(unset)" | "unset" | "<none>" | "<unset>" -> true
  | lower ->
    String.starts_with ~prefix:"unset " lower
    || String.starts_with ~prefix:"unset(" lower
;;

let effective_value_to_json (row : Registry.setting) (raw_eff : string) : Yojson.Safe.t =
  let eff = redact_value_secrets raw_eff in
  let trimmed = String.trim eff in
  if is_unset_effective_display trimmed
  then `Null
  else (
    match row.value_kind with
    | Registry.Boolean ->
      (match String.lowercase_ascii trimmed with
       | "true" -> `Bool true
       | "false" -> `Bool false
       | _ -> `Null)
    | Registry.Integer ->
      (match int_of_string_opt trimmed with
       | Some i -> `Int i
       | None -> `Null)
    | Registry.Float ->
      (match float_of_string_opt trimmed with
       | Some f when Float.is_finite f -> `Float f
       | Some _ | None -> `Null)
    | Registry.String -> `String eff)
;;

let is_routing_failover_key (full_key : string) : bool =
  String.starts_with ~prefix:"runtime." full_key
  || String.starts_with ~prefix:"routing." full_key
  || String.starts_with ~prefix:"assignment." full_key
  || String.starts_with ~prefix:"assignments." full_key
  || String.starts_with ~prefix:"cascade." full_key
  || String.starts_with ~prefix:"cascades." full_key
  || String.starts_with ~prefix:"failover." full_key
  || String.starts_with ~prefix:"fusion." full_key
;;

(* Process-lifetime bind, port, listener, storage, and worker-pool sections
   cannot be hot-reloaded by [Server_runtime_config_broadcast]. Every dotted
   segment is normalized (`-` -> `_`, lowercased) so kebab-case sections like
   `[domain-pool]` and nested sections like `runtime.tls.*` or `runtime.pool.*`
   stay classified as [Restart_required]. *)
let is_restart_only_section_segment seg_norm =
  match seg_norm with
  | "server" | "http" | "listener" | "listeners" | "storage"
  | "pool" | "pools" | "domain_pool" | "executor_pool" | "worker_pool"
  | "tls" | "ssl" | "socket" | "sockets" | "bind" -> true
  | _ -> false
;;

let is_restart_only_runtime_key ~segs_norm ~leaf_norm =
  let any_seg_is_restart = List.exists is_restart_only_section_segment segs_norm in
  let leaf_is_restart =
    match leaf_norm with
    | "bind" | "bind_host" | "bind_addr" | "bind_address"
    | "listen" | "listen_addr" | "listen_address" | "listen_host" | "listen_port"
    | "port" | "http_port"
    | "storage_root" | "storage_dir" | "storage_path" | "storage_backend"
    | "data_root" | "data_dir" | "base_path" | "masc_root"
    | "socket" | "socket_path" | "unix_socket"
    | "pool_size" | "domain_pool_size" | "executor_pool_size"
    | "worker_pool_size" | "max_domains" -> true
    | _ ->
      String.ends_with ~suffix:"_port" leaf_norm
      || String.ends_with ~suffix:"_bind" leaf_norm
      || String.ends_with ~suffix:"_socket" leaf_norm
      || String.ends_with ~suffix:"_socket_path" leaf_norm
      || String.ends_with ~suffix:"_pool_size" leaf_norm
      || String.starts_with ~prefix:"tls_" leaf_norm
      || String.starts_with ~prefix:"ssl_" leaf_norm
  in
  any_seg_is_restart || leaf_is_restart
;;

let known_provider_mem (ids : (string, unit) Hashtbl.t) (top_lc : string) : bool =
  Hashtbl.mem ids top_lc
  || Hashtbl.fold
       (fun k () acc -> acc || String.equal (String.lowercase_ascii k) top_lc)
       ids
       false
;;

let classify_runtime_key_reload_scope ?known_provider_ids (full_key : string) : reload_scope =
  let segs = split_dotted_key_segments full_key |> List.map strip_toml_quotes in
  let segs_norm =
    List.map (fun s -> normalize_key_separators (String.lowercase_ascii (String.trim s))) segs
  in
  let leaf_norm =
    match List.rev segs_norm with
    | leaf :: _ -> leaf
    | [] -> ""
  in
  if is_restart_only_runtime_key ~segs_norm ~leaf_norm
  then Restart_required
  else (
    let top_raw =
      match segs with
      | top :: _ -> top
      | [] -> ""
    in
    let top_lc = String.lowercase_ascii (String.trim top_raw) in
    let is_known_provider_binding =
      match known_provider_ids with
      | Some ids -> known_provider_mem ids top_lc
      | None -> false
    in
    (* Only sections actually republished into [Runtime]'s materialized state
       by [Runtime.commit_config_text_locked] ([set_loaded]) — plus exact
       canonical connector keys synced live after [Target_runtime] patch
       commit — qualify as [Hot_reload]; every other section defaults to
       [Restart_required]. *)
    let is_hot_reload_section =
      match segs_norm with
      | ("providers" | "models" | "runtime" | "media_readers"
        | "browser" | "machines" | "typesafeai") :: _ -> true
      | "lsp" :: "servers" :: _ -> true
      | _ ->
        (match segs with
         | [ "slack"; ("enabled" | "trigger_policy") ] -> true
         | [ "discord"; ("enabled" | "trigger_policy") ] -> true
         | [ "telegram"; "enabled" ] -> true
         | [ "imessage"
           ; ( "enabled" | "reply_mode" | "poll_interval_sec"
             | "chat_db_path" | "self_chat_guid" | "cursor_path" )
           ] -> true
         | _ -> is_known_provider_binding)
    in
    if is_hot_reload_section
    then Hot_reload
    else Restart_required)
;;

let title_case_leaf (raw : string) : string =
  let clean = strip_toml_quotes raw in
  let parts =
    String.split_on_char '_' clean
    |> List.concat_map (String.split_on_char '-')
    |> List.filter (fun s -> not (String.equal s ""))
  in
  match parts with
  | [] -> clean
  | _ ->
    List.map
      (fun w ->
         let lw = String.lowercase_ascii w in
         match lw with
         | "api" | "url" | "ssh" | "tts" | "stt" | "ui" | "cli" | "id" | "tls" | "http"
         | "mcp" | "vm" | "gc" | "ms" | "s" | "sec" -> String.uppercase_ascii lw
         | _ ->
           String.capitalize_ascii lw)
      parts
    |> String.concat " "
;;

let human_leaf_label_en ~table ~key : string =
  let leaf = String.lowercase_ascii (strip_toml_quotes key) in
  let sub =
    match List.rev (split_dotted_key_segments table) with
    | last :: _ -> String.lowercase_ascii (strip_toml_quotes last)
    | [] -> ""
  in
  match sub, leaf with
  | "credentials", "type" -> "Auth Type"
  | "credentials", ("key" | "api-key" | "api_key" | "env") -> "API Key / Env"
  | "credentials", ("token-path" | "token_path") -> "Token Path"
  | "headers", _ -> "Header (" ^ strip_toml_quotes key ^ ")"
  | "healthcheck", "path" -> "Healthcheck Path"
  | "healthcheck", "url" -> "Healthcheck URL"
  | "usage-read", "url" -> "Usage Poll URL"
  | "usage-read", ("kind" | "type") -> "Usage Format"
  | "capabilities", "tools" -> "Tool Calling"
  | "capabilities", "streaming" -> "Streaming"
  | "capabilities", "vision" -> "Vision"
  | "capabilities", ("prompt-caching" | "prompt_caching") -> "Prompt Caching"
  | _, ("tools-support" | "tools_support") -> "Tool Calling"
  | _, ("supports-image-input" | "supports_image_input") -> "Vision"
  | _, ("supports-prompt-caching" | "supports_prompt_caching") -> "Prompt Caching"
  | _, "streaming" -> "Streaming"
  | _, ("cache-retention" | "cache_retention") -> "Cache Retention"
  | _, ("explicit-context-cache-ttl-s" | "explicit_context_cache_ttl_s") ->
    "Explicit Cache TTL (s)"
  | _, "store" -> "Server Response Store"
  | _, "efforts" -> "Effort Variants"
  | _, ("display-name" | "display_name") -> "Display Name"
  | _, "protocol" -> "Protocol"
  | _, "endpoint" -> "Endpoint URL"
  | _, "command" -> "CLI Command"
  | _, "args" -> "CLI Args"
  | _, ("connect-timeout-s" | "connect_timeout_s") -> "Connect Timeout (s)"
  | _, ("exact-body-timeout-s" | "exact_body_timeout_s") -> "Body Timeout (s)"
  | _, ("timeout-s" | "timeout_s" | "request-timeout-s" | "request_timeout_s") ->
    "Request Timeout (s)"
  | _, ("max-retries" | "max_retries") -> "Max Retries"
  | "slack", "enabled" -> "Slack Enabled"
  | "slack", "poll_interval_sec" -> "Poll Interval (s)"
  | "discord", "enabled" -> "Discord Enabled"
  | "telegram", "enabled" -> "Telegram Enabled"
  | "imessage", "enabled" -> "iMessage Enabled"
  | "imessage", "reply_mode" -> "Reply Mode"
  | "imessage", "poll_interval_sec" -> "Poll Interval (s)"
  | "imessage", "chat_db_path" -> "Chat DB Path"
  | "imessage", "self_chat_guid" -> "Self-Chat GUID"
  | "imessage", "cursor_path" -> "Cursor Path"
  | _, "enabled" -> "Enabled"
  | _, ("api-name" | "api_name" | "model") -> "API Model ID"
  | _, ("max-context" | "max_context" | "context-window" | "context_window") ->
    "Max Context"
  | _, ("max-output-tokens" | "max_output_tokens") -> "Max Output Tokens"
  | _, "temperature" -> "Temperature"
  | _, ("reasoning-effort" | "reasoning_effort") -> "Reasoning Effort"
  | "runtime", "default" -> "Default Runtime"
  | "runtime.media", "vision_reader" -> "Vision Reader Override"
  | "runtime.media", "image_generator" -> "Image Generator Override"
  | _, ("candidates" | "order" | "members") -> "Failover Order"
  | _, "host" -> "Host"
  | _, "port" -> "Port"
  | _, ("user" | "unix_user") -> "User"
  | _, ("max_sessions" | "max_concurrent") -> "Max Sessions"
  | _, "tts_provider" -> "TTS Provider"
  | _, "voice_id" -> "Voice ID"
  | _, "model_id" -> "Model ID"
  | _, "theme" -> "Theme"
  | _, "locale" -> "Locale"
  | _, "refresh_ms" -> "Refresh (ms)"
  | _ -> title_case_leaf key
;;

let collect_provider_catalog (doc : (string * Keeper_toml_loader.toml_value) list) =
  let ids : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  let names : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (full_key, v) ->
       match split_dotted_key_segments full_key with
       | top :: pid :: rest
         when String.equal (String.lowercase_ascii (strip_toml_quotes top)) "providers" ->
         let pid = strip_toml_quotes pid in
         let pid_lc = String.lowercase_ascii pid in
         if not (String.equal pid_lc "")
         then (
           Hashtbl.replace ids pid_lc ();
           match rest, v with
           | [ leaf ], Keeper_toml_loader.Toml_string s ->
             let l = String.lowercase_ascii (strip_toml_quotes leaf) in
             let trimmed = String.trim s in
             if (String.equal l "display-name" || String.equal l "display_name")
                && not (String.equal trimmed "")
             then Hashtbl.replace names pid_lc trimmed
           | ( _
             , ( Keeper_toml_loader.Toml_string _
               | Keeper_toml_loader.Toml_int _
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
               | Keeper_toml_loader.Toml_local_time _ ) ) -> ())
       | _ -> ())
    doc;
  ids, names
;;

let collect_provider_ids_union (texts : string list) : (string, unit) Hashtbl.t =
  let union : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun text ->
       if not (String.equal (String.trim text) "")
       then (
         match Keeper_toml_loader.parse_toml text with
         | Ok doc ->
           let ids, _ = collect_provider_catalog doc in
           Hashtbl.iter
             (fun pid () -> Hashtbl.replace union (String.lowercase_ascii pid) ())
             ids
         | Error _ -> ()))
    texts;
  union
;;

let classify_entity_metadata ~known_provider_ids ~provider_display_names ~table ~key =
  let segs = split_dotted_key_segments table |> List.map strip_toml_quotes in
  let provider_title pid =
    match Hashtbl.find_opt provider_display_names (String.lowercase_ascii pid) with
    | Some title -> title
    | None -> title_case_leaf pid
  in
  let entity_group, entity_title, sub_group =
    match segs with
    | "providers" :: pid :: rest when not (String.equal pid "") ->
      let sub =
        match rest with
        | [] -> None
        | sub_name :: _ -> Some (String.lowercase_ascii sub_name)
      in
      "provider:" ^ pid, provider_title pid, sub
    | pid :: _ when known_provider_mem known_provider_ids (String.lowercase_ascii pid) ->
      "provider:" ^ pid, provider_title pid, Some "model_bindings"
    | "models" :: mid :: rest when not (String.equal mid "") ->
      let sub =
        match rest with
        | [] -> None
        | sub_name :: _ -> Some (String.lowercase_ascii sub_name)
      in
      "model:" ^ mid, mid, sub
    | "runtime" :: "lanes" :: lid :: _ when not (String.equal lid "") ->
      "lane:" ^ lid, lid, None
    | "runtime" :: "exact_output_lanes" :: lid :: _ when not (String.equal lid "") ->
      "exact_lane:" ^ lid, "Exact: " ^ lid, None
    | "runtime" :: "addon_exact_lanes" :: lid :: _ when not (String.equal lid "") ->
      "addon_lane:" ^ lid, "Addon: " ^ lid, None
    | "runtime" :: "assignments" :: _ ->
      "runtime:assignments", "Keeper Assignments", None
    | "runtime" :: _ -> "runtime:default", "Default Routing", None
    | "fusion" :: _ -> "fusion", "Fusion", None
    | "exec" :: "ssh" :: ("pools" | "endpoints") :: pool :: _
      when not (String.equal pool "") ->
      "ssh_pool:" ^ pool, "SSH: " ^ pool, None
    | "exec" :: "ssh" :: _ -> "ssh:global", "SSH Global", None
    | "sandbox" :: _ -> "sandbox", "Sandbox", None
    | "voice" :: _ -> "voice", "Voice TTS/STT", None
    | "slack" :: _ -> "slack", "Slack", None
    | "discord" :: _ -> "discord", "Discord", None
    | "telegram" :: _ -> "telegram", "Telegram", None
    | "imessage" :: _ -> "imessage", "iMessage", None
    | "browser" :: _ -> "browser", "Browser", None
    | "candle" :: _ -> "candle", "Candle Economy", None
    | "typesafeai" :: _ -> "typesafeai", "TypeSafeAI", None
    | "web_search" :: _ -> "web_search", "Web Search", None
    | "skills" :: _ -> "skills", "Skills", None
    | "repositories" :: _ -> "repositories", "Repositories", None
    | "tui" :: _ -> "tui", "TUI & Display", None
    | "turn" :: _ -> "turn", "Keeper Turns", None
    | "wire_capture" :: _ -> "wire_capture", "Wire Capture", None
    | "otel" :: _ -> "otel", "OpenTelemetry", None
    | "metrics" :: _ -> "metrics", "Metrics", None
    | top :: _ ->
      if not (String.equal top "")
      then "section:" ^ top, title_case_leaf top, None
      else "section:general", "General", None
    | [] ->
      let prefix =
        match String.index_opt key '_' with
        | Some i when i > 0 -> String.sub key 0 i
        | Some _ | None -> "general"
      in
      "section:" ^ String.lowercase_ascii prefix, "General", None
  in
  let label = human_leaf_label_en ~table ~key in
  label, entity_group, entity_title, sub_group
;;

let runtime_schema_json ~now ~base_path =
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let file_exists = Sys.file_exists runtime_path in
  let raw_res =
    if not file_exists
    then Ok ""
    else (
      match Fs_compat.load_file runtime_path with
      | content -> Ok content
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception Sys_error msg -> Error msg)
  in
  match raw_res with
  | Error msg -> error_result Env.Store_unavailable ("runtime.toml read failed: " ^ msg)
  | Ok raw_text ->
    let file_sha256 = Env.sha256_hex raw_text in
    let doc_res =
      if String.equal (String.trim raw_text) ""
      then Ok []
      else Keeper_toml_loader.parse_toml raw_text
    in
    (match doc_res with
     | Error detail ->
       error_result
         Env.Validation_failed
         ("runtime.toml parse failed: " ^ detail)
     | Ok doc ->
       let known_provider_ids, provider_display_names = collect_provider_catalog doc in
       let by_cat : (config_category, Yojson.Safe.t list) Hashtbl.t = Hashtbl.create 8 in
    List.iter (fun c -> Hashtbl.replace by_cat c []) all_config_categories;
    let push cat field_json =
      let prev =
        match Hashtbl.find_opt by_cat cat with
        | Some lst -> lst
        | None -> []
      in
      Hashtbl.replace by_cat cat (field_json :: prev)
    in
    let entity_meta_fields ~table ~key =
      let label, entity_group, entity_title, sub_group =
        classify_entity_metadata ~known_provider_ids ~provider_display_names ~table ~key
      in
      [ "label", `String label
      ; "entity_group", `String entity_group
      ; "entity_title", `String entity_title
      ; "sub_group", Json_util.string_opt_to_json sub_group
      ]
    in
    (* 1. Project runtime routing & failover fields in Cat_routing_failover *)
    let runtime_default_val = List.assoc_opt "runtime.default" doc in
    push
      Cat_routing_failover
      (`Assoc
        ([ "table", `String "runtime"
         ; "key", `String "default"
         ; "full_key", `String "runtime.default"
         ; ( "current_value"
           , match runtime_default_val with
             | Some v -> toml_value_to_json ~secret:false v
             | None -> `Null )
         ; "default_value", `Null
         ; ( "provenance"
           , `String
               (provenance_to_string
                  (if Option.is_some runtime_default_val then Prov_project else Prov_default)) )
         ; "reload_scope", `String (reload_scope_to_string Hot_reload)
         ; "secret", `Bool false
         ; "writable", `Bool true
         ; "description", `String "Default runtime or failover lane for unassigned Keepers"
         ]
         @ Config_field_kind.(wire_members Line)
         @ entity_meta_fields ~table:"runtime" ~key:"default"));
    let vision_reader_val = List.assoc_opt "runtime.media.vision_reader" doc in
    push
      Cat_routing_failover
      (`Assoc
        ([ "table", `String "runtime.media"
         ; "key", `String "vision_reader"
         ; "full_key", `String "runtime.media.vision_reader"
         ; ( "current_value"
           , match vision_reader_val with
             | Some v -> toml_value_to_json ~secret:false v
             | None -> `Null )
         ; "default_value", `Null
         ; ( "provenance"
           , `String
               (provenance_to_string
                  (if Option.is_some vision_reader_val then Prov_project else Prov_default)) )
         ; "reload_scope", `String (reload_scope_to_string Hot_reload)
         ; "secret", `Bool false
         ; "writable", `Bool true
         ; ( "description"
           , `String
               "Optional vision-reader runtime override when the active runtime cannot inspect images natively" )
         ]
         @ Config_field_kind.(wire_members Line)
         @ entity_meta_fields ~table:"runtime.media" ~key:"vision_reader"));
    let image_generator_val = List.assoc_opt "runtime.media.image_generator" doc in
    push
      Cat_routing_failover
      (`Assoc
        ([ "table", `String "runtime.media"
         ; "key", `String "image_generator"
         ; "full_key", `String "runtime.media.image_generator"
         ; ( "current_value"
           , match image_generator_val with
             | Some v -> toml_value_to_json ~secret:false v
             | None -> `Null )
         ; "default_value", `Null
         ; ( "provenance"
           , `String
               (provenance_to_string
                  (if Option.is_some image_generator_val then Prov_project else Prov_default)) )
         ; "reload_scope", `String (reload_scope_to_string Hot_reload)
         ; "secret", `Bool false
         ; "writable", `Bool true
         ; ( "description"
           , `String
               "Optional image-generator runtime override when the active runtime does not generate images natively" )
         ]
         @ Config_field_kind.(wire_members Line)
         @ entity_meta_fields ~table:"runtime.media" ~key:"image_generator"));
    (* 1b. Project connector runtime fields in Cat_economy_connectors so they
       always appear in Settings even when absent from runtime.toml. *)
    let push_explicit_runtime_field
          ?env_knob
          ?parse_env
          ?redact_value
          ~cat ~table ~key ~kind ~default_json ~reload ~description ()
      =
      let full_key = table ^ "." ^ key in
      let current_opt = List.assoc_opt full_key doc in
      let apply_redact v =
        match redact_value with
        | Some f -> f v
        | None -> v
      in
      let env_name_opt = Option.map Env_setting.String_opt_knob.env_name env_knob in
      let env_value_opt =
        match env_knob with
        | None -> None
        | Some knob ->
          let raw_opt =
            match Env_setting.String_opt_knob.get knob with
            | Some _ as v -> v
            | None ->
              Config_boot_overrides.get_opt (Env_setting.String_opt_knob.env_name knob)
              |> Env_config_core.trim_opt
          in
          Option.map
            (fun raw ->
               match parse_env with
               | Some f -> f raw
               | None -> `String raw)
            raw_opt
      in
      let current_value, prov =
        match current_opt with
        | Some v -> apply_redact (toml_value_to_json ~secret:false v), Prov_project
        | None ->
          (match env_value_opt with
           | Some ev -> apply_redact ev, Prov_env_override
           | None -> default_json, Prov_default)
      in
      let env_fields =
        match env_name_opt with
        | Some name -> [ "env", `String name ]
        | None -> []
      in
      push
        cat
        (`Assoc
          ([ "table", `String table
           ; "key", `String key
           ; "full_key", `String full_key
           ; "current_value", current_value
           ; "default_value", default_json
           ; "provenance", `String (provenance_to_string prov)
           ; "reload_scope", `String (reload_scope_to_string reload)
           ; "secret", `Bool false
           ; "writable", `Bool true
           ; "description", `String description
           ]
           @ env_fields
           @ Config_field_kind.wire_members kind
           @ entity_meta_fields ~table ~key))
    in
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"slack"
      ~key:"enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool true)
      ~reload:Hot_reload
      ~description:
        "Enable or disable the Slack connector (Socket Mode & per-Keeper dedicated apps). Applies immediately without restarting the server."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"slack"
      ~key:"trigger_policy"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "mention_or_thread")
      ~reload:Hot_reload
      ~description:
        "When Slack bots reply: mention_or_thread, mention_only, all, or user_only:<USER_ID>."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"slack"
      ~key:"poll_enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool false)
      ~reload:Restart_required
      ~description:
        "Enable the legacy Slack polling lane fallback (requires server restart)."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"slack"
      ~key:"poll_interval_sec"
      ~kind:(Config_field_kind.Integer { min_inclusive = Some 60; max_inclusive = None })
      ~default_json:(`Int 900)
      ~reload:Restart_required
      ~description:
        "Polling interval in seconds when slack.poll_enabled is true (minimum 60, default 900)."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"discord"
      ~key:"enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool true)
      ~reload:Hot_reload
      ~description:
        "Enable or disable the Discord connector. Applies immediately without restarting the server."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"discord"
      ~key:"trigger_policy"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "mention_or_thread")
      ~reload:Hot_reload
      ~description:
        "When Discord bot replies: mention_or_thread, mention_only, all, or user_only:<USER_ID>."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"telegram"
      ~key:"enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool true)
      ~reload:Hot_reload
      ~description:
        "Enable or disable the Telegram connector. Applies immediately without restarting the server."
      ();
    push_explicit_runtime_field
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool true)
      ~reload:Hot_reload
      ~description:
        "Enable or disable the iMessage connector. Applies immediately without restarting the server."
      ();
    push_explicit_runtime_field
      ~env_knob:Env_setting.String_opt_knob.Imessage_reply_mode
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"reply_mode"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "")
      ~reload:Hot_reload
      ~description:
        "iMessage reply routing mode: self-chat (default when blank) or source-chat."
      ();
    push_explicit_runtime_field
      ~env_knob:Env_setting.String_opt_knob.Imessage_poll_interval_sec
      ~parse_env:(fun raw ->
        match float_of_string_opt (String.trim raw) with
        | Some seconds when Float.is_finite seconds -> `Float seconds
        | Some _ | None -> `String raw)
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"poll_interval_sec"
      ~kind:
        (Config_field_kind.Float
           { min_inclusive = Some 0.5; min_exclusive = None; max_inclusive = Some 300.0 })
      ~default_json:(`Float 2.0)
      ~reload:Hot_reload
      ~description:
        "iMessage chat.db poll interval in seconds (0.5 to 300.0, default 2.0)."
      ();
    push_explicit_runtime_field
      ~env_knob:Env_setting.String_opt_knob.Imessage_chat_db_path
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"chat_db_path"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "")
      ~reload:Hot_reload
      ~description:
        "Optional override path to Messages.app chat.db (blank uses $HOME/Library/Messages/chat.db)."
      ();
    push_explicit_runtime_field
      ~env_knob:Env_setting.String_opt_knob.Imessage_self_chat_guid
      ~redact_value:(function
        | `String s when not (String.equal (String.trim s) "") ->
          `String (Imessage_chat_db.redact_chat_guid s)
        | other -> other)
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"self_chat_guid"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "")
      ~reload:Hot_reload
      ~description:
        "Optional explicit note-to-self chat GUID for self-chat mode (blank auto-resolves from chat.db). Displayed masked."
      ();
    push_explicit_runtime_field
      ~env_knob:Env_setting.String_opt_knob.Imessage_cursor_path
      ~cat:Cat_economy_connectors
      ~table:"imessage"
      ~key:"cursor_path"
      ~kind:Config_field_kind.Line
      ~default_json:(`String "")
      ~reload:Hot_reload
      ~description:
        "Optional override path for the durable iMessage ROWID cursor JSON file."
      ();
    (* 2. Project every Keeper_runtime_setting_registry row exhaustively across categories *)
    List.iter
      (fun (row : Registry.setting) ->
         let cat = category_of_registry_category row.category in
         let toml_key_opt = Registry.toml_key_opt row in
         let full_key = Option.value toml_key_opt ~default:row.env_name in
         let table, key = split_table_key full_key in
         let is_cred =
           match row.effective with
           | Registry.Credential_presence -> true
           | Registry.Reader _ -> is_secret_key full_key || is_secret_key row.env_name
         in
         let configured_opt = Option.bind toml_key_opt (fun k -> List.assoc_opt k doc) in
         (* The live getter can still see the file loaded at boot. Only
            a real environment override takes precedence over the edited file. *)
         let env_set =
           Registry.reads_process_env row
           && Config_boot_overrides.source row.env_name = Config_boot_overrides.Env
           && (not is_cred
               || Option.is_some (Env_config_core.trim_opt (Sys.getenv_opt row.env_name)))
         in
         let prov =
           if env_set
           then Prov_env_override
           else if Option.is_some configured_opt
           then Prov_project
           else Prov_default
         in
         let current_json =
           if is_cred
           then (
             let configured = env_set || Option.is_some configured_opt in
             let source =
               if env_set
               then "env:" ^ row.env_name
               else if Option.is_some configured_opt
               then "inline_redacted"
               else "unset"
             in
             secret_state_json ~configured ~source)
           else if env_set
           then (
             match Registry.effective_value row with
             | eff -> effective_value_to_json row eff
             | exception Env_config_core.Config_error _ -> `Null)
           else (
             match configured_opt with
             | Some v -> toml_value_to_json ~secret:false v
             | None when Option.is_some toml_key_opt
                         && Option.is_some (Config_boot_overrides.get_typed_opt row.env_name) ->
               (* Removing a key resets the editor, even before a restart. *)
               effective_value_to_json row (Registry.default_display row)
             | None ->
               (match Registry.effective_value row with
                | eff -> effective_value_to_json row eff
                | exception Env_config_core.Config_error _ -> `Null))
         in
         let kind =
           if is_cred then Config_field_kind.Secret else registry_row_kind row
         in
         let writable = Option.is_some toml_key_opt in
         (* The file is applied once, when the server starts, so a value a
            registry row reads from it takes effect on restart. *)
         let r_scope = Restart_required in
         push
           cat
           (`Assoc
             ([ "table", `String table
              ; "key", `String key
              ; "full_key", `String full_key
              ; "env", `String row.env_name
              ; "current_value", current_json
              ; "default_value", (if is_cred then `Null else `String (Registry.default_display row))
              ; "provenance", `String (provenance_to_string prov)
              ; "reload_scope", `String (reload_scope_to_string r_scope)
              ; "secret", `Bool is_cred
              ; "writable", `Bool writable
              ; "description", `String row.description
              ]
              @ Config_field_kind.wire_members kind
              @ entity_meta_fields ~table ~key)))
      Registry.all;
    (* 3. Project any additional top-level/provider secret or custom keys in doc with redaction *)
    let known_keys = Hashtbl.create 128 in
    Hashtbl.replace known_keys "runtime.default" ();
    Hashtbl.replace known_keys "runtime.media.vision_reader" ();
    Hashtbl.replace known_keys "runtime.media.image_generator" ();
    Hashtbl.replace known_keys "slack.enabled" ();
    Hashtbl.replace known_keys "slack.trigger_policy" ();
    Hashtbl.replace known_keys "slack.poll_enabled" ();
    Hashtbl.replace known_keys "slack.poll_interval_sec" ();
    Hashtbl.replace known_keys "discord.enabled" ();
    Hashtbl.replace known_keys "discord.trigger_policy" ();
    Hashtbl.replace known_keys "telegram.enabled" ();
    Hashtbl.replace known_keys "imessage.enabled" ();
    Hashtbl.replace known_keys "imessage.reply_mode" ();
    Hashtbl.replace known_keys "imessage.poll_interval_sec" ();
    Hashtbl.replace known_keys "imessage.chat_db_path" ();
    Hashtbl.replace known_keys "imessage.self_chat_guid" ();
    Hashtbl.replace known_keys "imessage.cursor_path" ();
    List.iter
      (fun row ->
         Option.iter (fun k -> Hashtbl.replace known_keys k ()) (Registry.toml_key_opt row))
      Registry.all;
    let cache_retention_kind =
      Config_field_kind.enum_of_choices_or_invalid "cache_retention"
        (List.map Runtime_schema.cache_retention_to_string Runtime_schema.all_of_cache_retention)
    in
    List.iter
      (fun (full_key, toml_v) ->
         if not (Hashtbl.mem known_keys full_key)
         then (
           Hashtbl.replace known_keys full_key ();
           let table, key = split_table_key full_key in
           let sec = is_secret_key full_key in
           let cat =
             if is_routing_failover_key full_key
             then Cat_routing_failover
             else if String.starts_with ~prefix:"exec.ssh" full_key
                     || String.starts_with ~prefix:"sandbox" full_key
             then Cat_sandbox_infra
             else if String.starts_with ~prefix:"voice" full_key
                     || String.starts_with ~prefix:"slack." full_key
                     || String.starts_with ~prefix:"discord." full_key
                     || String.starts_with ~prefix:"telegram." full_key
                     || String.starts_with ~prefix:"imessage." full_key
                     || String.starts_with ~prefix:"browser." full_key
             then Cat_economy_connectors
             else if String.starts_with ~prefix:"memory" full_key
                     || String.starts_with ~prefix:"candle" full_key
                     || String.starts_with ~prefix:"board" full_key
                     || String.starts_with ~prefix:"typesafeai." full_key
                     || String.starts_with ~prefix:"web_search." full_key
                     || String.starts_with ~prefix:"skills." full_key
                     || String.starts_with ~prefix:"repositories." full_key
             then Cat_memory_knowledge
             else if String.starts_with ~prefix:"turn." full_key
             then Cat_keepers_autonomy
             else if String.starts_with ~prefix:"tui." full_key
                     || String.starts_with ~prefix:"wire_capture." full_key
                     || String.starts_with ~prefix:"otel" full_key
                     || String.starts_with ~prefix:"metrics" full_key
             then Cat_observability_ops
             else Cat_runtime_providers
           in
           let is_cache_retention =
             String.equal (String.lowercase_ascii (strip_toml_quotes key)) "cache-retention"
           in
           let kind =
             if sec
             then Config_field_kind.Secret
             else if is_cache_retention
             then cache_retention_kind
             else (
               match toml_v with
               | Keeper_toml_loader.Toml_bool _ -> Config_field_kind.Boolean
               | Keeper_toml_loader.Toml_int _ ->
                 Config_field_kind.Integer { min_inclusive = None; max_inclusive = None }
               | Keeper_toml_loader.Toml_float _ ->
                 Config_field_kind.Float
                   { min_inclusive = None; min_exclusive = None; max_inclusive = None }
               | Keeper_toml_loader.Toml_string _ -> Config_field_kind.Line
               | Keeper_toml_loader.Toml_string_array _ -> Config_field_kind.String_list
               | Keeper_toml_loader.Toml_array _
               | Keeper_toml_loader.Toml_table _
               | Keeper_toml_loader.Toml_inline_table _
               | Keeper_toml_loader.Toml_table_array _
               | Keeper_toml_loader.Toml_offset_datetime _
               | Keeper_toml_loader.Toml_local_datetime _
               | Keeper_toml_loader.Toml_local_date _
               | Keeper_toml_loader.Toml_local_time _ -> Config_field_kind.Structured)
           in
           let r_scope =
             classify_runtime_key_reload_scope ~known_provider_ids full_key
           in
           push
             cat
             (`Assoc
               ([ "table", `String table
                ; "key", `String key
                ; "full_key", `String full_key
                ; "current_value", toml_value_to_json ~secret:sec toml_v
                ; "default_value", `Null
                ; "provenance", `String (provenance_to_string Prov_project)
                ; "reload_scope", `String (reload_scope_to_string r_scope)
                ; "secret", `Bool sec
                ; "writable", `Bool (kind_is_writable kind)
                ; "description", `String ("Declared runtime.toml key " ^ full_key)
                ]
                @ Config_field_kind.wire_members kind
                @ entity_meta_fields ~table ~key))))
      doc;
    (* 4. Expose optional runtime schema descriptors for declared providers, models, and bindings
       so Settings/TUI operators can discover and edit cache-retention, explicit-context-cache-ttl-s,
       store, and efforts even when omitted from runtime.toml (including empty binding tables). *)
    let seen_providers : (string, unit) Hashtbl.t = Hashtbl.create 16 in
    let seen_models : (string, unit) Hashtbl.t = Hashtbl.create 16 in
    let seen_bindings : (string * string, unit) Hashtbl.t = Hashtbl.create 32 in
    let provider_order = ref [] in
    let model_order = ref [] in
    let binding_order = ref [] in
    let add_provider pid =
      if (not (String.equal pid "")) && not (Hashtbl.mem seen_providers pid)
      then (
        Hashtbl.replace seen_providers pid ();
        provider_order := pid :: !provider_order)
    in
    let add_model mid =
      if (not (String.equal mid "")) && not (Hashtbl.mem seen_models mid)
      then (
        Hashtbl.replace seen_models mid ();
        model_order := mid :: !model_order)
    in
    let add_binding pid mid =
      let pair = pid, mid in
      if (not (String.equal pid ""))
         && (not (String.equal mid ""))
         && not (Hashtbl.mem seen_bindings pair)
      then (
        Hashtbl.replace seen_bindings pair ();
        binding_order := pair :: !binding_order)
    in
    (match Runtime_toml.parse_string raw_text with
     | Ok cfg ->
       List.iter (fun (p : Runtime_schema.provider) -> add_provider p.id) cfg.providers;
       List.iter (fun (m : Runtime_schema.model_spec) -> add_model m.id) cfg.models;
       List.iter
         (fun (b : Runtime_schema.binding) -> add_binding b.provider_id b.model_id)
         cfg.bindings
     | Error _ -> ());
    List.iter
      (fun (full_key, _) ->
         let table, _ = split_table_key full_key in
         let segs = split_dotted_key_segments table |> List.map strip_toml_quotes in
         match segs with
         | "providers" :: pid :: _ -> add_provider pid
         | "models" :: mid :: _ -> add_model mid
         | [ pid; mid ]
           when known_provider_mem known_provider_ids (String.lowercase_ascii pid) ->
           add_binding pid mid
         | _ -> ())
      doc;
    let push_optional_descriptor ~table ~key ~kind ~description () =
      let full_key = table ^ "." ^ key in
      if not (Hashtbl.mem known_keys full_key)
      then (
        Hashtbl.replace known_keys full_key ();
        push
          Cat_runtime_providers
          (`Assoc
            ([ "table", `String table
             ; "key", `String key
             ; "full_key", `String full_key
             ; "current_value", `Null
             ; "default_value", `Null
             ; "provenance", `String (provenance_to_string Prov_default)
             ; "reload_scope", `String (reload_scope_to_string Hot_reload)
             ; "secret", `Bool false
             ; "writable", `Bool true
             ; "description", `String description
             ]
             @ Config_field_kind.wire_members kind
             @ entity_meta_fields ~table ~key)))
    in
    let positive_int =
      Config_field_kind.Integer { min_inclusive = Some 1; max_inclusive = None }
    in
    List.iter
      (fun pid ->
         let table = "providers." ^ Toml_line_editor.render_key pid in
         push_optional_descriptor
           ~table
           ~key:Runtime_schema.store_key
           ~kind:Config_field_kind.Boolean
           ~description:"Enable server-side response storage (OpenAI Responses API)"
           ();
         push_optional_descriptor
           ~table
           ~key:Runtime_schema.explicit_context_cache_ttl_s_key
           ~kind:positive_int
           ~description:"Provider-level explicit context cache TTL in seconds"
           ())
      (List.rev !provider_order);
    List.iter
      (fun mid ->
         let table = "models." ^ Toml_line_editor.render_key mid in
         push_optional_descriptor
           ~table
           ~key:Runtime_schema.explicit_context_cache_ttl_s_key
           ~kind:positive_int
           ~description:"Model-level explicit context cache TTL in seconds"
           ();
         push_optional_descriptor
           ~table
           ~key:"efforts"
           ~kind:Config_field_kind.String_list
           ~description:"Parameterized reasoning effort variants expanded into <id>@<effort> runtimes"
           ())
      (List.rev !model_order);
    List.iter
      (fun (pid, mid) ->
         let table =
           Toml_line_editor.render_key pid ^ "." ^ Toml_line_editor.render_key mid
         in
         push_optional_descriptor
           ~table
           ~key:"cache-retention"
           ~kind:cache_retention_kind
           ~description:"Prompt cache retention tier (5m | 1h | in_memory | 24h)"
           ();
         push_optional_descriptor
           ~table
           ~key:"efforts"
           ~kind:Config_field_kind.String_list
           ~description:"Parameterized reasoning effort variants for this provider binding"
           ())
      (List.rev !binding_order);
    let categories_json =
      List.map
        (fun cat ->
           let fields =
             match Hashtbl.find_opt by_cat cat with
             | Some lst -> List.rev lst
             | None -> []
           in
           `Assoc
             [ "id", `String (config_category_to_string cat)
             ; "title", `String (config_category_title cat)
             ; "field_count", `Int (List.length fields)
             ; "fields", `List fields
             ])
        all_config_categories
    in
    let data =
      `Assoc
        [ "target", `String "runtime"
        ; "file_exists", `Bool file_exists
        ; "file_sha256", `String file_sha256
        ; "categories", `List categories_json
        ]
    in
    Ok (Env.ok ~now data))
;;

let read_keeper_runtime_assignment_context ~base_path ~keeper_name_opt =
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if not (Sys.file_exists runtime_path)
  then None, []
  else (
    match Fs_compat.load_file runtime_path with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception Sys_error _ -> None, []
    | raw ->
      let assigned_runtime_opt =
        match keeper_name_opt, Keeper_toml_loader.parse_toml raw with
        | Some name, Ok doc ->
          (match List.assoc_opt ("runtime.assignments." ^ name) doc with
           | Some (Keeper_toml_loader.Toml_string s) ->
             let trimmed = String.trim s in
             if String.equal trimmed "" then None else Some trimmed
           | Some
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
           | None -> None)
        | None, _ | Some _, Error _ -> None
      in
      let runtime_choices =
        match Runtime_toml.parse_string raw with
        | Error _ -> []
        | Ok cfg ->
          let lane_ids =
            List.map (fun (l : Runtime_schema.lane_decl) -> l.id) cfg.lane_decls
          in
          let binding_ids =
            List.filter_map
              (fun (b : Runtime_schema.binding) ->
                 if b.enabled then Some (Runtime_schema.binding_key b) else None)
              cfg.bindings
          in
          let base = lane_ids @ binding_ids in
          let with_assigned =
            match assigned_runtime_opt with
            | Some cur when not (List.mem cur base) -> cur :: base
            | Some _ | None -> base
          in
          let seen = Hashtbl.create 32 in
          List.filter
            (fun id ->
               if Hashtbl.mem seen id
               then false
               else (
                 Hashtbl.replace seen id ();
                 true))
            with_assigned
      in
      assigned_runtime_opt, runtime_choices)
;;

let keeper_schema_fields ~doc ~is_create ~assigned_runtime_opt ~runtime_choices =
  let lookup full_key = List.assoc_opt full_key doc in
  let prov_of full_key =
    if is_create
    then Prov_default
    else if Option.is_some (lookup full_key)
    then Prov_keeper
    else Prov_default
  in
  let field ~cat ~table ~key ~kind ?(writable = true) ~default_json ~reload ~secret ~description () =
    let full_key = table ^ "." ^ key in
    let current_json =
      match lookup full_key with
      | Some v -> toml_value_to_json ~secret v
      | None ->
        if secret
        then secret_state_json ~configured:false ~source:"unset"
        else default_json
    in
    ( cat
    , `Assoc
        ([ "table", `String table
         ; "key", `String key
         ; "full_key", `String full_key
         ; "current_value", current_json
         ; "default_value", (if secret then `Null else default_json)
         ; "provenance", `String (provenance_to_string (prov_of full_key))
         ; "reload_scope", `String (reload_scope_to_string reload)
         ; "secret", `Bool secret
         ; "writable", `Bool writable
         ; "description", `String description
         ]
         @ Config_field_kind.wire_members kind) )
  in
  let activation_enums =
    List.map Keeper_activation_mode.to_string Keeper_activation_mode.all
  in
  let sandbox_enums = Sandbox_profile.valid_sandbox_profile_strings in
  let network_enums = Sandbox_profile.valid_network_mode_strings in
  let microvm_enums = Keeper_microvm_backend.valid_strings in
  let runtime_assignment_field =
    let prov =
      if is_create || Option.is_none assigned_runtime_opt
      then Prov_default
      else Prov_project
    in
    ( Cat_runtime_providers
    , `Assoc
        ([ "table", `String "runtime.assignments"
         ; "key", `String "runtime"
         ; "full_key", `String "runtime.assignments.runtime"
         ; "current_value", Json_util.string_opt_to_json assigned_runtime_opt
         ; "default_value", `Null
         ; "provenance", `String (provenance_to_string prov)
         ; "reload_scope", `String (reload_scope_to_string Next_turn)
         ; "secret", `Bool false
         ; "writable", `Bool true
         ; ( "description"
           , `String
               "Assigned runtime or failover lane stored in runtime.toml [runtime.assignments]" )
         ]
         @ (match Config_field_kind.runtime_target_of_choices runtime_choices with
           | Some kind -> Config_field_kind.wire_members kind
           | None -> Config_field_kind.wire_members Config_field_kind.Line) ) )
  in
  [ field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"name"
      ~kind:Config_field_kind.Line
      ~writable:is_create
      ~default_json:`Null
      ~reload:Restart_required
      ~secret:false
      ~description:"Canonical Keeper identifier matching filename <name>.toml"
      ()
  ; runtime_assignment_field
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"group"
      ~kind:Config_field_kind.Line
      ~writable:true
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Group id: the file name of groups/<id>.toml in the config directory. The group file has to exist; blank removes the Keeper from its group"
      ()
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"activation_mode"
      ~kind:(Config_field_kind.enum_of_choices_or_invalid "activation_mode" activation_enums)
      ~default_json:(`String (Keeper_activation_mode.to_string Keeper_activation_mode.default))
      ~reload:Next_turn
      ~secret:false
      ~description:"Owner activation and initiative policy"
      ()
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"instructions"
      ~kind:Config_field_kind.Text
      ~default_json:(`String "")
      ~reload:Next_turn
      ~secret:false
      ~description:"Per-Keeper system instructions appended to the shared Keeper prompt"
      ()
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"mention_targets"
      ~kind:Config_field_kind.String_list
      ~default_json:(`List [])
      ~reload:Next_turn
      ~secret:false
      ~description:"Aliases and @mention targets this Keeper responds to"
      ()
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper"
      ~key:"board_interests"
      ~kind:Config_field_kind.String_list
      ~default_json:(`List [])
      ~reload:Next_turn
      ~secret:false
      ~description:"Board topics/hearths this Keeper subscribes to"
      ()
  ; field
      ~cat:Cat_runtime_providers
      ~table:"keeper"
      ~key:"max_context_override"
      ~kind:(Config_field_kind.Integer { min_inclusive = None; max_inclusive = None })
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Optional context window token override for this Keeper"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper"
      ~key:"sandbox_profile"
      ~kind:(Config_field_kind.enum_of_choices_or_invalid "sandbox_profile" sandbox_enums)
      ~default_json:(`String (Sandbox_profile.sandbox_profile_to_string Sandbox_profile.Docker))
      ~reload:Next_turn
      ~secret:false
      ~description:"Execution isolation backend (docker | microvm | remote_ssh)"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper"
      ~key:"network_mode"
      ~kind:(Config_field_kind.enum_of_choices_or_invalid "network_mode" network_enums)
      ~default_json:(`String (Sandbox_profile.network_mode_to_string Sandbox_profile.Network_none))
      ~reload:Next_turn
      ~secret:false
      ~description:"Sandbox outbound network boundary (none | inherit | policy)"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper"
      ~key:"sandbox_image"
      ~kind:Config_field_kind.Line
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Container or microVM image reference"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper"
      ~key:"microvm_backend"
      ~kind:(Config_field_kind.enum_of_choices_or_invalid "microvm_backend" microvm_enums)
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Hypervisor runtime for microvm profile (apple_container | microsandbox | nerdctl_kata)"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper"
      ~key:"remote_endpoint"
      ~kind:Config_field_kind.Line
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Named SSH endpoint from runtime.toml [exec.ssh.endpoints.<name>]"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper.tools"
      ~key:"native"
      ~kind:(Config_field_kind.enum_of_choices_or_invalid "keeper.tools.native" Runtime_native_tools.valid_posture_strings)
      ~default_json:`Null
      ~reload:Next_turn
      ~secret:false
      ~description:"Built-in official CLI native-tool posture (none | read | full)"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper.tools"
      ~key:"masc_enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool true)
      ~reload:Next_turn
      ~secret:false
      ~description:"Expose MASC workspace tools to this Keeper"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper.tools"
      ~key:"deny"
      ~kind:Config_field_kind.String_list
      ~default_json:(`List [])
      ~reload:Next_turn
      ~secret:false
      ~description:"Model-visible built-in tool names denied for this Keeper"
      ()
  ; field
      ~cat:Cat_sandbox_infra
      ~table:"keeper.tools"
      ~key:"attached_allow"
      ~kind:Config_field_kind.String_list
      ~default_json:(`List [])
      ~reload:Next_turn
      ~secret:false
      ~description:"Explicitly allowed attached connector/addon tools for this Keeper"
      ()
  ; field
      ~cat:Cat_keepers_autonomy
      ~table:"keeper.skills"
      ~key:"names"
      ~kind:Config_field_kind.String_list
      ~default_json:(`List [])
      ~reload:Next_turn
      ~secret:false
      ~description:"Ordered skill package names loaded into this Keeper's context"
      ()
  ; field
      ~cat:Cat_economy_connectors
      ~table:"keeper"
      ~key:"voice_always_allow"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool false)
      ~reload:Hot_reload
      ~secret:false
      ~description:"Allow voice bridge calls without per-turn confirmation"
      ()
  ; field
      ~cat:Cat_observability_ops
      ~table:"keeper"
      ~key:"telemetry_feedback_enabled"
      ~kind:Config_field_kind.Boolean
      ~default_json:(`Bool false)
      ~reload:Next_turn
      ~secret:false
      ~description:"Include recent tool/turn telemetry summary in Keeper context"
      ()
  ]
;;

let keeper_schema_json ~now ~base_path ~is_create ~keeper_name_opt =
  let path_opt =
    Option.map
      (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path)
      keeper_name_opt
  in
  let loaded_res =
    match path_opt with
    | None -> Ok (false, "", [])
    | Some path ->
      if not (Sys.file_exists path)
      then
        error_result
          Env.Not_found
          (Printf.sprintf
             "keeper config %S not found"
             (Option.value ~default:"" keeper_name_opt))
      else (
        match Fs_compat.load_file path with
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception Sys_error msg ->
          error_result Env.Store_unavailable ("keeper config read failed: " ^ msg)
        | raw ->
          (match
             if String.equal (String.trim raw) ""
             then Ok []
             else Keeper_toml_loader.parse_toml raw
           with
           | Error detail ->
             error_result
               Env.Validation_failed
               (Printf.sprintf
                  "keeper config %s parse failed: %s"
                  (Filename.basename path)
                  detail)
           | Ok doc -> Ok (true, raw, doc)))
  in
  match loaded_res with
  | Error _ as err -> err
  | Ok (file_exists, raw_text, doc) ->
    let file_sha256 = Env.sha256_hex raw_text in
    let by_cat : (config_category, Yojson.Safe.t list) Hashtbl.t = Hashtbl.create 8 in
    List.iter (fun c -> Hashtbl.replace by_cat c []) all_config_categories;
    let assigned_runtime_opt, runtime_choices =
      read_keeper_runtime_assignment_context ~base_path ~keeper_name_opt
    in
    List.iter
      (fun (cat, fjson) ->
         let prev =
           match Hashtbl.find_opt by_cat cat with
           | Some lst -> lst
           | None -> []
         in
         Hashtbl.replace by_cat cat (fjson :: prev))
      (keeper_schema_fields ~doc ~is_create ~assigned_runtime_opt ~runtime_choices);
    let categories_json =
      List.map
        (fun cat ->
           let fields =
             match Hashtbl.find_opt by_cat cat with
             | Some lst -> List.rev lst
             | None -> []
           in
           `Assoc
             [ "id", `String (config_category_to_string cat)
             ; "title", `String (config_category_title cat)
             ; "field_count", `Int (List.length fields)
             ; "fields", `List fields
             ])
        all_config_categories
    in
    let target_label =
      match keeper_name_opt with
      | None -> "keeper_create"
      | Some name -> "keeper:" ^ name
    in
    let data =
      `Assoc
        [ "target", `String target_label
        ; "keeper", Json_util.string_opt_to_json keeper_name_opt
        ; "file_exists", `Bool file_exists
        ; "file_sha256", `String file_sha256
        ; "categories", `List categories_json
        ]
    in
    Ok (Env.ok ~now data)
;;

(* A group file is edited by its [[group]] header. One written with dotted keys
   or as an inline table has no header: the editor would open a second
   definition of the table, which TOML 1.0 forbids, and a removal would find
   no key and change nothing. The schema reports such a file as read-only and
   the patch refuses it by name. *)
let group_file_has_header text =
  String.split_on_char '\n' text |> List.exists (Toml_line_editor.is_table ~path:"group")
;;

(* RFC keeper-group D6: a group is read and edited through the same schema and
   PATCH path as a Keeper. The fields are the keys of the one group file that
   the Keeper prompt and the Patchbay load, so what is edited here is what they
   read. The file is read once, by the reader every group goes through, so the
   values and the revision the patch compares against are one state, and a
   file that reader refuses (a link, a directory, an unreadable file) is
   refused here too. *)
let group_schema_json ~now ~base_path ~id =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let not_found () =
    error_result Env.Not_found (Printf.sprintf "group config %s not found" id)
  in
  match Patchbay_first_class.validate_slug id with
  | Error _ -> not_found ()
  | Ok gid -> (
      match Keeper_group_config.read_one ~config_root ~id:gid with
      | Ok None -> not_found ()
      | Error err ->
        error_result
          Env.Store_unavailable
          (Printf.sprintf
             "group config %s read failed: %s"
             id
             (Keeper_group_config.read_error_to_string err))
      | Ok (Some raw) -> (
          match Keeper_group_config.parse_toml ~id:gid raw with
          | Error err ->
            error_result
              Env.Validation_failed
              (Printf.sprintf
                 "group config %s parse failed: %s"
                 id
                 (Keeper_group_config.read_error_to_string err))
          | Ok group ->
            (* A key the file holds is this workspace's own; one it leaves out
               is the reader's default, as an absent key of a Keeper file is. *)
            let present full_key =
              match Keeper_toml_loader.parse_toml raw with
              | Error _ -> false
              | Ok doc -> Option.is_some (List.assoc_opt full_key doc)
            in
            let writable = group_file_has_header raw in
            let field ?(table = "group") ~key ~kind ~description ~current_value () =
              let full_key = table ^ "." ^ key in
              `Assoc
                ([ "table", `String table
                 ; "key", `String key
                 ; "full_key", `String full_key
                 ; "current_value", current_value
                 ; "default_value", `Null
                 ; "provenance"
                 , `String
                     (provenance_to_string
                        (if present full_key then Prov_project else Prov_default))
                 ; "reload_scope", `String (reload_scope_to_string Next_turn)
                 ; "secret", `Bool false
                 ; "writable", `Bool writable
                 ; "description", `String description
                 ]
                @ Config_field_kind.wire_members kind)
            in
            let fields =
              [ field ~key:"name" ~kind:Config_field_kind.Line
                  ~description:"Group name, shown wherever the group is listed"
                  ~current_value:(`String group.Keeper_group_config.name) ()
              ; field ~key:"description" ~kind:Config_field_kind.Text
                  ~description:"What the group is for, in one line"
                  ~current_value:(`String group.Keeper_group_config.description) ()
              ; field ~key:"instructions" ~kind:Config_field_kind.Text
                  ~description:
                    "Instructions shared by every Keeper of the group. They follow each Keeper's own instructions in the system prompt"
                  ~current_value:(`String group.Keeper_group_config.instructions) ()
              ; field ~key:"goals" ~kind:Config_field_kind.String_list
                  ~description:"Goal ids the group works on"
                  ~current_value:
                    (`List
                       (List.map
                          (fun goal -> `String goal)
                          group.Keeper_group_config.goals))
                  ()
              ; field ~table:"requires" ~key:"identity"
                  ~kind:Config_field_kind.String_list
                  ~description:
                    "Identity services a member should be connected to (config/identity/<id>.toml ids). The group shows members that are not; nothing refuses them"
                  ~current_value:
                    (`List
                       (List.map
                          (fun id -> `String id)
                          group.Keeper_group_config.required_identities))
                  ()
              ]
            in
            let categories =
              [ `Assoc
                  [ "id", `String (config_category_to_string Cat_keepers_autonomy)
                  ; "title", `String (config_category_title Cat_keepers_autonomy)
                  ; "field_count", `Int (List.length fields)
                  ; "fields", `List fields
                  ] ]
            in
            Ok
              (Env.ok ~now
                 (`Assoc
                    [ "target", `String ("group:" ^ id)
                    ; "file_exists", `Bool true
                    ; "file_sha256", `String (Env.sha256_hex raw)
                    ; "categories", `List categories
                    ]))))
;;

let config_schema_json ?(now = Time_compat.now ()) ~base_path ~target () =
  match target with
  | Target_runtime -> runtime_schema_json ~now ~base_path
  | Target_group id -> group_schema_json ~now ~base_path ~id
  | Target_keeper name ->
    keeper_schema_json ~now ~base_path ~is_create:false ~keeper_name_opt:(Some name)
  | Target_keeper_create ->
    keeper_schema_json ~now ~base_path ~is_create:true ~keeper_name_opt:None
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
  let* () = validate_bool_key ~table:slack_table ~key:"poll_enabled" in
  let* () =
    if not (ops_touch_runtime_key ~ops [ "slack"; "poll_interval_sec" ])
    then Ok ()
    else (
      match Field_resolution.resolve_int toml [ slack_table; "poll_interval_sec" ] with
      | Field_resolution.Missing -> Ok ()
      | Field_resolution.Type_mismatch { expected; message; _ } ->
        Error (Printf.sprintf "slack.poll_interval_sec expected %s: %s" expected message)
      | Field_resolution.Present n when n >= 60 -> Ok ()
      | Field_resolution.Present n ->
        Error
          (Printf.sprintf
             "invalid slack.poll_interval_sec: must be an int >= 60 seconds, got %d"
             n))
  in
  let touched_any_imessage_config =
    ops_touch_runtime_key ~ops [ "imessage"; "reply_mode" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "poll_interval_sec" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "chat_db_path" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "self_chat_guid" ]
    || ops_touch_runtime_key ~ops [ "imessage"; "cursor_path" ]
  in
  let enabling_imessage =
    ops_touch_runtime_key ~ops [ imessage_table; "enabled" ]
    && Field_resolution.resolve_bool toml [ imessage_table; "enabled" ]
       <> Field_resolution.Present false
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
      let telegram_table = Runtime_toml_namespace.(key Telegram) in
      let imessage_table = Runtime_toml_namespace.(key Imessage) in
      let resolve_enabled table =
        match Field_resolution.resolve_bool toml [ table; "enabled" ] with
        | Field_resolution.Present false -> false
        | Field_resolution.Present true | Field_resolution.Missing -> true
        | Field_resolution.Type_mismatch _ -> false
      in
      if touched_slack_policy
      then (
        let policy =
          match Field_resolution.resolve_string toml [ slack_table; "trigger_policy" ] with
          | Field_resolution.Present raw ->
            let trimmed = String.trim raw in
            if String.equal trimmed ""
            then Some Server_slack_in_process_gateway.default_trigger_policy
            else (
              match Slack_gateway_state.parse_trigger_policy trimmed with
              | Ok parsed -> Some parsed
              | Error _ -> None)
          | Field_resolution.Missing ->
            Some Server_slack_in_process_gateway.default_trigger_policy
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
            then Some Server_discord_in_process_gateway.default_trigger_policy
            else (
              match Discord_gateway_state.parse_trigger_policy trimmed with
              | Ok parsed -> Some parsed
              | Error _ -> None)
          | Field_resolution.Missing ->
            Some Server_discord_in_process_gateway.default_trigger_policy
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
             ~commit_order ~enabled:(resolve_enabled slack_table) ());
      if touched_discord_enabled
      then
        record
          (Server_discord_in_process_gateway.set_enabled
             ~commit_order ~enabled:(resolve_enabled discord_table) ());
      if touched_telegram_enabled
      then
        record
          (Server_telegram_in_process_gateway.set_enabled
             ~commit_order ~enabled:(resolve_enabled telegram_table) ());
      if touched_imessage_enabled || touched_imessage_config
      then (
        if touched_imessage_enabled
        then (
          let enabled = resolve_enabled imessage_table in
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
                else Ok ()
              | Some (Keeper_toml_loader.Toml_string actual_name), None ->
                if Keeper_config.validate_name (String.trim actual_name)
                then Ok ()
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
            | Ok () ->
              (match Keeper_types_profile.profile_defaults_of_toml doc with
               | Error msg -> Error ("keeper profile validation failed: " ^ msg)
               | Ok defaults ->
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
    (match parsed with
     | Error (field, msg) -> error_result ~field Env.Validation_failed msg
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
             | (Target_keeper _ | Target_group _), false ->
               error_result Env.Not_found (Printf.sprintf "%s does not exist" target_label)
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
           let lock_dir = Config_dir_resolver.locks_dir ~base_path in
           (match Fs_compat.mkdir_p lock_dir with
            | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
            | exception exn ->
              error_result
                Env.Store_unavailable
                ("lock directory error: " ^ Printexc.to_string exn)
            | () ->
              let lock_path = Filename.concat lock_dir "config-patch.lock" in
              (match File_lock_eio.with_durable_lock ~lock_path run_patch with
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
