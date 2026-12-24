open Result.Syntax
open Json_decode_fields
open Wire_common

let candle_ledger_path ?limit () =
  let limit = Option.map (fun n -> max 1 n) limit in
  Candle_ledger_graphql_query.get_path ~limit

type candle_ledger_state =
  | Ledger_present
  | Ledger_missing
  | Ledger_unavailable of string

type candle_configuration =
  | Configuration_off
  | Configuration_disabled of { reason : string }
  | Configuration_enabled

type candle_half_life =
  | Half_life_off
  | Half_life_hours of int

type candle_allocation = {
  keeper : string;
  amount_milli : int;
  weight : int;
}

type candle_payout_failure =
  | Candle_unreadable_due_date of string
  | Candle_judgment_refused

type candle_event_kind =
  | Candle_paid of {
      goal_id : string;
      total_milli : int;
      allocations : candle_allocation list;
    }
  | Candle_purchased of { keeper : string; item : string; amount_milli : int; equipped : bool }
  | Candle_granted of { keeper : string; amount_milli : int; reason : string }
  | Candle_gifted of {
      from_keeper : string;
      to_keeper : string;
      amount_milli : int;
      reason : string;
    }
  | Candle_gifted_item of {
      from_keeper : string;
      to_keeper : string;
      item : string;
    }
  | Candle_equipped of {
      keeper : string;
      slot : Keeper_portrait_item.slot;
      choice : string;
    }
  | Candle_half_life_set of candle_half_life
  | Candle_snapshot of {
      goal_id : string;
      title : string;
      linked_task_count : int;
    }
  | Candle_payout_owed of { goal_id : string }
  | Candle_candidates of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_candidates_fenced of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_window_held of { goal_id : string; task_count : int }
  | Candle_window_released of { goal_id : string }
  | Candle_unattributed of {
      goal_id : string;
      reason : string;
      observation : string;
      diagnostic_hint : string option;
    }
  | Candle_payout_failed of { goal_id : string; failure : candle_payout_failure }

type candle_event = {
  seq : int;
  at_unix : float;
  kind : candle_event_kind;
}

type candle_balance_row = {
  keeper : string;
  balance_milli : int;
  decayed_milli : string;
  last_event_unix : float option;
  owned_items : string list;
}

type candle_diagnostics = {
  unattributed_count : int;
  backlog_fenced_count : int;
  zero_linked_tasks_goals : int;
  held_windows_count : int;
}

type candle_ledger = {
  ledger_state : candle_ledger_state;
  total_events : int;
  balance_error : string option;
  policy_configuration : candle_configuration;
  pricing_mode : string;
  half_life : candle_half_life;
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
  total_supply_milli : string;
  active_keepers : int;
  diagnostics : candle_diagnostics;
  balances : candle_balance_row list;
  recent_events : candle_event list;
}

type candle_ledger_read =
  | Candle_ledger_ready of candle_ledger
  | Candle_ledger_unavailable of { reason : string }

let candle_nonblank ~field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "candleLedger.%s must not be blank" field)
  else Ok trimmed

let candle_nonblank_opt = function
  | None -> None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed

let candle_require_opt_nonblank ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some s -> candle_nonblank ~field s

let candle_require_opt_string ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some s -> Ok s

let candle_require_nonneg_int ~field n =
  if n >= 0 then Ok n
  else Error (Printf.sprintf "candleLedger.%s must be non-negative: %d" field n)

let candle_require_opt_nonneg_int ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some n -> candle_require_nonneg_int ~field n

let candle_parse_nonneg_decimal_int ~field raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  let rec all_digits i =
    if i = len then true
    else
      let c = trimmed.[i] in
      if c >= '0' && c <= '9' then all_digits (i + 1) else false
  in
  if len = 0 || not (all_digits 0) then
    Error
      (Printf.sprintf "candleLedger.%s must be a non-negative decimal integer: %S"
         field raw)
  else
    match int_of_string_opt trimmed with
    | Some n when n >= 0 -> Ok n
    | Some _ | None ->
        Error
          (Printf.sprintf "candleLedger.%s out of int range: %S" field raw)

let candle_require_opt_nonneg_decimal_int ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some raw -> candle_parse_nonneg_decimal_int ~field raw

let candle_require_finite_float ~field f =
  if Float.is_finite f then Ok f
  else Error (Printf.sprintf "candleLedger.%s must be finite" field)

let candle_require_opt_finite_float ~field = function
  | None -> Ok None
  | Some f -> Result.map Option.some (candle_require_finite_float ~field f)

let decode_candle_configuration (policy : Candle_ledger_graphql_t.candle_policy) =
  match policy.pol_configuration with
  | Candle_ledger_graphql_t.Cfg_off -> Ok Configuration_off
  | Candle_ledger_graphql_t.Cfg_enabled -> Ok Configuration_enabled
  | Candle_ledger_graphql_t.Cfg_disabled ->
      let* reason =
        candle_require_opt_nonblank ~field:"policy.disabledReason"
          policy.pol_disabled_reason
      in
      Ok (Configuration_disabled { reason })

let candle_pricing_mode_to_string = function
  | Candle_ledger_graphql_t.Pricing_off -> "off"
  | Candle_ledger_graphql_t.Pricing_disabled -> "disabled"
  | Candle_ledger_graphql_t.Pricing_fixed -> "fixed"
  | Candle_ledger_graphql_t.Pricing_supply_scaled -> "supply_scaled"

let decode_candle_half_life ~field
    (half_life : Candle_ledger_graphql_t.candle_half_life) =
  match half_life.hl_mode, half_life.hl_hours with
  | Candle_ledger_graphql_t.Half_life_off, (Some _ | None) -> Ok Half_life_off
  | Candle_ledger_graphql_t.Half_life_decay, Some hours when hours > 0 ->
      Ok (Half_life_hours hours)
  | Candle_ledger_graphql_t.Half_life_decay, (Some _ | None) ->
      Error
        (Printf.sprintf
           "candleLedger.%s.halfLifeHours must be a positive integer" field)

let candle_unattributed_reason_to_string = function
  | Candle_ledger_graphql_t.Reason_no_candidates -> "no_candidates"
  | Candle_ledger_graphql_t.Reason_all_unrelated -> "all_unrelated"
  | Candle_ledger_graphql_t.Reason_no_related_keepers -> "no_related_keepers"
  | Candle_ledger_graphql_t.Reason_window_released -> "window_released"

let decode_candle_balance_graphql
    (row : Candle_ledger_graphql_t.candle_balance_row) =
  let* keeper = candle_nonblank ~field:"balances[].keeper" row.bal_keeper in
  let* balance_milli =
    candle_parse_nonneg_decimal_int ~field:"balances[].balanceMilli"
      row.bal_balance_milli
  in
  let* last_event_unix =
    candle_require_opt_finite_float ~field:"balances[].lastEventUnix"
      row.bal_last_event_unix
  in
  Ok
    {
      keeper;
      balance_milli;
      decayed_milli = row.bal_decayed_milli;
      last_event_unix;
      owned_items = row.bal_owned_items;
    }

let decode_candle_allocation_graphql
    (alloc : Candle_ledger_graphql_t.candle_allocation) =
  let* keeper = candle_nonblank ~field:"allocations[].keeper" alloc.alloc_keeper in
  let* amount_milli =
    candle_parse_nonneg_decimal_int ~field:"allocations[].amountMilli"
      alloc.alloc_amount_milli
  in
  let* weight =
    candle_require_nonneg_int ~field:"allocations[].weight" alloc.alloc_weight
  in
  Ok { keeper; amount_milli; weight }

let decode_candle_event_graphql (ev : Candle_ledger_graphql_t.candle_event) =
  let* at_unix =
    candle_require_finite_float ~field:"recentEvents[].atUnix" ev.ev_at_unix
  in
  let* kind =
    match ev.ev_kind with
    | Candle_ledger_graphql_t.Ev_paid ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* total_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].totalMilli"
            ev.ev_total_milli
        in
        let* allocations =
          decode_list "allocations" decode_candle_allocation_graphql
            ev.ev_allocations
        in
        Ok (Candle_paid { goal_id; total_milli; allocations })
    | Candle_ledger_graphql_t.Ev_purchased ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* item =
          candle_require_opt_nonblank ~field:"recentEvents[].item" ev.ev_item
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* equipped =
          match ev.ev_equipped with
          | Some b -> Ok b
          | None -> Error "candleLedger.recentEvents[].equipped is required"
        in
        Ok (Candle_purchased { keeper; item; amount_milli; equipped })
    | Candle_ledger_graphql_t.Ev_granted ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* reason =
          candle_require_opt_string ~field:"recentEvents[].reason" ev.ev_reason
        in
        Ok (Candle_granted { keeper; amount_milli; reason })
    | Candle_ledger_graphql_t.Ev_gifted ->
        let* from_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].fromKeeper"
            ev.ev_from_keeper
        in
        let* to_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].toKeeper"
            ev.ev_to_keeper
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* reason =
          candle_require_opt_string ~field:"recentEvents[].reason" ev.ev_reason
        in
        Ok (Candle_gifted { from_keeper; to_keeper; amount_milli; reason })
    | Candle_ledger_graphql_t.Ev_gifted_item ->
        let* from_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].fromKeeper"
            ev.ev_from_keeper
        in
        let* to_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].toKeeper"
            ev.ev_to_keeper
        in
        let* item =
          candle_require_opt_nonblank ~field:"recentEvents[].item" ev.ev_item
        in
        Ok (Candle_gifted_item { from_keeper; to_keeper; item })
    | Candle_ledger_graphql_t.Ev_equipped ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* slot =
          candle_require_opt_nonblank ~field:"recentEvents[].slot" ev.ev_slot
        in
        let* slot =
          Option.to_result
            ~none:
              (Printf.sprintf "candleLedger.recentEvents[].slot is unknown: %S"
                 slot)
            (Keeper_portrait_item.slot_of_id slot)
        in
        let* choice =
          candle_require_opt_nonblank ~field:"recentEvents[].choice" ev.ev_choice
        in
        Ok (Candle_equipped { keeper; slot; choice })
    | Candle_ledger_graphql_t.Ev_half_life_set -> (
        match ev.ev_half_life with
        | None -> Error "candleLedger.recentEvents[].halfLife is required"
        | Some half_life ->
            let* half_life =
              decode_candle_half_life ~field:"recentEvents[].halfLife" half_life
            in
            Ok (Candle_half_life_set half_life))
    | Candle_ledger_graphql_t.Ev_snapshot ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* title =
          candle_require_opt_string ~field:"recentEvents[].title" ev.ev_title
        in
        let* linked_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].linkedTaskCount"
            ev.ev_linked_task_count
        in
        Ok (Candle_snapshot { goal_id; title; linked_task_count })
    | Candle_ledger_graphql_t.Ev_payout_owed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        Ok (Candle_payout_owed { goal_id })
    | Candle_ledger_graphql_t.Ev_candidates ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let* candidate_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].candidateTaskCount"
            ev.ev_candidate_task_count
        in
        let* candidate_keeper_count =
          candle_require_opt_nonneg_int
            ~field:"recentEvents[].candidateKeeperCount"
            ev.ev_candidate_keeper_count
        in
        Ok
          (Candle_candidates
             {
               goal_id;
               observation;
               candidate_task_count;
               candidate_keeper_count;
             })
    | Candle_ledger_graphql_t.Ev_candidates_fenced ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let* candidate_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].candidateTaskCount"
            ev.ev_candidate_task_count
        in
        let* candidate_keeper_count =
          candle_require_opt_nonneg_int
            ~field:"recentEvents[].candidateKeeperCount"
            ev.ev_candidate_keeper_count
        in
        Ok
          (Candle_candidates_fenced
             {
               goal_id;
               observation;
               candidate_task_count;
               candidate_keeper_count;
             })
    | Candle_ledger_graphql_t.Ev_candidate_window_held ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].taskCount"
            ev.ev_task_count
        in
        Ok (Candle_window_held { goal_id; task_count })
    | Candle_ledger_graphql_t.Ev_candidate_window_released ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        Ok (Candle_window_released { goal_id })
    | Candle_ledger_graphql_t.Ev_unattributed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* reason =
          match ev.ev_unattributed_reason with
          | None ->
              Error "candleLedger.recentEvents[].unattributedReason is required"
          | Some r -> Ok (candle_unattributed_reason_to_string r)
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let diagnostic_hint = candle_nonblank_opt ev.ev_diagnostic_hint in
        Ok (Candle_unattributed { goal_id; reason; observation; diagnostic_hint })
    | Candle_ledger_graphql_t.Ev_payout_failed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* reason =
          candle_require_opt_nonblank ~field:"recentEvents[].reason" ev.ev_reason
        in
        let* failure =
          match reason with
          | "unreadable_due_date" ->
              let* due_date =
                candle_require_opt_nonblank ~field:"recentEvents[].dueDate"
                  ev.ev_due_date
              in
              Ok (Candle_unreadable_due_date due_date)
          | "judgment_refused" -> Ok Candle_judgment_refused
          | _ -> Error "candleLedger.recentEvents[].reason is not a payout failure"
        in
        Ok (Candle_payout_failed { goal_id; failure })
  in
  Ok { seq = ev.ev_seq; at_unix; kind }

let decode_candle_diagnostics_graphql
    (diag : Candle_ledger_graphql_t.candle_diagnostics) =
  let* unattributed_count =
    candle_require_nonneg_int ~field:"diagnostics.unattributedCount"
      diag.unattributed_count
  in
  let* backlog_fenced_count =
    candle_require_nonneg_int ~field:"diagnostics.backlogFencedCount"
      diag.backlog_fenced_count
  in
  let* zero_linked_tasks_goals =
    candle_require_nonneg_int ~field:"diagnostics.zeroLinkedTasksGoals"
      diag.zero_linked_tasks_goals
  in
  let* held_windows_count =
    candle_require_nonneg_int ~field:"diagnostics.heldWindowsCount"
      diag.held_windows_count
  in
  Ok
    {
      unattributed_count;
      backlog_fenced_count;
      zero_linked_tasks_goals;
      held_windows_count;
    }

let decode_candle_ledger_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Candle_ledger_graphql_t.query_root) =
    try
      Ok
        (Candle_ledger_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("candleLedger GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("candleLedger GraphQL JSON error: " ^ msg)
  in
  match root.Candle_ledger_graphql_t.candle_ledger with
  | Candle_ledger_graphql_t.CandleLedgerUnavailable u ->
      let reason =
        match candle_nonblank_opt (Some u.unavail_reason) with
        | Some r -> r
        | None -> "candle ledger unavailable"
      in
      Ok (Candle_ledger_unavailable { reason })
  | Candle_ledger_graphql_t.CandleLedgerReady ready ->
      let ledger_state =
        match ready.ledger_state with
        | Candle_ledger_graphql_t.State_present -> Ledger_present
        | Candle_ledger_graphql_t.State_missing -> Ledger_missing
      in
      let* total_events =
        candle_require_nonneg_int ~field:"totalEvents" ready.total_events
      in
      let balance_error = candle_nonblank_opt ready.balance_error in
      let* policy_configuration = decode_candle_configuration ready.policy in
      let pricing_mode =
        candle_pricing_mode_to_string ready.policy.pol_pricing_mode
      in
      let* half_life =
        decode_candle_half_life ~field:"policy.halfLife"
          ready.policy.pol_half_life
      in
      let* active_keepers =
        candle_require_nonneg_int ~field:"supply.activeKeepers"
          ready.supply.active_keepers
      in
      let* diagnostics = decode_candle_diagnostics_graphql ready.diagnostics in
      let* balances =
        decode_list "balances" decode_candle_balance_graphql ready.balances
      in
      let* recent_events =
        decode_list "recentEvents" decode_candle_event_graphql ready.recent_events
      in
      Ok
        (Candle_ledger_ready
           {
             ledger_state;
             total_events;
             balance_error;
             policy_configuration;
             pricing_mode;
             half_life;
             issued_milli = ready.supply.issued_milli;
             burned_milli = ready.supply.burned_milli;
             circulating_milli = ready.supply.circulating_milli;
             total_supply_milli = ready.supply.total_supply_milli;
             active_keepers;
             diagnostics;
             balances;
             recent_events;
           })

let decode_candle_ledger json =
  match decode_candle_ledger_read json with
  | Error _ as err -> err
  | Ok (Candle_ledger_ready ledger) -> Ok ledger
  | Ok (Candle_ledger_unavailable { reason }) ->
      Error ("candle ledger unavailable: " ^ reason)
