(* What a finished turn adds to the Keeper's running numbers: the usage
   totals, and the clocks of its scheduled cycle. *)

open Test_keeper_terminal_reason_typed_fixture
module Usage = Masc.Keeper_usage_resolution

let keeper = keeper_meta "usage-totals"

(* The fixtures' usage reports every cache count. *)
let reported_sample (usage : Agent_core.Types.api_usage)
  : Masc.Keeper_usage_resolution.sample
  =
  { input_tokens = usage.input_tokens
  ; output_tokens = usage.output_tokens
  ; cache_creation_input_tokens = Some usage.cache_creation_input_tokens
  ; cache_read_input_tokens = Some usage.cache_read_input_tokens
  ; cost_usd = usage.cost_usd
  }
;;

let usage ~input ~output ~cost =
  { Masc.Inference_utils.zero_usage with
    input_tokens = input
  ; output_tokens = output
  ; cost_usd = Some cost
  }
;;

let addressed_board_post : Masc.Keeper_world_observation.world_observation =
  let reactive_event : Masc.Keeper_world_observation.pending_board_event =
    { event_kind =
        Masc.Keeper_world_observation.(Board_post_created Addressed)
    ; post_id = "reactive-success"
    ; author = "peer"
    ; title = Some "Reactive wake"
    ; preview = Some "Continue ordinary work."
    ; hearth = None
    ; post_kind = Masc.Board.Human_post
    ; updated_at = 0.0
    ; explicit_mention = false
    ; matched_targets = []
    }
  in
    { pending_messages = []
    ; pending_board_events = [ reactive_event ]
    ; idle_seconds = 0
    ; active_goals = Ok []
    ; unclaimed_task_count = 0
    ; claimable_tasks = []
    ; scheduled_automation =
        Masc.Keeper_world_observation.empty_scheduled_automation_observation
    ; approval_authority =
        { revision = 1
        ; state = Masc.Keeper_world_observation.Approval_authority_complete
        ; pending = []
        }
    ; backlog_revision = Some { version = 1; assignments = Counts { claimed = 0; in_progress = 0; awaiting_verification = 0 } }
    ; running_keeper_fiber_count = 0
    ; connected_surfaces = []
    ; connected_surface_failures = []
    ; own_recent_board_posts = []
    ; fleet_messages = []
    ; own_recent_actions = Ok []
    }
;;

(* One provider reading committed the way a finished turn commits it. Cost
   comes from the readings, apart from the token totals. *)
let after_turn
      ?(usage = Masc.Inference_utils.zero_usage)
      ?(basis = Usage.Per_request)
      (prior : KMC.keeper_meta)
  =
  let usage_scope =
    match basis with
    | Usage.Per_request -> Runtime_usage_scope.Per_request
    | Usage.Turn_total -> Runtime_usage_scope.Turn_total
    | Usage.Conversation_counter _ -> Runtime_usage_scope.Conversation_cumulative
    | Usage.Unavailable -> Runtime_usage_scope.Usage_scope_unavailable
  in
  let usage_resolution, usage_cursor =
    Usage.resolve_in
      ~cursor:prior.runtime.usage_cursor
      ~basis
      ~observation:(Some (reported_sample usage))
      ~observed_at:42.0
  in
  let updated =
    Masc.Keeper_unified_metrics.update_metrics_from_result
      prior
      ~latency_ms:1
      ~observation:addressed_board_post
      ~usage_resolution
      ~usage_cursor
      ~is_autonomous_turn:false
      (run_result ~usage ~usage_scope ())
  in
  let reading : Masc.Keeper_turn_spend.reading =
    { reading_index = 0
    ; response_id = "metric-fixture"
    ; ordinal = 1
    ; model = "fixture"
    ; basis
    ; task = Recorded_task None
    ; observation = Some (reported_sample usage)
    ; count_after = Masc.Keeper_turn_spend.Count_continues
    }
  in
  let attempt : Masc.Keeper_turn_spend.attempt =
    { routing_run_id = "metric-fixture"
    ; runtime_id = "fixture"
    ; lane_attempt_index = 0
    ; readings = [ reading ]
    }
  in
  let resolved : Masc.Keeper_turn_spend.resolved =
    { routing_run_id = attempt.routing_run_id
    ; runtime_id = attempt.runtime_id
    ; lane_attempt_index = 0
    ; reading
    ; resolution = usage_resolution
    }
  in
  let cost =
    Result.get_ok (Masc.Keeper_turn_spend.cost_coverage ~resolved:[ resolved ] [ attempt ])
  in
  let total_cost_usd =
    Result.get_ok (Keeper_cost_coverage.add prior.runtime.usage.total_cost_usd cost)
  in
  KMC.map_usage (fun usage -> { usage with total_cost_usd }) updated
;;

let with_cycle (meta : KMC.keeper_meta) proactive_rt =
  { meta with runtime = { meta.runtime with proactive_rt } }
;;

let test_an_answer_clears_a_failed_cycle () =
  let last_reason ~outcome reason =
    let cycle =
      { keeper.runtime.proactive_rt with last_outcome = outcome; last_reason = reason }
    in
    (after_turn (with_cycle keeper cycle)).runtime.proactive_rt.last_reason
  in
  Alcotest.(check string)
    "a typed failure is cleared"
    "unified:reactive_success"
    (last_reason ~outcome:KMC.Proactive_error "provider failure detail");
  let error_like = "unified:error:display text is not state" in
  Alcotest.(check string)
    "text that only looks like a failure stays"
    error_like
    (last_reason ~outcome:KMC.Proactive_text_response error_like)
;;

(* A visible reply to a wake is a turn, not a scheduled cycle: the turn clock
   moves, the cycle clock and count stay. *)
let test_an_answer_is_not_a_scheduled_cycle () =
  let then_ = 5.0 in
  let prior =
    with_cycle keeper { keeper.runtime.proactive_rt with last_ts = then_ }
    |> KMC.map_usage (fun usage -> { usage with last_turn_ts = then_ })
  in
  let after = (after_turn prior).runtime in
  Alcotest.(check (float 0.0)) "the cycle clock" then_ after.proactive_rt.last_ts;
  Alcotest.(check int)
    "the cycle count"
    prior.runtime.proactive_rt.count_total
    after.proactive_rt.count_total;
  check "the turn clock moves" (after.usage.last_turn_ts > then_)
;;

(* A Keeper that only answers wakes is not idle since its last scheduled
   cycle. *)
let test_idle_counts_from_the_last_turn_of_any_kind () =
  let now = Unix.gettimeofday () in
  let meta =
    with_cycle
      { keeper with created_at = "2020-01-01T00:00:00Z" }
      { keeper.runtime.proactive_rt with last_ts = now -. 10_000.0 }
    |> KMC.map_usage (fun usage -> { usage with last_turn_ts = now -. 10.0 })
  in
  check "idle seconds" (Masc.Keeper_world_observation_inputs.compute_idle_seconds ~meta < 1_000)
;;

let conversation ?(runtime_id = "antigravity") ?(conversation_id = "conversation-1") position =
  Usage.Conversation_counter { runtime_id; conversation_id; position }
;;

let keeper_with_totals =
  KMC.map_usage
    (fun usage ->
       { usage with
         total_input_tokens = 100
       ; total_output_tokens = 20
       ; total_tokens = 120
       ; total_cost_usd =
           Result.get_ok (Keeper_cost_coverage.unobserved_history ~known_cost_usd:1.5)
       })
    keeper
;;

let check_totals label (meta : KMC.keeper_meta) (input, output, cost) =
  let usage = meta.runtime.usage in
  Alcotest.(check int) (label ^ ": input") input usage.total_input_tokens;
  Alcotest.(check int) (label ^ ": output") output usage.total_output_tokens;
  Alcotest.(check (float 0.000_001)) (label ^ ": cost") cost usage.total_cost_usd.known_cost_usd
;;

(* The counter covers the whole conversation, so each turn adds what the
   counter moved by. #32463: when it goes backwards that turn adds nothing and
   the next one counts from the lower value; kept on the old peak, the totals
   stood still until the counter passed it again. The price is that a value
   that was only briefly lower is charged again, once, on the way back up. *)
let test_a_conversation_counter () =
  let turn label ~position ~counter:(input, output, cost) ~status ~totals prior =
    let after = after_turn ~usage:(usage ~input ~output ~cost) ~basis:(conversation position) prior in
    check_totals label after totals;
    Alcotest.(check (option string))
      (label ^ ": status")
      (Some (Usage.status_to_string status))
      (Option.map
         (fun (resolution : Usage.t) -> Usage.status_to_string resolution.status)
         after.runtime.last_usage_resolution);
    after
  in
  let first =
    turn "the first turn" ~position:Usage.Fresh ~counter:(9_000, 900, 12.0) ~status:Usage.Exact
      ~totals:(9_100, 920, 13.5) keeper_with_totals
  in
  check
    "the raw counter stays readable"
    (first.runtime.usage.last_input_tokens = 9_000
     && first.runtime.usage.last_output_tokens = 900);
  let resumed = turn ~position:Usage.Resumed in
  let (_ : KMC.keeper_meta) =
    resumed "the counter climbs" ~counter:(9_500, 940, 12.4) ~status:Usage.Exact
      ~totals:(9_600, 960, 13.9) first
  in
  let (_ : KMC.keeper_meta) =
    resumed "the counter falls" ~counter:(4_000, 400, 12.0) ~status:Usage.Counter_regressed
      ~totals:(9_100, 920, 13.5) first
    |> resumed "it climbs again" ~counter:(4_500, 450, 12.3) ~status:Usage.Exact
         ~totals:(9_600, 970, 13.8)
    |> resumed "it passes the old peak" ~counter:(9_500, 950, 12.3) ~status:Usage.Exact
         ~totals:(14_600, 1_470, 13.8)
  in
  ()
;;

let first_reading = reported_sample (usage ~input:9_000 ~output:900 ~cost:12.0)

(* The cursors after [first_reading] opened a conversation. *)
let opened_conversation =
  lazy
    (snd
       (Usage.resolve_in
          ~cursor:Usage.empty_cursors
          ~basis:(conversation Usage.Fresh)
          ~observation:(Some first_reading)
          ~observed_at:42.0))
;;

let test_a_counter_without_a_usable_baseline () =
  let refused label ~cursor ~basis ~status sample =
    let resolution, cursors =
      Usage.resolve_in ~cursor ~basis ~observation:(Some sample) ~observed_at:43.0
    in
    check
      label
      (resolution.status = status
       && Option.is_none resolution.delta
       && Option.map
            (fun (cursor : Usage.cursor) -> cursor.cumulative)
            (Usage.find_cursor cursors ~runtime_id:"antigravity" ~conversation_id:"conversation-1")
          = Some sample)
  in
  let basis = conversation Usage.Resumed in
  refused "a restart lost the baseline" ~cursor:Usage.empty_cursors ~basis
    ~status:Usage.Baseline_missing first_reading;
  let cursor = Lazy.force opened_conversation in
  refused "fewer tokens" ~cursor ~basis ~status:Usage.Counter_regressed
    { first_reading with input_tokens = 8_999 };
  refused "a lower cost" ~cursor ~basis ~status:Usage.Counter_regressed
    { first_reading with input_tokens = 9_500; output_tokens = 940; cost_usd = Some 11.0 }
;;

let test_a_second_conversation_keeps_the_first () =
  let resolution, cursors =
    Usage.resolve_in
      ~cursor:(Lazy.force opened_conversation)
      ~basis:
        (conversation
           ~runtime_id:"antigravity-next"
           ~conversation_id:"conversation-2"
           Usage.Fresh)
      ~observation:(Some first_reading)
      ~observed_at:45.0
  in
  let has runtime_id conversation_id =
    Option.is_some (Usage.find_cursor cursors ~runtime_id ~conversation_id)
  in
  check "the whole first reading counts" (resolution.delta = Some first_reading);
  check "the new cursor" (has "antigravity-next" "conversation-2");
  check "the earlier cursor" (has "antigravity" "conversation-1")
;;

let test_per_request_usage () =
  check_totals
    "each reading is added"
    (after_turn ~usage:(usage ~input:40 ~output:2 ~cost:0.25) keeper_with_totals)
    (140, 22, 1.75)
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "a wake answered"
    , [ case "clears a failed cycle" test_an_answer_clears_a_failed_cycle
      ; case "is not a scheduled cycle" test_an_answer_is_not_a_scheduled_cycle
      ; case "ends the idle time" test_idle_counts_from_the_last_turn_of_any_kind
      ] )
  ; ( "usage totals"
    , [ case "a conversation counter" test_a_conversation_counter
      ; case "a counter without a usable baseline" test_a_counter_without_a_usable_baseline
      ; case "a second conversation" test_a_second_conversation_keeps_the_first
      ; case "usage per request" test_per_request_usage
      ] )
  ]
;;
