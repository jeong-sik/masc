module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Result.Syntax

type snapshot =
  { cfg : Candle_config.t
  ; ledger : (Candle_ledger.view, Candle_ledger.read_error) result
  ; now : float
  }

type request =
  { config : Workspace.config
  ; snapshot : snapshot Lazy.t
  }

let create_request config =
  let snapshot = lazy (
    let base_path = config.Workspace.base_path in
    let cfg = Candle_config.load ~base_path in
    let ledger = Candle_ledger.read ~base_path in
    (* Read the clock after the ledger so a just-committed wallet event
       cannot appear newer than the observation that already includes it. *)
    { cfg; ledger; now = Time_compat.now () })
  in
  { config; snapshot }

type authorized =
  { request : request
  ; reads_keeper : string -> bool
  }

let candle_time_of_float now =
  match Ptime.of_float_s now with
  | Some pt -> Candle_time.of_ptime pt
  | None -> Candle_time.of_ptime Ptime.epoch

let float_of_candle_time ct = Ptime.to_float_s (Candle_time.to_ptime ct)

let diagnostic_hint_for_unattributed ~linked_task_count = function
  | Candle_event.No_candidates ->
      if linked_task_count = 0 then
        "0 tasks linked to this Goal in backlog; link tasks via goal_id to \
         enable payout attribution."
      else
        Printf.sprintf
          "%d linked task(s) exist, but none were completed by an eligible \
           Keeper inside the attribution window."
          linked_task_count
  | Candle_event.All_unrelated _ ->
      "Appraiser judged all candidate tasks unrelated to the Goal's success \
       measure."
  | Candle_event.No_related_keepers _ ->
      "Related tasks had no eligible Keeper assignee."
  | Candle_event.Window_released ->
      "Held candidate window was released by operator while linked-task \
       ambiguity remained."

(* ------------------------------------------------------------------------- *)
(* Shared closed enums & view records                                        *)
(* ------------------------------------------------------------------------- *)

type ledger_state =
  | Cls_missing
  | Cls_present
[@@deriving enumerate]

let ledger_state_name = function
  | Cls_missing -> "MISSING"
  | Cls_present -> "PRESENT"

type configuration_state =
  | Ccs_off
  | Ccs_disabled
  | Ccs_enabled
[@@deriving enumerate]

let configuration_state_name = function
  | Ccs_off -> "OFF"
  | Ccs_disabled -> "DISABLED"
  | Ccs_enabled -> "ENABLED"

type pricing_mode =
  | Cpm_off
  | Cpm_disabled
  | Cpm_fixed
  | Cpm_supply_scaled
[@@deriving enumerate]

let pricing_mode_name = function
  | Cpm_off -> "OFF"
  | Cpm_disabled -> "DISABLED"
  | Cpm_fixed -> "FIXED"
  | Cpm_supply_scaled -> "SUPPLY_SCALED"

type half_life_mode =
  | Chlm_off
  | Chlm_decay
[@@deriving enumerate]

let half_life_mode_name = function
  | Chlm_off -> "OFF"
  | Chlm_decay -> "DECAY"

type diagnostic_kind =
  | Cdk_candidate_window_held
  | Cdk_unattributed
[@@deriving enumerate]

let diagnostic_kind_name = function
  | Cdk_candidate_window_held -> "CANDIDATE_WINDOW_HELD"
  | Cdk_unattributed -> "UNATTRIBUTED"

type unattributed_reason =
  | Cur_no_candidates
  | Cur_all_unrelated
  | Cur_no_related_keepers
  | Cur_window_released
[@@deriving enumerate]

let unattributed_reason_name = function
  | Cur_no_candidates -> "NO_CANDIDATES"
  | Cur_all_unrelated -> "ALL_UNRELATED"
  | Cur_no_related_keepers -> "NO_RELATED_KEEPERS"
  | Cur_window_released -> "WINDOW_RELEASED"

let unattributed_reason_of_event = function
  | Candle_event.No_candidates -> Cur_no_candidates
  | Candle_event.All_unrelated _ -> Cur_all_unrelated
  | Candle_event.No_related_keepers _ -> Cur_no_related_keepers
  | Candle_event.Window_released -> Cur_window_released

let unattributed_reason_of_goal_obs = function
  | Candle_goal_observation.No_candidates -> Cur_no_candidates
  | Candle_goal_observation.All_unrelated -> Cur_all_unrelated
  | Candle_goal_observation.No_related_keepers -> Cur_no_related_keepers
  | Candle_goal_observation.Window_released -> Cur_window_released

type event_kind =
  | Cek_half_life_set
  | Cek_snapshot
  | Cek_payout_owed
  | Cek_candidates
  | Cek_candidates_fenced
  | Cek_candidate_window_held
  | Cek_candidate_window_released
  | Cek_paid
  | Cek_unattributed
  | Cek_payout_failed
  | Cek_purchased
  | Cek_granted
  | Cek_gifted
  | Cek_gifted_item
  | Cek_equipped
[@@deriving enumerate]

let event_kind_name = function
  | Cek_half_life_set -> "HALF_LIFE_SET"
  | Cek_snapshot -> "SNAPSHOT"
  | Cek_payout_owed -> "PAYOUT_OWED"
  | Cek_candidates -> "CANDIDATES"
  | Cek_candidates_fenced -> "CANDIDATES_FENCED"
  | Cek_candidate_window_held -> "CANDIDATE_WINDOW_HELD"
  | Cek_candidate_window_released -> "CANDIDATE_WINDOW_RELEASED"
  | Cek_paid -> "PAID"
  | Cek_unattributed -> "UNATTRIBUTED"
  | Cek_payout_failed -> "PAYOUT_FAILED"
  | Cek_purchased -> "PURCHASED"
  | Cek_granted -> "GRANTED"
  | Cek_gifted -> "GIFTED"
  | Cek_gifted_item -> "GIFTED_ITEM"
  | Cek_equipped -> "EQUIPPED"

type policy_view =
  { pv_configuration : configuration_state
  ; pv_disabled_reason : string option
  ; pv_pricing_mode : pricing_mode
  ; pv_half_life : Candle_decay.half_life
  }

type supply_view =
  { sv_issued_milli : string
  ; sv_burned_milli : string
  ; sv_circulating_milli : string
  ; sv_total_supply_milli : string
  ; sv_active_keepers : int
  }

type balance_row_view =
  { br_keeper : string
  ; br_balance_milli : string
  ; br_decayed_milli : string
  ; br_last_event_unix : float option
  ; br_owned_items : string list
  ; br_equipped : Keeper_portrait_look.equipment
  }

type diagnostic_item_view =
  { di_goal_id : string
  ; di_title : string option
  ; di_kind : diagnostic_kind
  ; di_reason : unattributed_reason option
  ; di_observation : string
  ; di_linked_task_count : int
  ; di_candidate_task_count : int option
  ; di_candidate_keeper_count : int option
  ; di_at_unix : float
  ; di_diagnostic_hint : string
  }

type diagnostics_view =
  { dg_unattributed_count : int
  ; dg_backlog_fenced_count : int
  ; dg_zero_linked_tasks_goals : int
  ; dg_held_windows_count : int
  ; dg_items : diagnostic_item_view list
  }

type allocation_view =
  { al_keeper : string
  ; al_amount_milli : string
  ; al_weight : int
  }

type event_view =
  { ev_seq : int
  ; ev_at_unix : float
  ; ev_at_rfc3339 : string
  ; ev_kind : event_kind
  ; ev_goal_id : string option
  ; ev_title : string option
  ; ev_keeper : string option
  ; ev_from_keeper : string option
  ; ev_to_keeper : string option
  ; ev_item : string option
  ; ev_slot : string option
  ; ev_choice : string option
  ; ev_equipped : bool option
  ; ev_amount_milli : string option
  ; ev_total_milli : string option
  ; ev_reason : string option
  ; ev_unattributed_reason : unattributed_reason option
  ; ev_due_date : string option
  ; ev_observation : string option
  ; ev_diagnostic_hint : string option
  ; ev_linked_task_count : int option
  ; ev_candidate_task_count : int option
  ; ev_candidate_keeper_count : int option
  ; ev_task_count : int option
  ; ev_half_life : Candle_decay.half_life option
  ; ev_allocations : allocation_view list
  }

type ledger_ready_view =
  { lr_generated_at_unix : float
  ; lr_ledger_state : ledger_state
  ; lr_total_events : int
  ; lr_balance_error : string option
  ; lr_policy : policy_view
  ; lr_supply : supply_view
  ; lr_balances : balance_row_view list
  ; lr_diagnostics : diagnostics_view
  ; lr_recent_events : event_view list
  }

type ledger_result =
  | Ledger_ready of ledger_ready_view
  | Ledger_unavailable of string

type goal_snapshot_info =
  { gs_title : string
  ; gs_linked_task_count : int
  }

type candidate_info =
  { ci_fenced : bool
  ; ci_candidate_task_count : int
  ; ci_candidate_keeper_count : int
  }

let empty_event_view ~seq ~at_unix ~at_rfc3339 ~kind =
  { ev_seq = seq
  ; ev_at_unix = at_unix
  ; ev_at_rfc3339 = at_rfc3339
  ; ev_kind = kind
  ; ev_goal_id = None
  ; ev_title = None
  ; ev_keeper = None
  ; ev_from_keeper = None
  ; ev_to_keeper = None
  ; ev_item = None
  ; ev_slot = None
  ; ev_choice = None
  ; ev_equipped = None
  ; ev_amount_milli = None
  ; ev_total_milli = None
  ; ev_reason = None
  ; ev_unattributed_reason = None
  ; ev_due_date = None
  ; ev_observation = None
  ; ev_diagnostic_hint = None
  ; ev_linked_task_count = None
  ; ev_candidate_task_count = None
  ; ev_candidate_keeper_count = None
  ; ev_task_count = None
  ; ev_half_life = None
  ; ev_allocations = []
  }

let read_candle_ledger ~reads_keeper { cfg; ledger; now } ~limit ~keeper =
  let limit = max 1 (min 500 limit) in
  let config_state, disabled_reason, cfg_half_life, pricing_mode =
    match cfg with
    | Candle_config.Off -> Ccs_off, None, None, Cpm_off
    | Candle_config.Disabled { reason } ->
        Ccs_disabled, Some reason, None, Cpm_disabled
    | Candle_config.Enabled policy ->
        let pricing =
          match policy.pricing with
          | Candle_config.Fixed -> Cpm_fixed
          | Candle_config.Supply_scaled _ -> Cpm_supply_scaled
        in
        Ccs_enabled, None, Some policy.half_life, pricing
  in
  match ledger with
  | Error read_err ->
      Ledger_unavailable (Candle_ledger.read_error_to_string read_err)
  | Ok view ->
      let events = Candle_ledger.events view in
      let ledger_state =
        if Candle_ledger.is_missing view then Cls_missing else Cls_present
      in
      let at = candle_time_of_float now in
      let balance_res = Candle_balance.of_events ~at events in
      let effective_half_life =
        match balance_res with
        | Ok bal -> (
            match Candle_balance.half_life bal with
            | Some hl -> hl
            | None -> Option.value ~default:Candle_decay.Off cfg_half_life)
        | Error _ -> Option.value ~default:Candle_decay.Off cfg_half_life
      in
      let policy =
        { pv_configuration = config_state
        ; pv_disabled_reason = disabled_reason
        ; pv_pricing_mode = pricing_mode
        ; pv_half_life = effective_half_life
        }
      in
      let supply, balances, balance_error =
        match balance_res with
        | Error err ->
            ( { sv_issued_milli = "0"
              ; sv_burned_milli = "0"
              ; sv_circulating_milli = "0"
              ; sv_total_supply_milli = "0"
              ; sv_active_keepers = 0
              }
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
                       |> List.map Keeper_portrait_item.id
                     in
                     let equipped = Candle_balance.equipment bal ~keeper:k in
                     ( bal_m
                     , k
                     , { br_keeper = k
                       ; br_balance_milli = string_of_int bal_m
                       ; br_decayed_milli = Z.to_string dec_m
                       ; br_last_event_unix = last_at
                       ; br_owned_items = owned
                       ; br_equipped = equipped
                       } ))
              |> List.sort (fun (ba, ka, _) (bb, kb, _) ->
                     let c = Int.compare bb ba in
                     if c <> 0 then c else String.compare ka kb)
              |> List.map (fun (_, _, row) -> row)
            in
            ( { sv_issued_milli = supply.issued_milli
              ; sv_burned_milli = supply.burned_milli
              ; sv_circulating_milli = supply.circulating_milli
              ; sv_total_supply_milli = Z.to_string summary.total_supply_milli
              ; sv_active_keepers = summary.active_keepers
              }
            , rows
            , None )
      in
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
              Hashtbl.replace snapshots_tbl
                (s.goal_id, s.request_id, s.verification_run_id)
                { gs_title = s.title; gs_linked_task_count = linked_task_count }
          | Candle_event.Candidates c ->
              Hashtbl.replace candidates_tbl
                (c.goal_id, c.request_id, c.verification_run_id)
                { ci_fenced = false
                ; ci_candidate_task_count = List.length c.candidate_task_ids
                ; ci_candidate_keeper_count = List.length c.candidate_keepers
                }
          | Candle_event.Candidates_fenced c ->
              incr backlog_fenced_count;
              Hashtbl.replace candidates_tbl
                (c.goal_id, c.request_id, c.verification_run_id)
                { ci_fenced = true
                ; ci_candidate_task_count = List.length c.candidate_task_ids
                ; ci_candidate_keeper_count = List.length c.candidate_keepers
                }
          | Candle_event.Candidate_window_held h ->
              incr held_windows_count;
              let key = (h.goal_id, h.request_id, h.verification_run_id) in
              let title, linked_cnt =
                match Hashtbl.find_opt snapshots_tbl key with
                | Some s -> Some s.gs_title, s.gs_linked_task_count
                | None -> None, List.length h.tasks
              in
              diagnostic_items :=
                { di_goal_id = h.goal_id
                ; di_title = title
                ; di_kind = Cdk_candidate_window_held
                ; di_reason = None
                ; di_observation = "held_for_operator_release"
                ; di_linked_task_count = linked_cnt
                ; di_candidate_task_count = None
                ; di_candidate_keeper_count = None
                ; di_at_unix = float_of_candle_time ev.at
                ; di_diagnostic_hint =
                    "Linked task ordering or status was ambiguous; inspect \
                     goal candle detail or release hold."
                }
                :: !diagnostic_items
          | Candle_event.Unattributed u ->
              incr unattributed_count;
              let key = (u.goal_id, u.request_id, u.verification_run_id) in
              let title, linked_cnt =
                match Hashtbl.find_opt snapshots_tbl key with
                | Some s -> Some s.gs_title, s.gs_linked_task_count
                | None -> None, 0
              in
              let cand = Hashtbl.find_opt candidates_tbl key in
              let observation =
                match cand with
                | Some { ci_fenced = true; _ } -> "backlog_fenced"
                | Some { ci_fenced = false; _ } -> "candidates_observed"
                | None -> "no_candidates_record"
              in
              let cand_tasks =
                match cand with Some c -> c.ci_candidate_task_count | None -> 0
              in
              let cand_keepers =
                match cand with
                | Some c -> c.ci_candidate_keeper_count
                | None -> 0
              in
              diagnostic_items :=
                { di_goal_id = u.goal_id
                ; di_title = title
                ; di_kind = Cdk_unattributed
                ; di_reason = Some (unattributed_reason_of_event u.reason)
                ; di_observation = observation
                ; di_linked_task_count = linked_cnt
                ; di_candidate_task_count = Some cand_tasks
                ; di_candidate_keeper_count = Some cand_keepers
                ; di_at_unix = float_of_candle_time ev.at
                ; di_diagnostic_hint =
                    diagnostic_hint_for_unattributed
                      ~linked_task_count:linked_cnt u.reason
                }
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
      let recent_events =
        events
        |> List.mapi (fun idx ev -> (idx + 1, ev))
        |> List.rev
        |> (match keeper with
            | None -> Fun.id
            | Some name ->
                List.filter (fun (_, event) ->
                    match Candle_observe.event_touches event with
                    | Candle_observe.Every_keeper -> true
                    | Candle_observe.Keepers names -> List.mem name names))
        |> List.take limit
        |> List.map (fun (seq, (ev : Candle_event.t)) ->
               let at_unix = float_of_candle_time ev.at in
               let at_rfc3339 = Candle_time.to_rfc3339 ev.at in
               match ev.body with
               | Candle_event.Candidates_fenced c ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_candidates_fenced)
                     with
                     ev_goal_id = Some c.goal_id
                   ; ev_observation = Some "backlog_fenced"
                   ; ev_candidate_task_count =
                       Some (List.length c.candidate_task_ids)
                   ; ev_candidate_keeper_count =
                       Some (List.length c.candidate_keepers)
                   }
               | Candle_event.Candidates c ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_candidates)
                     with
                     ev_goal_id = Some c.goal_id
                   ; ev_observation = Some "candidates"
                   ; ev_candidate_task_count =
                       Some (List.length c.candidate_task_ids)
                   ; ev_candidate_keeper_count =
                       Some (List.length c.candidate_keepers)
                   }
               | Candle_event.Unattributed u ->
                   let key = (u.goal_id, u.request_id, u.verification_run_id) in
                   let linked_cnt =
                     match Hashtbl.find_opt snapshots_tbl key with
                     | Some s -> s.gs_linked_task_count
                     | None -> 0
                   in
                   let obs =
                     match Hashtbl.find_opt candidates_tbl key with
                     | Some { ci_fenced = true; _ } -> "backlog_fenced"
                     | Some { ci_fenced = false; _ } -> "candidates"
                     | None -> "unattributed"
                   in
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_unattributed)
                     with
                     ev_goal_id = Some u.goal_id
                   ; ev_unattributed_reason =
                       Some (unattributed_reason_of_event u.reason)
                   ; ev_observation = Some obs
                   ; ev_diagnostic_hint =
                       Some
                         (diagnostic_hint_for_unattributed
                            ~linked_task_count:linked_cnt u.reason)
                   }
               | Candle_event.Snapshot s ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_snapshot)
                     with
                     ev_goal_id = Some s.goal_id
                   ; ev_title = Some s.title
                   ; ev_linked_task_count = Some (List.length s.linked_task_ids)
                   }
               | Candle_event.Payout_owed p ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_payout_owed)
                     with
                     ev_goal_id = Some p.goal_id
                   }
               | Candle_event.Candidate_window_held h ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_candidate_window_held)
                     with
                     ev_goal_id = Some h.goal_id
                   ; ev_task_count = Some (List.length h.tasks)
                   }
               | Candle_event.Candidate_window_released r ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_candidate_window_released)
                     with
                     ev_goal_id = Some r.goal_id
                   }
               | Candle_event.Paid p ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339 ~kind:Cek_paid)
                     with
                     ev_goal_id = Some p.identity.goal_id
                   ; ev_total_milli = Some (string_of_int p.total_milli)
                   ; ev_allocations =
                       List.map
                         (fun (a : Candle_payment.allocation) ->
                           { al_keeper = a.keeper
                           ; al_amount_milli = string_of_int a.amount_milli
                           ; al_weight = a.weight
                           })
                         p.allocations
                   }
               | Candle_event.Purchased p ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_purchased)
                     with
                     ev_keeper = Some p.keeper
                   ; ev_item = Some (Keeper_portrait_item.id p.item)
                   ; ev_amount_milli = Some (string_of_int p.amount_milli)
                   ; ev_equipped = Some p.equipped
                   }
               | Candle_event.Granted g ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_granted)
                     with
                     ev_keeper = Some g.keeper
                   ; ev_amount_milli = Some (string_of_int g.amount_milli)
                   ; ev_reason = Some g.reason
                   }
               | Candle_event.Gifted g ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_gifted)
                     with
                     ev_from_keeper = Some g.from_keeper
                   ; ev_to_keeper = Some g.to_keeper
                   ; ev_amount_milli = Some (string_of_int g.amount_milli)
                   ; ev_reason =
                       (* The giver wrote it to the receiver. *)
                       (if reads_keeper g.from_keeper || reads_keeper g.to_keeper
                        then Some g.reason
                        else None)
                   }
               | Candle_event.Gifted_item g ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_gifted_item)
                     with
                     ev_from_keeper = Some g.from_keeper
                   ; ev_to_keeper = Some g.to_keeper
                   ; ev_item = Some (Keeper_portrait_item.id g.item)
                   }
               | Candle_event.Equipped e ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_equipped)
                     with
                     ev_keeper = Some e.keeper
                   ; ev_slot = Some (Keeper_portrait_item.slot_id e.slot)
                   ; ev_choice =
                       Some
                         (match e.choice with
                          | Candle_event.Default -> "default"
                          | Candle_event.Item item ->
                              Keeper_portrait_item.id item)
                   }
               | Candle_event.Half_life_set hl ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_half_life_set)
                     with
                     ev_half_life = Some hl
                   }
               | Candle_event.Payout_failed f ->
                   { (empty_event_view ~seq ~at_unix ~at_rfc3339
                        ~kind:Cek_payout_failed)
                     with
                     ev_goal_id = Some f.goal_id
                   ; ev_reason = Some (Candle_event.payout_failure_kind f.reason)
                   ; ev_due_date =
                       (match f.reason with
                        | Candle_event.Unreadable_due_date due_date -> Some due_date
                        | Candle_event.Judgment_refused _ -> None)
                   })
      in
      Ledger_ready
        { lr_generated_at_unix = now
        ; lr_ledger_state = ledger_state
        ; lr_total_events = List.length events
        ; lr_balance_error = balance_error
        ; lr_policy = policy
        ; lr_supply = supply
        ; lr_balances = balances
        ; lr_diagnostics =
            { dg_unattributed_count = !unattributed_count
            ; dg_backlog_fenced_count = !backlog_fenced_count
            ; dg_zero_linked_tasks_goals = !zero_linked_goals
            ; dg_held_windows_count = !held_windows_count
            ; dg_items = !diagnostic_items
            }
        ; lr_recent_events = recent_events
        }

(* ------------------------------------------------------------------------- *)
(* Per-Goal Candle observation enums & carriers                              *)
(* ------------------------------------------------------------------------- *)

type goal_ledger_state =
  | Gls_missing
  | Gls_unavailable
  | Gls_observed
[@@deriving enumerate]

let goal_ledger_state_name = function
  | Gls_missing -> "MISSING"
  | Gls_unavailable -> "UNAVAILABLE"
  | Gls_observed -> "OBSERVED"

type goal_unavailable_reason =
  | Gur_locked
  | Gur_unreadable
  | Gur_invalid_row
[@@deriving enumerate]

let goal_unavailable_reason_name = function
  | Gur_locked -> "LOCKED"
  | Gur_unreadable -> "UNREADABLE"
  | Gur_invalid_row -> "INVALID_ROW"

let goal_unavailable_reason_of = function
  | Candle_goal_observation.Locked -> Gur_locked
  | Candle_goal_observation.Unreadable -> Gur_unreadable
  | Candle_goal_observation.Invalid_row -> Gur_invalid_row

type goal_payout_state =
  | Gps_no_recorded_obligation
  | Gps_owed
  | Gps_held
  | Gps_paid
  | Gps_unattributed
  | Gps_payout_failed
  | Gps_inconsistent
[@@deriving enumerate]

let goal_payout_state_name = function
  | Gps_no_recorded_obligation -> "NO_RECORDED_OBLIGATION"
  | Gps_owed -> "OWED"
  | Gps_held -> "HELD"
  | Gps_paid -> "PAID"
  | Gps_unattributed -> "UNATTRIBUTED"
  | Gps_payout_failed -> "PAYOUT_FAILED"
  | Gps_inconsistent -> "INCONSISTENT"

type goal_snapshot_state =
  | Gss_matching
  | Gss_missing
  | Gss_conflicting
[@@deriving enumerate]

let goal_snapshot_state_name = function
  | Gss_matching -> "MATCHING"
  | Gss_missing -> "MISSING"
  | Gss_conflicting -> "CONFLICTING"

let goal_snapshot_state_of = function
  | Candle_goal_observation.Snapshot_matching -> Gss_matching
  | Candle_goal_observation.Snapshot_missing -> Gss_missing
  | Candle_goal_observation.Snapshot_conflicting -> Gss_conflicting

type goal_candidate_stage =
  | Gcs_candidates_unrecorded
  | Gcs_candidates_consistent
  | Gcs_candidates_inconsistent
  | Gcs_candidates_unchecked
[@@deriving enumerate]

let goal_candidate_stage_name = function
  | Gcs_candidates_unrecorded -> "CANDIDATES_UNRECORDED"
  | Gcs_candidates_consistent -> "CANDIDATES_CONSISTENT"
  | Gcs_candidates_inconsistent -> "CANDIDATES_INCONSISTENT"
  | Gcs_candidates_unchecked -> "CANDIDATES_UNCHECKED"

let goal_candidate_stage_of = function
  | Candle_goal_observation.Candidates_unrecorded -> Gcs_candidates_unrecorded
  | Candle_goal_observation.Candidates_consistent -> Gcs_candidates_consistent
  | Candle_goal_observation.Candidates_inconsistent ->
      Gcs_candidates_inconsistent
  | Candle_goal_observation.Candidates_unchecked -> Gcs_candidates_unchecked

type goal_hold_origin =
  | Gho_stored
  | Gho_derived_candidates
[@@deriving enumerate]

let goal_hold_origin_name = function
  | Gho_stored -> "STORED"
  | Gho_derived_candidates -> "DERIVED_CANDIDATES"

let goal_hold_origin_of = function
  | Candle_goal_observation.Stored -> Gho_stored
  | Candle_goal_observation.Derived_candidates -> Gho_derived_candidates

type goal_issue_obs_state =
  | Gios_complete
  | Gios_snapshot_independent
  | Gios_unavailable
[@@deriving enumerate]

let goal_issue_obs_state_name = function
  | Gios_complete -> "COMPLETE"
  | Gios_snapshot_independent -> "SNAPSHOT_INDEPENDENT"
  | Gios_unavailable -> "UNAVAILABLE"

type goal_window_issue_kind =
  | Gwik_same_second
  | Gwik_task_missing
  | Gwik_task_unobserved
  | Gwik_unfenced_nonterminal
  | Gwik_reversed_window
[@@deriving enumerate]

let goal_window_issue_kind_name = function
  | Gwik_same_second -> "SAME_SECOND"
  | Gwik_task_missing -> "TASK_MISSING"
  | Gwik_task_unobserved -> "TASK_UNOBSERVED"
  | Gwik_unfenced_nonterminal -> "UNFENCED_NONTERMINAL"
  | Gwik_reversed_window -> "REVERSED_WINDOW"

type goal_window_boundary =
  | Gwb_goal_created
  | Gwb_human_confirmed
[@@deriving enumerate]

let goal_window_boundary_name = function
  | Gwb_goal_created -> "GOAL_CREATED"
  | Gwb_human_confirmed -> "HUMAN_CONFIRMED"

type goal_observed_view =
  { go_goal_id : string
  ; go_obs : Candle_goal_observation.t
  }

type goal_candle_result =
  | Goal_observed of goal_observed_view
  | Goal_workspace_mismatch of string
  | Goal_invalid_workspace of string

let configuration_state_of_goal_obs = function
  | Candle_goal_observation.Enabled -> Ccs_enabled
  | Candle_goal_observation.Off -> Ccs_off
  | Candle_goal_observation.Disabled -> Ccs_disabled

let read_goal_candle { config; snapshot } ~goal_id ~expected_base_path ~expected_masc_root =
  match String_util.trim_nonempty goal_id with
  | None -> Error (Gql_field_error.Failed "goalId must be non-empty")
  | Some goal_id ->
      Domain_pool_ref.submit_io_or_inline ~name:"Graphql_candle.goalCandle"
        (fun () ->
          let args =
            `Assoc
              [ ( "expected_workspace"
                , `Assoc
                    [ ("base_path", `String expected_base_path)
                    ; ("masc_root", `String expected_masc_root)
                    ] )
              ]
          in
          match Workspace.validate_expected_workspace ~config args with
          | Error Workspace.Invalid_workspace_precondition ->
              Ok
                (Goal_invalid_workspace
                   (Workspace.expected_workspace_error_message
                      Workspace.Invalid_workspace_precondition))
          | Error Workspace.Workspace_precondition_failed ->
              Ok
                (Goal_workspace_mismatch
                   (Workspace.expected_workspace_error_message
                      Workspace.Workspace_precondition_failed))
          | Ok _ ->
              let { cfg; ledger; now = _ } = Lazy.force snapshot in
              let obs =
                Candle_goal_observation_reader.project ~config:cfg ~ledger ~goal_id
              in
              Ok (Goal_observed { go_goal_id = goal_id; go_obs = obs }))

(* ------------------------------------------------------------------------- *)
(* GraphQL schema definitions (polymorphic in 'ctx)                          *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
       ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let ledger_state_typ =
    Schema.enum "CandleLedgerState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (ledger_state_name v) ~value:v)
           all_of_ledger_state)
  in
  let configuration_state_typ =
    Schema.enum "CandleConfigurationState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (configuration_state_name v) ~value:v)
           all_of_configuration_state)
  in
  let pricing_mode_typ =
    Schema.enum "CandlePricingMode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (pricing_mode_name v) ~value:v)
           all_of_pricing_mode)
  in
  let half_life_mode_typ =
    Schema.enum "CandleHalfLifeMode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (half_life_mode_name v) ~value:v)
           all_of_half_life_mode)
  in
  let diagnostic_kind_typ =
    Schema.enum "CandleDiagnosticKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (diagnostic_kind_name v) ~value:v)
           all_of_diagnostic_kind)
  in
  let unattributed_reason_typ =
    Schema.enum "CandleUnattributedReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (unattributed_reason_name v) ~value:v)
           all_of_unattributed_reason)
  in
  let event_kind_typ =
    Schema.enum "CandleEventKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (event_kind_name v) ~value:v)
           all_of_event_kind)
  in
  let half_life_typ =
    Schema.obj "CandleHalfLife"
      ~fields:
        [ Schema.field "mode"
            ~typ:(Schema.non_null half_life_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (hl : Candle_decay.half_life) ->
              match hl with
              | Candle_decay.Off -> Chlm_off
              | Candle_decay.Hours _ -> Chlm_decay)
        ; Schema.field "halfLifeHours"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (hl : Candle_decay.half_life) ->
              match hl with
              | Candle_decay.Off -> None
              | Candle_decay.Hours h -> Some h)
        ; Schema.field "halfLifeSec"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (hl : Candle_decay.half_life) ->
              match hl with
              | Candle_decay.Off -> None
              | Candle_decay.Hours h -> Some (float_of_int h *. 3600.0))
        ]
  in
  let policy_typ =
    Schema.obj "CandlePolicy"
      ~fields:
        [ Schema.field "configuration"
            ~typ:(Schema.non_null configuration_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : policy_view) -> p.pv_configuration)
        ; Schema.field "disabledReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : policy_view) -> p.pv_disabled_reason)
        ; Schema.field "pricingMode"
            ~typ:(Schema.non_null pricing_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : policy_view) -> p.pv_pricing_mode)
        ; Schema.field "halfLife"
            ~typ:(Schema.non_null half_life_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : policy_view) -> p.pv_half_life)
        ]
  in
  let supply_typ =
    Schema.obj "CandleSupply"
      ~fields:
        [ Schema.field "issuedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : supply_view) -> s.sv_issued_milli)
        ; Schema.field "burnedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : supply_view) -> s.sv_burned_milli)
        ; Schema.field "circulatingMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : supply_view) -> s.sv_circulating_milli)
        ; Schema.field "totalSupplyMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : supply_view) -> s.sv_total_supply_milli)
        ; Schema.field "activeKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : supply_view) -> s.sv_active_keepers)
        ]
  in
  let slot_id_opt eq slot =
    Option.map Keeper_portrait_item.id (Keeper_portrait_item.in_slot eq slot)
  in
  let equipment_typ =
    Schema.obj "CandleEquipment"
      ~fields:
        [ Schema.field "face"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Face)
        ; Schema.field "neck"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Neck)
        ; Schema.field "head"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Head)
        ; Schema.field "hand"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Hand)
        ; Schema.field "base"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Base)
        ; Schema.field "back"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (eq : Keeper_portrait_look.equipment) ->
              slot_id_opt eq Keeper_portrait_item.Back)
        ]
  in
  let balance_row_typ =
    Schema.obj "CandleBalanceRow"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_keeper)
        ; Schema.field "balanceMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_balance_milli)
        ; Schema.field "decayedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_decayed_milli)
        ; Schema.field "lastEventUnix"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_last_event_unix)
        ; Schema.field "ownedItems"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_owned_items)
        ; Schema.field "equipped"
            ~typ:(Schema.non_null equipment_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : balance_row_view) -> r.br_equipped)
        ]
  in
  let diagnostic_item_typ =
    Schema.obj "CandleDiagnosticItem"
      ~fields:
        [ Schema.field "goalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_goal_id)
        ; Schema.field "title"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_title)
        ; Schema.field "kind"
            ~typ:(Schema.non_null diagnostic_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_kind)
        ; Schema.field "reason"
            ~typ:unattributed_reason_typ
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_reason)
        ; Schema.field "observation"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_observation)
        ; Schema.field "linkedTaskCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_linked_task_count)
        ; Schema.field "candidateTaskCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) ->
              d.di_candidate_task_count)
        ; Schema.field "candidateKeeperCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) ->
              d.di_candidate_keeper_count)
        ; Schema.field "atUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_at_unix)
        ; Schema.field "diagnosticHint"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostic_item_view) -> d.di_diagnostic_hint)
        ]
  in
  let diagnostics_typ =
    Schema.obj "CandleDiagnostics"
      ~fields:
        [ Schema.field "unattributedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostics_view) -> d.dg_unattributed_count)
        ; Schema.field "backlogFencedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostics_view) -> d.dg_backlog_fenced_count)
        ; Schema.field "zeroLinkedTasksGoals"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostics_view) ->
              d.dg_zero_linked_tasks_goals)
        ; Schema.field "heldWindowsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostics_view) -> d.dg_held_windows_count)
        ; Schema.field "items"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null diagnostic_item_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : diagnostics_view) -> d.dg_items)
        ]
  in
  let allocation_typ =
    Schema.obj "CandleAllocation"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : allocation_view) -> a.al_keeper)
        ; Schema.field "amountMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : allocation_view) -> a.al_amount_milli)
        ; Schema.field "weight"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : allocation_view) -> a.al_weight)
        ]
  in
  let event_typ =
    Schema.obj "CandleEvent"
      ~fields:
        [ Schema.field "seq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_seq)
        ; Schema.field "atUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_at_unix)
        ; Schema.field "atRfc3339"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_at_rfc3339)
        ; Schema.field "kind"
            ~typ:(Schema.non_null event_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_kind)
        ; Schema.field "goalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_goal_id)
        ; Schema.field "title"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_title)
        ; Schema.field "keeper"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_keeper)
        ; Schema.field "fromKeeper"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_from_keeper)
        ; Schema.field "toKeeper"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_to_keeper)
        ; Schema.field "item"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_item)
        ; Schema.field "slot"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_slot)
        ; Schema.field "choice"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_choice)
        ; Schema.field "equipped"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_equipped)
        ; Schema.field "amountMilli"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_amount_milli)
        ; Schema.field "totalMilli"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_total_milli)
        ; Schema.field "reason"
            ~doc:"Why the event happened. The reason of a gift is null when the caller may read neither the giver nor the receiver."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_reason)
        ; Schema.field "unattributedReason"
            ~typ:unattributed_reason_typ
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_unattributed_reason)
        ; Schema.field "dueDate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_due_date)
        ; Schema.field "observation"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_observation)
        ; Schema.field "diagnosticHint"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_diagnostic_hint)
        ; Schema.field "linkedTaskCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_linked_task_count)
        ; Schema.field "candidateTaskCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_candidate_task_count)
        ; Schema.field "candidateKeeperCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_candidate_keeper_count)
        ; Schema.field "taskCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_task_count)
        ; Schema.field "halfLife"
            ~typ:half_life_typ
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_half_life)
        ; Schema.field "allocations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null allocation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : event_view) -> e.ev_allocations)
        ]
  in
  let ledger_ready_typ =
    Schema.obj "CandleLedgerReady"
      ~fields:
        [ Schema.field "generatedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_generated_at_unix)
        ; Schema.field "ledgerState"
            ~typ:(Schema.non_null ledger_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_ledger_state)
        ; Schema.field "totalEvents"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_total_events)
        ; Schema.field "balanceError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_balance_error)
        ; Schema.field "policy"
            ~typ:(Schema.non_null policy_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_policy)
        ; Schema.field "supply"
            ~typ:(Schema.non_null supply_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_supply)
        ; Schema.field "balances"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null balance_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_balances)
        ; Schema.field "diagnostics"
            ~typ:(Schema.non_null diagnostics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_diagnostics)
        ; Schema.field "recentEvents"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null event_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : ledger_ready_view) -> r.lr_recent_events)
        ]
  in
  let ledger_unavailable_typ =
    Schema.obj "CandleLedgerUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let ledger_result_typ : (ctx, [ `CandleLedgerResult ]) Schema.abstract_typ =
    Schema.union "CandleLedgerResult"
  in
  let ledger_as_ready = Schema.add_type ledger_result_typ ledger_ready_typ in
  let ledger_as_unavailable =
    Schema.add_type ledger_result_typ ledger_unavailable_typ
  in
  let goal_ledger_state_typ =
    Schema.enum "GoalCandleLedgerState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_ledger_state_name v) ~value:v)
           all_of_goal_ledger_state)
  in
  let goal_unavailable_reason_typ =
    Schema.enum "GoalCandleUnavailableReason"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (goal_unavailable_reason_name v) ~value:v)
           all_of_goal_unavailable_reason)
  in
  let goal_payout_state_typ =
    Schema.enum "GoalCandlePayoutState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_payout_state_name v) ~value:v)
           all_of_goal_payout_state)
  in
  let goal_snapshot_state_typ =
    Schema.enum "GoalCandleSnapshotState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_snapshot_state_name v) ~value:v)
           all_of_goal_snapshot_state)
  in
  let goal_candidate_stage_typ =
    Schema.enum "GoalCandleCandidateStage"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_candidate_stage_name v) ~value:v)
           all_of_goal_candidate_stage)
  in
  let goal_hold_origin_typ =
    Schema.enum "GoalCandleHoldOrigin"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_hold_origin_name v) ~value:v)
           all_of_goal_hold_origin)
  in
  let goal_issue_obs_state_typ =
    Schema.enum "GoalCandleIssueObservationState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_issue_obs_state_name v) ~value:v)
           all_of_goal_issue_obs_state)
  in
  let goal_window_issue_kind_typ =
    Schema.enum "GoalCandleWindowIssueKind"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (goal_window_issue_kind_name v) ~value:v)
           all_of_goal_window_issue_kind)
  in
  let goal_window_boundary_typ =
    Schema.enum "GoalCandleWindowBoundary"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_window_boundary_name v) ~value:v)
           all_of_goal_window_boundary)
  in
  let goal_execution_state_typ =
    Schema.enum "GoalCandleExecutionState"
      ~values:[ Schema.enum_value "NOT_OBSERVED" ~value:() ]
  in
  let goal_window_issue_typ =
    Schema.obj "GoalCandleWindowIssue"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null goal_window_issue_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Same_second _ -> Gwik_same_second
              | Candle_payout.Task_missing _ -> Gwik_task_missing
              | Candle_payout.Task_unobserved _ -> Gwik_task_unobserved
              | Candle_payout.Unfenced_nonterminal _ ->
                  Gwik_unfenced_nonterminal
              | Candle_payout.Reversed_window _ -> Gwik_reversed_window)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Same_second { task_id; _ }
              | Candle_payout.Task_missing { task_id }
              | Candle_payout.Task_unobserved { task_id }
              | Candle_payout.Unfenced_nonterminal { task_id } -> Some task_id
              | Candle_payout.Reversed_window _ -> None)
        ; Schema.field "boundary"
            ~typ:goal_window_boundary_typ
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Same_second
                  { boundary = Candle_payout.Goal_created; _ } ->
                  Some Gwb_goal_created
              | Candle_payout.Same_second
                  { boundary = Candle_payout.Human_confirmed; _ } ->
                  Some Gwb_human_confirmed
              | Candle_payout.Task_missing _
              | Candle_payout.Task_unobserved _
              | Candle_payout.Unfenced_nonterminal _
              | Candle_payout.Reversed_window _ -> None)
        ; Schema.field "completedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Same_second { completed_at; _ } ->
                  Some (Candle_time.to_rfc3339 completed_at)
              | Candle_payout.Task_missing _
              | Candle_payout.Task_unobserved _
              | Candle_payout.Unfenced_nonterminal _
              | Candle_payout.Reversed_window _ -> None)
        ; Schema.field "goalCreatedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Reversed_window { goal_created_at; _ } ->
                  Some (Candle_time.to_rfc3339 goal_created_at)
              | Candle_payout.Same_second _
              | Candle_payout.Task_missing _
              | Candle_payout.Task_unobserved _
              | Candle_payout.Unfenced_nonterminal _ -> None)
        ; Schema.field "confirmedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (issue : Candle_payout.window_issue) ->
              match issue with
              | Candle_payout.Reversed_window { confirmed_at; _ } ->
                  Some (Candle_time.to_rfc3339 confirmed_at)
              | Candle_payout.Same_second _
              | Candle_payout.Task_missing _
              | Candle_payout.Task_unobserved _
              | Candle_payout.Unfenced_nonterminal _ -> None)
        ]
  in
  let goal_issue_obs_typ =
    Schema.obj "GoalCandleIssueObservation"
      ~fields:
        [ Schema.field "state"
            ~typ:(Schema.non_null goal_issue_obs_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (obs : Candle_goal_observation.issue_observation) ->
              match obs with
              | Candle_goal_observation.Complete_issues _ -> Gios_complete
              | Candle_goal_observation.Snapshot_independent_issues _ ->
                  Gios_snapshot_independent
              | Candle_goal_observation.Issues_unavailable -> Gios_unavailable)
        ; Schema.field "entries"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null goal_window_issue_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (obs : Candle_goal_observation.issue_observation) ->
              match obs with
              | Candle_goal_observation.Complete_issues entries
              | Candle_goal_observation.Snapshot_independent_issues entries ->
                  entries
              | Candle_goal_observation.Issues_unavailable -> [])
        ]
  in
  let goal_payout_typ =
    Schema.obj "GoalCandlePayout"
      ~fields:
        [ Schema.field "state"
            ~typ:(Schema.non_null goal_payout_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.No_recorded_obligation ->
                  Gps_no_recorded_obligation
              | Candle_goal_observation.Owed _ -> Gps_owed
              | Candle_goal_observation.Held _ -> Gps_held
              | Candle_goal_observation.Paid _ -> Gps_paid
              | Candle_goal_observation.Unattributed _ -> Gps_unattributed
              | Candle_goal_observation.Payout_failed _ -> Gps_payout_failed
              | Candle_goal_observation.Inconsistent -> Gps_inconsistent)
        ; Schema.field "requestId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Owed { identity; _ }
              | Candle_goal_observation.Held { identity; _ }
              | Candle_goal_observation.Paid { identity; _ }
              | Candle_goal_observation.Unattributed { identity; _ }
              | Candle_goal_observation.Payout_failed { identity; _ } ->
                  Some identity.request_id
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "verificationRunId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Owed { identity; _ }
              | Candle_goal_observation.Held { identity; _ }
              | Candle_goal_observation.Paid { identity; _ }
              | Candle_goal_observation.Unattributed { identity; _ }
              | Candle_goal_observation.Payout_failed { identity; _ } ->
                  Some identity.verification_run_id
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "snapshot"
            ~typ:goal_snapshot_state_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Owed { snapshot; _ }
              | Candle_goal_observation.Held { snapshot; _ } ->
                  Some (goal_snapshot_state_of snapshot)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "stage"
            ~typ:goal_candidate_stage_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Owed { stage; _ } ->
                  Some (goal_candidate_stage_of stage)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Held _
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "origin"
            ~typ:goal_hold_origin_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Held { origin; _ } ->
                  Some (goal_hold_origin_of origin)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "issues"
            ~typ:goal_issue_obs_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Held { issues; _ } -> Some issues
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "recordedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Paid { recorded_at; _ }
              | Candle_goal_observation.Unattributed { recorded_at; _ } ->
                  Some (Candle_time.to_rfc3339 recorded_at)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Held _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "allocations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null allocation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Paid { allocations; _ } ->
                  List.map
                    (fun (a : Candle_goal_observation.allocation) ->
                      { al_keeper = a.keeper
                      ; al_amount_milli = string_of_int a.amount_milli
                      ; al_weight = a.weight
                      })
                    allocations
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Held _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> [])
        ; Schema.field "unattributedReason"
            ~typ:unattributed_reason_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Unattributed { reason; _ } ->
                  Some (unattributed_reason_of_goal_obs reason)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Held _
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Payout_failed _
              | Candle_goal_observation.Inconsistent -> None)
        ; Schema.field "failureReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Candle_goal_observation.payout) ->
              match p with
              | Candle_goal_observation.Payout_failed { reason; _ } ->
                  Some (Candle_goal_observation.failure_reason_text reason)
              | Candle_goal_observation.No_recorded_obligation
              | Candle_goal_observation.Owed _
              | Candle_goal_observation.Held _
              | Candle_goal_observation.Paid _
              | Candle_goal_observation.Unattributed _
              | Candle_goal_observation.Inconsistent -> None)
        ]
  in
  let goal_ledger_typ =
    Schema.obj "GoalCandleLedger"
      ~fields:
        [ Schema.field "state"
            ~typ:(Schema.non_null goal_ledger_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Candle_goal_observation.ledger) ->
              match l with
              | Candle_goal_observation.Missing -> Gls_missing
              | Candle_goal_observation.Unavailable _ -> Gls_unavailable
              | Candle_goal_observation.Observed _ -> Gls_observed)
        ; Schema.field "unavailableReason"
            ~typ:goal_unavailable_reason_typ
            ~args:Arg.[]
            ~resolve:(fun _ (l : Candle_goal_observation.ledger) ->
              match l with
              | Candle_goal_observation.Unavailable reason ->
                  Some (goal_unavailable_reason_of reason)
              | Candle_goal_observation.Missing
              | Candle_goal_observation.Observed _ -> None)
        ; Schema.field "payout"
            ~typ:goal_payout_typ
            ~args:Arg.[]
            ~resolve:(fun _ (l : Candle_goal_observation.ledger) ->
              match l with
              | Candle_goal_observation.Observed payout -> Some payout
              | Candle_goal_observation.Missing
              | Candle_goal_observation.Unavailable _ -> None)
        ]
  in
  let goal_observed_typ =
    Schema.obj "GoalCandleObserved"
      ~fields:
        [ Schema.field "goalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : goal_observed_view) -> v.go_goal_id)
        ; Schema.field "configuration"
            ~typ:(Schema.non_null configuration_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : goal_observed_view) ->
              configuration_state_of_goal_obs v.go_obs.configuration)
        ; Schema.field "ledger"
            ~typ:(Schema.non_null goal_ledger_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : goal_observed_view) -> v.go_obs.ledger)
        ; Schema.field "executionState"
            ~typ:(Schema.non_null goal_execution_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : goal_observed_view) -> ())
        ; Schema.field "executionReason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : goal_observed_view) ->
              "no_complete_goal_request_index")
        ; Schema.field "observationJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : goal_observed_view) ->
              Yojson.Safe.to_string
                (Candle_goal_observation.to_yojson ~goal_id:v.go_goal_id
                   v.go_obs))
        ]
  in
  let goal_workspace_mismatch_typ =
    Schema.obj "GoalCandleWorkspaceMismatch"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let goal_invalid_workspace_typ =
    Schema.obj "GoalCandleInvalidWorkspace"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let goal_result_typ : (ctx, [ `GoalCandleResult ]) Schema.abstract_typ =
    Schema.union "GoalCandleResult"
  in
  let goal_as_observed = Schema.add_type goal_result_typ goal_observed_typ in
  let goal_as_workspace_mismatch =
    Schema.add_type goal_result_typ goal_workspace_mismatch_typ
  in
  let goal_as_invalid_workspace =
    Schema.add_type goal_result_typ goal_invalid_workspace_typ
  in
  [ Schema.io_field "candleLedger"
      ~typ:(Schema.non_null ledger_result_typ)
      ~args:Arg.[ Arg.arg "limit" ~typ:Arg.int; Arg.arg "keeper" ~typ:Arg.string ]
      ~resolve:(fun info () limit keeper ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"candleLedger" in
        let limit = Option.value ~default:100 limit in
        let keeper = Option.bind keeper String_util.trim_nonempty in
        let res =
          Domain_pool_ref.submit_io_or_inline ~name:"Graphql_candle.candleLedger"
            (fun () ->
              read_candle_ledger ~reads_keeper:auth.reads_keeper
                (Lazy.force auth.request.snapshot) ~limit ~keeper)
        in
        match res with
        | Ledger_ready view -> Ok (ledger_as_ready view)
        | Ledger_unavailable reason -> Ok (ledger_as_unavailable reason))
  ; Schema.io_field "goalCandle"
      ~typ:(Schema.non_null goal_result_typ)
      ~args:
        Arg.
          [ Arg.arg "goalId" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "expectedBasePath" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "expectedMascRoot" ~typ:(Arg.non_null Arg.string)
          ]
      ~resolve:(fun info () goal_id expected_base_path expected_masc_root ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"goalCandle" in
        let* res =
          read_goal_candle auth.request ~goal_id ~expected_base_path
            ~expected_masc_root
        in
        match res with
        | Goal_observed view -> Ok (goal_as_observed view)
        | Goal_workspace_mismatch msg -> Ok (goal_as_workspace_mismatch msg)
        | Goal_invalid_workspace msg -> Ok (goal_as_invalid_workspace msg))
  ]
