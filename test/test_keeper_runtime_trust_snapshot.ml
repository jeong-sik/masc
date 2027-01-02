module K = Masc.Keeper_runtime_trust_snapshot
module O = Masc.Keeper_status_detail_observability
module P = Masc.Otel_metric_store
module Receipt = Masc.Keeper_execution_receipt

let receipt_disposition =
  Alcotest.(
    option
      (pair
         (testable
            (fun ppf kind ->
               Format.pp_print_string ppf (Receipt.operator_disposition_kind_to_string kind))
            ( = ))
         (testable
            (fun ppf reason ->
               Format.pp_print_string ppf (Receipt.operator_disposition_reason_to_string reason))
            ( = ))))
;;

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/"
  then ()
  else if Sys.file_exists dir
  then ()
  else (
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755)
;;

let temp_dir () =
  let dir = Filename.temp_file "runtime_trust_decision_drop_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)
;;

let runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]

[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "runtime_trust_snapshot_runtime_" ".toml" in
  write_file path runtime_toml;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e
;;

let make_meta name : Masc.Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
          [ "name", `String name
          ; "trace_id", `String ("trace-" ^ name)
          ])
  with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("meta fixture failed: " ^ err)
;;

(* The trust the detailed status answers with. *)
let detail_trust ~config ~meta = (K.observe_status ~config ~meta).trust

(* Receipt disposition is tested with a live keeper. Without an entry the
   status bridge correctly reports keepalive_stopped even for a Pass receipt. *)
let snapshot_with_running_keeper ~(config : Masc.Workspace.config)
    ~(meta : Masc.Keeper_meta_contract.keeper_meta) =
  let snapshot () = K.For_testing.snapshot_json_inner_with_pending_reader
    ~read_pending:Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
    ~config ~meta in
  let stopped = snapshot () in
  Alcotest.(check bool) "a stopped keeper still requires attention" true
    Yojson.Safe.Util.(stopped |> member "needs_attention" |> to_bool);
  Alcotest.(check string) "stopped attention has its own cause" "keepalive_stopped"
    Yojson.Safe.Util.(stopped |> member "attention_reason" |> to_string);
  let entry =
    Masc.Keeper_registry.For_testing.register
      ~base_path:config.base_path meta.name meta
  in
  Fun.protect
    ~finally:(fun () -> ignore (Masc.Keeper_registry.unregister_exact entry))
    (fun () ->
      Alcotest.(check bool) "fixture keeper is Running" true
        (Masc.Keeper_registry.is_running ~base_path:config.base_path meta.name);
      snapshot ())
;;

let test_trust_blocker_uses_structured_state () =
  let module Core = Masc.Keeper_runtime_trust_snapshot_core in
  let decide blocker =
    Core.decide
      { approval_queue = Core.Approval_queue_available 0
      ; runtime_blocker_class = blocker
      ; receipt_operator_disposition = None
      ; status_attention = None
      ; terminal = None
      ; turn_issue = None
      }
  in
  let healthy = decide None in
  Alcotest.(check string) "no blocker is healthy" "healthy"
    (Core.disposition_reason_to_wire healthy.disposition_reason);
  let blocked = decide (Some Masc.Keeper_status_bridge.Blocked_by_unresolved_fiber) in
  Alcotest.(check string) "an unresolved fiber is a critical block"
    "critical_block" (Core.disposition_reason_to_wire blocked.disposition_reason);
  Alcotest.(check bool) "blocker requires attention" true blocked.needs_attention;
  (* Each of these classes shows under the name the bridge gives it, so no two
     of them read alike (#43018). *)
  List.iter
    (fun (blocker_class, name) ->
       let model = decide (Some blocker_class) in
       Alcotest.(check string)
         (name ^ " shows under its own name")
         name
         (Core.disposition_reason_to_wire model.disposition_reason);
       Alcotest.(check bool) (name ^ " requires attention") true model.needs_attention;
       Alcotest.(check (option string))
         (name ^ " is the attention reason when the bridge gives none")
         (Some name)
         (Option.map Core.attention_reason_to_wire model.attention_reason))
    Masc.Keeper_status_bridge.
      [ Blocked_by_heartbeat_failures, "heartbeat_failures"
      ; Blocked_by_turn_failures, "turn_failures"
      ; Blocked_by_provider_runtime_error, "provider_runtime_error"
      ; Blocked_by_effect_review, "effect_review_required"
      ; Blocked_by_turn_configuration_error, "turn_configuration_error"
      ; Blocked_by_exception, "exception"
      ; Blocked_by_operator_interrupt, "operator_interrupt"
      ; Blocked_by_sandbox_lane, "sandbox_lane_failed"
      ];
  let turn_failures = decide (Some Masc.Keeper_status_bridge.Blocked_by_turn_failures) in
  (* No receipt is shown in any of these, so there is no operator
     disposition to relay. A kind derived from the blocker would be a guess. *)
  List.iter
    (fun (label, (model : Core.t)) ->
       Alcotest.check receipt_disposition
         (label ^ " relays no operator disposition")
         None
         model.receipt_operator_disposition)
    [ "no blocker", healthy
    ; "named blocker", blocked
    ; "turn failures", turn_failures
    ]
;;

let test_trust_relays_only_a_shown_receipt_operator_disposition () =
  let module Core = Masc.Keeper_runtime_trust_snapshot_core in
  let fenced_receipt =
    Receipt.Disp_effect_review_required, Receipt.Reason_provider_attempt_effect_fenced
  in
  let decide approval_queue =
    Core.decide
      { approval_queue
      ; runtime_blocker_class = None
      ; receipt_operator_disposition = Some fenced_receipt
      ; status_attention = None
      ; terminal = None
      ; turn_issue = None
      }
  in
  let shown = decide (Core.Approval_queue_available 0) in
  Alcotest.check receipt_disposition
    "a shown receipt's operator disposition is relayed as written"
    (Some fenced_receipt) shown.receipt_operator_disposition;
  Alcotest.(check string) "an effect review shows as an alert" "Alert"
    (Masc.Keeper_trust_disposition.to_wire shown.disposition);
  Alcotest.(check bool) "an effect review needs attention" true shown.needs_attention;
  let pending = decide (Core.Approval_queue_available 2) in
  Alcotest.(check string) "a pending approval takes the display"
    "pending_operator_decision" (Core.disposition_reason_to_wire pending.disposition_reason);
  Alcotest.check receipt_disposition
    "a receipt the snapshot does not show is not relayed"
    None pending.receipt_operator_disposition
;;

let with_turn_sources name test =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  init_runtime_default_for_tests ();
  let root = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  Masc_test_deps.with_workspace root @@ fun () ->
  let config = Masc.Workspace.default_config root in
  let meta = make_meta name in
  let entry = Masc.Keeper_registry.For_testing.register ~base_path:root name meta in
  Fun.protect
    ~finally:(fun () -> ignore (Masc.Keeper_registry.unregister_exact entry))
    (fun () ->
       let store = Masc.Keeper_types_support.keeper_execution_receipt_store config name in
       let append receipt = Dated_jsonl.append store (`Assoc receipt) in
       let observe ?(during_pending = Fun.id) () =
         let full =
           K.For_testing.snapshot_json_inner_with_pending_reader
             ~read_pending:(fun ~base_path:_ -> during_pending (); Ok []) ~config ~meta
         in
         K.summary_json ~words:true ~config ~meta, full
       in
       test config (Keeper_id.Trace_id.to_string meta.runtime.trace_id) append observe)
;;

let effect_receipt ~trace ~turn ~ended_at ~reason ~code =
  [ "trace_id", `String trace; "turn_count", `Int turn
  ; "ended_at", `String ended_at; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Error)
  ; "terminal_reason_code", `String code
  ; "operator_disposition", `String "effect_review_required"
  ; "operator_disposition_reason", `String reason
  ; "runtime", `Assoc [ "selected_model", `String "receipt-model"; "outcome", `String "failed" ]
  ]
;;

let with_composite name test =
  with_turn_sources name @@ fun config trace append _ ->
  let entry () = Option.get (Masc.Keeper_registry.get ~base_path:config.base_path name) in
  let read () =
    Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config (entry ())
  in
  let live ~stop =
    let observation_token = Masc.Keeper_turn_observation_token.fresh () in
    Masc.Keeper_registry.mark_turn_started ~observation_token ~turn_id:7
      ~base_path:config.base_path ~wake:Masc.Keeper_registry.Proactive_tick name;
    Atomic.set (entry ()).fiber_stop stop
  in
  test trace append live read
;;

let composite_failure ~trace ~turn ~at ~code fields =
  [ "trace_id", `String trace; "turn_count", `Int turn
  ; "ended_at", `String at; "recorded_at", `String at
  ; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Error)
  ; "terminal_reason_code", `String code ] @ fields
;;

let config_action =
  [ "operator_disposition", `String "operator_action_required"
  ; "operator_disposition_reason", `String "config_invalid" ]
;;

let test_composite_refuses_malformed () =
  with_composite "invalid-claim" @@ fun trace append _ read ->
  let open Yojson.Safe.Util in
  List.iter (fun fields ->
    append (composite_failure ~trace ~turn:1 ~at:"2026-01-01T00:00:00Z" ~code:"opaque" fields);
    let state = read () in
    let execution = member "execution" state in
    List.iter (fun key ->
      Alcotest.(check bool) ("no partial claim " ^ key) true (member key execution = `Null))
      ["operator_disposition"; "operator_disposition_reason"];
    Alcotest.(check string) "keep the recorded code as diagnostic data" "opaque"
      (state |> member "runtime_attention" |> member "reason" |> to_string))
    [ [ "operator_disposition", `String "pass"; "operator_disposition_reason", `String "config_invalid" ]
    ; ("operator_disposition_reason", `String "config_invalid") :: config_action ]
;;

(* Whoever follows the advice sends its action and payload as they stand, so the
   operator action has to take them and show the preview that came with them. *)
let advised_action item =
  let open Yojson.Safe.Util in
  let request =
    `Assoc
      [ "action_type", member "action_type" item
      ; "target_type", member "target_type" item
      ; "target_id", member "target_id" item
      ; "payload", member "suggested_payload" item
      ]
  in
  match Operator_control_action.action_request_of_args ~actor:"fleet_fsm" request with
  | Error error -> Alcotest.failf "the operator action refuses the advice: %s" error
  | Ok staged ->
    Alcotest.(check string) "the preview is the one the action shows"
      (Yojson.Safe.to_string (Operator_control_action.preview_of_action staged))
      (Yojson.Safe.to_string (member "preview" item));
    member "action_type" item |> to_string
;;

(* Use the same observer and action builder as the composite endpoint.
   Keep the sample clock deterministic, including the idle-age field. *)
let with_advice ?(prepare = fun _ _ _ -> ()) name test =
  with_turn_sources name @@ fun config trace append _ ->
  prepare config trace append;
  let module Claims = Server_dashboard_http_composite_claims in
  let module Observer = Masc.Keeper_composite_observer in
  let module Queue = Keeper_event_queue in
  let entry = Option.get (Masc.Keeper_registry.get ~base_path:config.base_path name) in
  let origin = 1_700_000_000. in
  let window = Env_config_runtime.Dashboard.keeper_action_stale_sec () in
  let execution = Claims.observe_execution ~config ~keeper_name:name in
  let read ?(pending = []) ?(started = origin) ?(last = 0.)
      ?(stop = false) ?reported ?failure ?(now = origin +. window) conditions =
    let phase = Option.value reported ~default:(Keeper_state_machine.derive_phase conditions) in
    let meta = entry.meta in
    let runtime = meta.runtime in
    let usage = { runtime.usage with last_turn_ts = last } in
    let meta = { meta with runtime = {runtime with usage}; paused = conditions.operator_paused } in
    let queue =
      List.fold_left (fun q arrived_at ->
        Queue.enqueue q { post_id = string_of_float arrived_at; urgency = Normal;
                          arrived_at; payload = Bootstrap })
        Queue.empty pending
    in
    let entry =
      { entry with meta; phase; conditions; started_at = started; last_failure_reason = failure
      ; fiber_stop = Atomic.make stop; event_queue = Atomic.make queue }
    in
    let snapshot = Observer.observe ~now entry in
    let attention = Claims.composite_runtime_attention ~config ~entry ~snapshot ~execution in
    let snapshot = Observer.snapshot_to_json snapshot in
    let actions =
      Server_dashboard_http_composite_recommendations.composite_recommended_actions_json
        ~keeper_name:name ~attention
      |> Yojson.Safe.Util.to_list
      |> List.map advised_action
    in
    snapshot, Claims.composite_runtime_attention_json attention ~snapshot, actions
  in
  test origin window read
;;

let test_normal_wait () =
  with_advice "normal-wait" @@ fun _ _ read ->
  let open Keeper_state_machine in
  let running = {default_conditions with fiber_alive = true} in
  List.iter (fun conditions ->
    let _, attention, actions = read conditions in
    Alcotest.(check (list string)) "no recovery without a crash or pending work" [] actions;
    Alcotest.(check bool) "no intervention" false
      Yojson.Safe.Util.(attention |> member "needs_attention" |> to_bool))
    [ running; {running with operator_paused = true}
    ; {default_conditions with launch_pending = true}
    ; {default_conditions with restart_requested = true}
    ; {default_conditions with stop_requested = true; drain_complete = true}
    ; {default_conditions with operator_paused = true} ]
;;

let test_recovery_evidence () =
  with_advice "recovery-evidence" @@ fun _ _ read ->
  let module Catalog = Masc.Operator_action_catalog in
  let open Keeper_state_machine in
  let probe = Catalog.to_string Keeper_probe in
  let _, _, crashed = read default_conditions in
  Alcotest.(check (list string)) "a confirmed crash permits controlled recovery"
    (List.sort String.compare [probe; Catalog.to_string Keeper_recover])
    (List.sort String.compare crashed);
  List.iter (fun (_, _, actions) ->
    Alcotest.(check (list string)) "only request a fresh observation" [probe] actions)
    [ read ~stop:true default_conditions
    ; read {default_conditions with stop_requested = true}
    ; read ~reported:Crashed {default_conditions with fiber_alive = true} ]
;;

let test_retry_action () =
  with_composite "retry-action" @@ fun trace append _ read ->
  append (composite_failure ~trace ~turn:5 ~at:"2026-01-01T00:00:00Z" ~code:"api_error_rate_limited"
    [ "operator_disposition", `String "retry_later"
    ; "operator_disposition_reason", `String "provider_runtime_error"
    ; "error", `Assoc ["kind", `String "provider"] ]);
  let open Yojson.Safe.Util in
  let state = read () in
  let attention = member "runtime_attention" state in
  Alcotest.(check bool) "a valid retry is current" true
    (member "execution_current" attention |> to_bool);
  Alcotest.(check bool) "the raw error does not turn a retry into a human action" false
    (member "blocked" attention |> to_bool);
  Alcotest.(check bool) "retry without a new turn from an operator" true
    (member "recommended_actions" state = `List [])
;;

let test_setup_probe () =
  with_advice "setup-probe" @@ fun _ _ read ->
  let module Catalog = Masc.Operator_action_catalog in
  let failure = Masc.Keeper_registry.Turn_configuration_error
    {code = "invalid"; field = None; detail = "configuration"} in
  let open Keeper_state_machine in
  let running = {default_conditions with fiber_alive = true} in
  List.iter (fun conditions ->
    let _, attention, actions = read ~failure conditions in
    Alcotest.(check bool) "the setup problem stays visible" true
      Yojson.Safe.Util.(member "blocked" attention |> to_bool);
    Alcotest.(check (list string)) "do not start a turn to fix an invalid setup"
      [Catalog.to_string Keeper_probe] actions)
    [running; {running with operator_paused = true};
     {default_conditions with stop_requested = true; drain_complete = true}]
;;

let test_recovery_blocker () =
  with_advice "blocked-recovery" @@ fun _ _ read ->
  let module Catalog = Masc.Operator_action_catalog in
  let module Registry = Masc.Keeper_registry in
  let open Keeper_state_machine in
  List.iter (fun failure ->
    let _, attention, actions = read ~failure default_conditions in
    Alcotest.(check bool) "a human still owns this blocker" true
      Yojson.Safe.Util.(member "blocked" attention |> to_bool);
    Alcotest.(check (list string)) "no restart before cleanup" [Catalog.to_string Keeper_probe] actions)
    Registry.[Fiber_unresolved Unexpected; Fiber_unresolved Cancelled_by_parent; Exception "unsettled"];
  let _, quiet, actions = read ~failure:Registry.Operator_interrupt
      {default_conditions with fiber_alive = true} in
  Alcotest.(check bool) "a deliberate interrupt needs no repair" false
    Yojson.Safe.Util.(member "blocked" quiet |> to_bool);
  Alcotest.(check (list string)) "no extra turn" [] actions
;;

let test_pending_age () =
  with_advice "pending-age" @@ fun origin window read ->
  let module Catalog = Masc.Operator_action_catalog in
  let open Keeper_state_machine in
  let running = {default_conditions with fiber_alive = true} in
  (* Positive windows smaller than a tick of the epoch clock cannot
     expire before the first representable sample after arrival. *)
  let boundary =
    if window = 0. then origin else Float.max (Float.succ origin) (origin +. window)
  in
  let recent = boundary in
  let pending = [origin; recent] in
  let snapshot, attention, actions = read ~pending ~now:boundary ~last:origin running in
  Alcotest.(check (list string)) "at the configured boundary inspect without waking"
    [Catalog.to_string Keeper_probe] actions;
  let open Yojson.Safe.Util in
  Alcotest.(check int) "one observation clock" (int_of_float (boundary -. origin))
    (member "idle_seconds" snapshot |> to_int);
  Alcotest.(check (float 0.)) "head of this queue" origin
    (snapshot |> member "run_state" |> member "queue_head_arrived_at" |> to_float);
  Alcotest.(check (float 0.)) "runtime policy" window
    (member "stale_after_s" attention |> to_float);
  let check_clear (_, _, actions) =
    Alcotest.(check (list string)) "no idle diagnosis without measured overdue work" [] actions
  in
  if window > 0. then
    List.iter check_clear
      [ read ~pending ~now:boundary ~started:recent running
      ; read ~pending ~now:boundary ~last:recent running
      ; read ~pending:[recent; origin] ~now:boundary running
      ; read ~pending ~now:(Float.pred boundary) running ];
  List.iter check_clear
    [ read ~pending:[Float.succ boundary] running
    ; read ~pending:[Float.nan] running
    ; read ~pending:[0.] running ]
;;

let test_composite_stop () =
  with_composite "stopping" @@ fun trace append live read ->
  append (composite_failure ~trace ~turn:6 ~at:"2026-01-01T00:00:00Z" ~code:"opaque" config_action);
  live ~stop:true;
  let open Yojson.Safe.Util in
  let state = read () in
  let attention = member "runtime_attention" state in
  Alcotest.(check bool) "previous receipt" false (member "execution_current" attention |> to_bool);
  Alcotest.(check string) "stop controls attention" "stop_requested" (member "state" attention |> to_string);
  Alcotest.(check string) "stop controls the source" "registry_fiber_stop" (member "source" attention |> to_string)
;;

let test_composite_identity ~current () =
  with_composite (if current then "precise" else "delayed") @@ fun trace append live read ->
  live ~stop:false;
  let open Yojson.Safe.Util in
  let started = read () |> member "live_turn" |> member "started_at" |> to_float in
  let turn, at =
    if current then 7, Float.floor started -. 1. else 6, Float.ceil started +. 1.
  in
  append (composite_failure ~trace ~turn ~at:(Masc_domain.iso8601_of_unix_seconds at)
      ~code:"opaque" config_action);
  let attention = read () |> member "runtime_attention" in
  Alcotest.(check bool) "Keeper turn identity outranks wall-clock order" current
    (member "execution_current" attention |> to_bool);
  Alcotest.(check bool) "only the current receipt can block" current
    (member "blocked" attention |> to_bool)
;;

let test_composite_retired () =
  with_composite "new-owner" @@ fun _ append _ read ->
  append (composite_failure ~trace:"retired" ~turn:7 ~at:"2026-01-01T00:00:00Z"
      ~code:"opaque" config_action);
  let open Yojson.Safe.Util in
  let state = read () in
  Alcotest.(check bool) "keep the prior receipt" true
    (state |> member "execution" |> member "latest_receipt_present" |> to_bool);
  Alcotest.(check bool) "a different trace has no current action" false
    (state |> member "runtime_attention" |> member "blocked" |> to_bool)
;;

let with_failure_turn ?failure name test =
  with_turn_sources name @@ fun config trace append _ ->
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  let get () = Option.get (Registry.get ~base_path name) in
  let failure =
    Option.value failure ~default:(Registry.Turn_configuration_error
      { code = "missing_env_var"; field = Some "FIELD"; detail = "fixture" })
  in
  Registry.set_failure_reason ~base_path name (Some failure);
  let observation_token = Masc.Keeper_turn_observation_token.fresh () in
  Registry.mark_turn_started ~observation_token ~turn_id:7
    ~base_path ~wake:Registry.Chat_request name;
  let finish () = Registry.mark_turn_finished ~observation_token ~base_path name in
  let repeat () = Registry.set_failure_reason ~base_path name (Some failure) in
  test config trace get append finish repeat
;;

let test_failure_order () =
  with_failure_turn "inherited" @@ fun config trace get _ finish repeat ->
  let module Registry = Masc.Keeper_registry in
  let prior () =
    Option.map (fun (id, turn) -> Keeper_id.Trace_id.to_string id, turn)
      (get ()).failure_precedes_turn
  in
  let check = Alcotest.(check (option (pair string int))) in
  check "the new turn inherited the earlier report" (Some (trace, 7)) (prior ());
  finish ();
  check "the completed turn still follows that failure" (Some (trace, 7)) (prior ());
  repeat ();
  check "the same cause reported again is a new observation" None (prior ());
  let entry = get () in
  let observation_token = Masc.Keeper_turn_observation_token.fresh () in
  let base_path = config.base_path in
  Registry.mark_turn_started ~observation_token ~turn_id:8
    ~base_path ~wake:Registry.Chat_request entry.name;
  check "next turn" (Some (trace, 8)) (prior ());
  Alcotest.(check bool) "exact update applied" true
    (Registry.set_failure_reason_exact entry ~site:"test_failure_order" None);
  check "clearing the reason clears its ordering" None (prior ());
  Registry.mark_turn_finished ~observation_token ~base_path entry.name
;;

let test_failure_order_at_finish () =
  with_failure_turn "reasserted" @@ fun config trace get _ finish repeat ->
  let module Registry = Masc.Keeper_registry in
  repeat ();
  finish ();
  Alcotest.(check bool) "finishing cannot restore a superseded ordering" true
    (Option.is_none (get ()).failure_precedes_turn);
  let observation_token = Masc.Keeper_turn_observation_token.fresh () in
  let base_path = config.base_path and name = (get ()).name in
  Registry.mark_turn_started ~observation_token ~turn_id:8
    ~base_path ~wake:Registry.Chat_request name;
  finish ();
  let current =
    Option.map (fun (id, turn) -> Keeper_id.Trace_id.to_string id, turn)
      (get ()).failure_precedes_turn
  in
  Alcotest.(check (option (pair string int))) "old token cannot disturb the new order"
    (Some (trace, 8)) current;
  Registry.mark_turn_finished ~observation_token ~base_path name
;;

let observed_roster config (entry : Masc.Keeper_registry.registry_entry) =
  Masc.Keeper_tool_surface_ops.ready_row ~runtime_class:"keeper"
    ~now:(Time_compat.now ()) config
    ~name:(Result.get_ok (Keeper_id.Keeper_name.of_string entry.name)) entry.meta ~group:None
  |> Option.get
;;

let test_effect_after_failure_streak () =
  let failure = Masc.Keeper_registry.Turn_consecutive_failures 1 in
  with_failure_turn ~failure "supersede-streak" @@ fun config trace get append _ _ ->
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-01-01T00:00:00Z"
    ~reason:"terminal_effect_failed" ~code:"opaque");
  let entry = get () in
  let trust = K.summary_json ~words:true ~config ~meta:entry.meta in
  let open Yojson.Safe.Util in
  Alcotest.(check (option string)) "earlier streak cannot hide effect review"
    (Some "review_effect_before_retry") (member "next_human_action" trust |> to_string_option);
  Alcotest.(check bool) "the original registry observation stays in the registry" true
    ((get ()).last_failure_reason = Some failure)
;;

let test_receipt_setup_attention () =
  with_failure_turn "current-setup" @@ fun config trace get append _ _ ->
  let module Bridge = Masc.Keeper_status_bridge in
  let entry = get () in
  List.iter (fun (wire, expected) ->
    append (composite_failure ~trace ~turn:7 ~at:"2026-01-01T00:00:00Z" ~code:"opaque"
      [ "operator_disposition", `String "operator_action_required"
      ; "operator_disposition_reason", `String wire ]);
    let reading = Bridge.read_runtime config entry.meta ~registry_entry:(Some (get ())) in
    Alcotest.(check bool) ("current blocker for " ^ wire) true
      (Option.exists (fun (fault : Bridge.runtime_blocker_surface) ->
        fault.blocker_class = expected && Bridge.runtime_blocker_signature fault = None) reading.fault);
    let runtime = (K.observe_status ~config ~meta:entry.meta).runtime in
    let open Yojson.Safe.Util in
    Alcotest.(check (option string)) "snapshot and detailed status agree"
      (Some (Bridge.runtime_blocker_class_to_string expected))
      (member "runtime_blocker_class" runtime |> to_string_option))
    Bridge.[ "config_invalid", Blocked_by_turn_configuration_error
           ; "authorization_refused", Blocked_by_turn_configuration_error
           ; "official_client_session_refused", Blocked_by_turn_failures
           ; "provider_runtime_error", Blocked_by_provider_runtime_error
           ; "transcript_corruption", Blocked_by_turn_failures ]
;;

let test_detail_keeps_one_observation () =
  with_failure_turn "detail-order" @@ fun config trace get append _ repeat ->
  let entry = get () in
  let observe () = K.observe_status ~config ~meta:entry.meta in
  let setup = observe () in
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-01-01T00:00:00Z"
    ~reason:"terminal_effect_failed" ~code:"opaque");
  let review = observe () in
  repeat ();
  let refresh = observe () in
  let check (state : K.status_observation) blocker =
    let open Yojson.Safe.Util in
    let expected = Some (Masc.Keeper_status_bridge.runtime_blocker_class_to_string blocker) in
    let check_class json =
      Alcotest.(check (option string)) "one blocker"
        expected (member "runtime_blocker_class" json |> to_string_option)
    in
    check_class state.runtime;
    check_class (member "runtime_blockers" state.trust);
    let action json = member "next_human_action" json |> to_string_option in
    Alcotest.(check (option string)) "one next action"
      (action (`Assoc state.attention_fields)) (action state.runtime);
    Alcotest.(check bool) "review only the new effect"
      (blocker = Masc.Keeper_status_bridge.Blocked_by_effect_review)
      (action state.runtime = Some "review_effect_before_retry")
  in
  check setup Blocked_by_turn_configuration_error;
  check review Blocked_by_effect_review;
  check refresh Blocked_by_turn_configuration_error
;;

let passing_receipt trace =
  [ "trace_id", `String trace; "turn_count", `Int 7
  ; "ended_at", `String "2026-01-01T00:00:00Z"
  ; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Ok)
  ; "terminal_reason_code", `String "success"
  ; "operator_disposition", `String "pass"
  ; "operator_disposition_reason", `String "healthy" ]
;;

let test_receipt_keeps_heartbeat () =
  with_failure_turn "also-heartbeat" @@ fun config trace get append _ _ ->
  Alcotest.(check bool) "heartbeat failure recorded" true
    (Masc.Keeper_registry.record_heartbeat_failure_exact (get ()) ~consecutive:1);
  append (passing_receipt trace);
  let prior = observed_roster config (get ()) in
  Alcotest.(check bool) "receipt precedes reset of the turn failure" true
    (prior.actions.report = Active_report Repair_configuration);
  Alcotest.(check bool) "the success reset committed" true
    (Masc.Keeper_registry.set_failure_reason_exact (get ()) ~site:"test_receipt_keeps_heartbeat" None);
  let roster = observed_roster config (get ()) in
  Alcotest.(check (option string)) "the heartbeat is independent of a turn outcome"
    (Some "heartbeat") (Option.map (fun (f : Masc.Keeper_roster_row.last_failure) -> f.cause) roster.last_failure)
;;

let test_rested_turn_preserves_a_provider_failure () =
  let failure = Masc.Keeper_registry.Provider_runtime_error
    { code = "provider_error_server:503"; runtime_id = None
    ; detail = "overloaded"; agent_core_timeout = None
    ; fenced_empty_turn_runtime = None }
  in
  with_failure_turn ~failure "rest-after-provider-failure" @@ fun config trace get append finish _ ->
  append (composite_failure ~trace ~turn:7 ~at:"2026-01-01T00:00:00Z"
    ~code:"provider_error_account_busy"
    [ "operator_disposition", `String "retry_later"
    ; "operator_disposition_reason", `String "transient_runtime_retry" ]);
  let check_blocker () =
    let entry = get () in
    let row = observed_roster config entry in
    Alcotest.check receipt_disposition "the retry stays in history"
      (Some (Disp_retry_later, Reason_transient_runtime_retry)) row.actions.recorded;
    Alcotest.(check bool) "the live report remains visible" true
      (Option.is_some row.last_failure);
    let summary = K.summary_json ~words:true ~config ~meta:entry.meta in
    Alcotest.(check string) "the failure still needs attention" "provider_runtime_error"
      Yojson.Safe.Util.(member "disposition_reason" summary |> to_string)
  in
  check_blocker ();
  finish ();
  check_blocker ()
;;

let test_rested_turn_preserves_effect_review ~failure_code ~receipt_code () =
  let module Registry = Masc.Keeper_registry in
  let failure = Registry.Turn_effect_review
    { reason = Terminal_effect_failed; runtime_id = None; code = failure_code
    ; detail = "effect outcome is unknown" }
  in
  with_failure_turn ~failure "rest-after-effect" @@ fun config trace get append finish _ ->
  let prior = Receipt.(intervention_disposition (Review_effect Terminal_effect_failed)) in
  let recorded = Receipt.(Disp_retry_later, Reason_provider_runtime_error) in
  append (composite_failure ~trace ~turn:7 ~at:"2026-01-01T00:00:00Z" ~code:receipt_code
      [ "operator_disposition", `String (Receipt.operator_disposition_kind_to_string (fst recorded))
      ; "operator_disposition_reason", `String (Receipt.operator_disposition_reason_to_string (snd recorded)) ]);
  let check_review () =
    let entry = get () in
    let row = observed_roster config entry in
    Alcotest.(check bool) "the later retry receipt is current" true row.actions.receipt_current;
    Alcotest.check receipt_disposition "history records the rest" (Some recorded) row.actions.recorded;
    Alcotest.check receipt_disposition "the earlier effect is unresolved" (Some prior) row.actions.effective;
    let state = K.observe_status ~config ~meta:entry.meta in
    let open Yojson.Safe.Util in
    List.iter (fun json ->
      Alcotest.(check (option string)) "inspect the effect first" (Some "review_effect_before_retry")
        (member "next_human_action" json |> to_string_option))
      [ state.runtime; state.trust; K.summary_json ~words:true ~config ~meta:entry.meta ];
    let composite = Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config entry in
    Alcotest.(check string) "the registry owns the unresolved action" "registry_failure"
      (member "runtime_attention" composite |> member "source" |> to_string)
  in
  check_review ();
  finish ();
  check_review ();
  let entry = get () in
  Alcotest.(check bool) "commit a successful registry reset" true
    (Registry.set_failure_reason_exact entry ~site:"test_rested_turn_preserves_effect_review" None);
  let row = observed_roster config (get ()) in
  Alcotest.check receipt_disposition "the registry released the review"
    (Some recorded) row.actions.effective
;;

let test_current_receipt_supersedes_prior_report () =
  with_failure_turn "out-of-order" @@ fun config trace get append finish repeat ->
  let open Yojson.Safe.Util in
  let read () =
    Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config (get ())
  in
  let row () = observed_roster config (get ()) in
  let source state = state |> member "runtime_attention" |> member "source" |> to_string in
  let review confirmed =
    let state = read () in
    Alcotest.(check string) "only verified later evidence supersedes a report"
      (if confirmed then "execution_receipt" else "registry_failure") (source state);
    let roster = row () in
    let expected : Receipt.operator_disposition =
      if confirmed then Disp_effect_review_required, Reason_terminal_effect_failed
      else Disp_operator_action_required, Reason_config_invalid
    in
    Alcotest.(check bool) "roster agrees with the current authority" true
      (roster.actions.effective = Some expected);
    if confirmed then (
      Alcotest.(check (list string)) "do not start a second turn to diagnose a prior error"
        [Masc.Operator_action_catalog.to_string Keeper_probe]
        (state |> member "recommended_actions" |> to_list
         |> List.map (fun item -> member "action_type" item |> to_string));
      Alcotest.(check bool) "superseded configuration is not a current failure" true
        (Option.is_none roster.last_failure);
      let entry = get () in
      let reading = Masc.Keeper_status_bridge.read_runtime config entry.meta
          ~registry_entry:(Some entry) in
      Alcotest.(check bool) "current status asks for effect review" true
        (Option.exists (fun (fault : Masc.Keeper_status_bridge.runtime_blocker_surface) ->
           fault.blocker_class = Blocked_by_effect_review) reading.fault))
  in
  let effect_row trace turn =
    effect_receipt ~trace ~turn ~ended_at:"2026-01-01T00:00:00Z"
      ~reason:"terminal_effect_failed" ~code:"opaque"
  in
  review false;
  append (effect_row "retired" 7);
  review false;
  append (effect_row trace 6);
  review false;
  append (("turn_count", `Int 7) :: effect_row trace 7);
  review false;
  append (("operator_disposition", `String "pass") :: effect_row trace 7);
  review false;
  append (effect_row trace 7);
  review true;
  finish ();
  review true;
  repeat ();
  review false
;;

let test_composite_after_finish () =
  with_failure_turn "finished" @@ fun config trace get append finish _ ->
  finish ();
  let open Yojson.Safe.Util in
  List.iter (fun (turn, current) ->
    append (composite_failure ~trace ~turn ~at:"2026-01-01T00:00:00Z" ~code:"opaque" config_action);
    let state =
      Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config (get ())
    in
    Alcotest.(check bool) "a completed turn rejects only older numbered receipts"
      current (state |> member "runtime_attention" |> member "execution_current" |> to_bool))
    [6, false; 7, true; 8, true]
;;

let test_composite_live_intervention () =
  let name = "inspect-before-append" in
  with_turn_sources name @@ fun config trace append _ ->
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  let read () =
    let entry = Option.get (Registry.get ~base_path name) in
    Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config entry
  in
  let open Yojson.Safe.Util in
  let failure = Registry.Turn_effect_review
    { reason = Terminal_effect_failed; runtime_id = None; code = "terminal_effect_failed"
    ; detail = "unknown outcome" }
  in
  Registry.set_failure_reason ~base_path name (Some failure);
  let check_live () =
    let state = read () in
    let attention = member "runtime_attention" state in
    Alcotest.(check string) "the registry owns the intervention"
      "registry_failure" (member "source" attention |> to_string);
    Alcotest.(check string) "effect review is available before a receipt"
      "review_effect_before_retry" (member "next_human_action" attention |> to_string);
    Alcotest.(check (list string)) "no recovery or diagnostic turn"
      [Masc.Operator_action_catalog.to_string Keeper_probe]
      (state |> member "recommended_actions" |> to_list
       |> List.map (fun item -> member "action_type" item |> to_string))
  in
  check_live ();
  append (composite_failure ~trace ~turn:1 ~at:"2026-01-01T00:00:00Z"
            ~code:"opaque" config_action);
  check_live ();
  Registry.set_failure_reason ~base_path name None;
  Alcotest.(check string) "clearing the intervention reveals the receipt"
    "execution_receipt" (read () |> member "runtime_attention" |> member "source" |> to_string)
;;

let test_composite_invalid_turn () =
  with_composite "bad-turn" @@ fun trace append live read ->
  live ~stop:false;
  let open Yojson.Safe.Util in
  let started = read () |> member "live_turn" |> member "started_at" |> to_float in
  let at = Masc_domain.iso8601_of_unix_seconds (Float.ceil started +. 1.) in
  let row = composite_failure ~trace ~turn:7 ~at ~code:"opaque" config_action in
  let other = List.remove_assoc "turn_count" row in
  List.iter (fun fields ->
    append fields;
    Alcotest.(check bool) "a timestamp cannot repair a malformed turn identity" false
      (read () |> member "runtime_attention" |> member "execution_current" |> to_bool))
    [ ("turn_count", `Int 7) :: row
    ; ("turn_count", `String "7") :: other
    ; ("turn_count", `Int (-1)) :: other ];
  List.iter (fun fields ->
    append fields;
    Alcotest.(check bool) "a legacy receipt can use its timestamp" true
      (read () |> member "runtime_attention" |> member "execution_current" |> to_bool))
    [other; ("turn_count", `Null) :: other]
;;

let test_composite_effect () =
  with_composite "inspect-effect" @@ fun trace append _ read ->
  append (effect_receipt ~trace ~turn:2 ~ended_at:"2026-01-01T00:00:00Z"
    ~reason:"terminal_effect_failed" ~code:"success");
  let open Yojson.Safe.Util in
  let state = read () in
  let attention = member "runtime_attention" state in
  Alcotest.(check bool) "a recorded effect can require review without an error envelope" true
    (member "blocked" attention |> to_bool);
  let actions =
    state |> member "recommended_actions" |> to_list
    |> List.map (fun item -> member "action_type" item |> to_string)
  in
  Alcotest.(check (list string)) "only inspect the effect"
    [Masc.Operator_action_catalog.to_string Keeper_probe] actions
;;

let check_effect_turn ~turn ~code (summary, full) =
  let open Yojson.Safe.Util in
  List.iter
    (fun json ->
       let read key = json |> member key |> to_string_option in
       Alcotest.(check (option string)) "the effect still needs review"
         (Some "review_effect_before_retry") (read "next_human_action");
       Alcotest.(check (option string)) "the terminal action agrees"
         (Some "review_effect_before_retry") (read "latest_next_action");
       Alcotest.(check string) "the original terminal code survives" code
         (json |> member "latest_terminal_reason" |> member "code" |> to_string))
    [summary; full];
  let terminal =
    full |> member "causal_timeline" |> to_list
    |> List.find (fun event -> member "kind" event = `String "terminal_reason")
  in
  Alcotest.(check (option int)) "the terminal event belongs to the Keeper turn"
    (Some turn) (terminal |> member "keeper_turn_id" |> to_int_option);
  Alcotest.(check (option string)) "the terminal event carries the effect check"
    (Some "review_effect_before_retry")
    (terminal |> member "next_human_action" |> to_string_option)
;;

let test_effect_review_survives_a_missing_decision () =
  Alcotest.(check bool) "a mismatched reason cannot confer an effect review" true
    (Receipt.effect_review_of_disposition
       (Receipt.Disp_effect_review_required, Receipt.Reason_healthy) = None);
  Alcotest.(check bool) "a mismatched disposition cannot confer an effect review" true
    (Receipt.effect_review_of_disposition
       (Receipt.Disp_pass, Receipt.Reason_terminal_effect_failed) = None);
  let keeper_name = "review-from-receipt" in
  with_turn_sources keeper_name @@ fun config trace append observe ->
  List.iteri
    (fun n (reason, code) ->
       let turn = n + 1 in
       let ended_at = Printf.sprintf "2026-06-01T00:00:%02dZ" turn in
       append (effect_receipt ~trace ~turn ~ended_at ~reason ~code);
       check_effect_turn ~turn ~code (observe ()))
    [ "provider_attempt_effect_fenced", "provider_attempt_effect_fenced"
    ; "tool_correction_lost", "tool_correction_lost"
    ; "terminal_effect_failed",
      "agent_error_terminal_tool_durability_failed:tool_use_id=publish-1,effect_disposition=effect_outcome_unknown"
    ];
  let decision =
    `Assoc
      [ "trace_id", `String trace
      ; "turn_id", `Int 3
      ; "ts_unix", `Float 1780272003.
      ; "turn_verdict", `String "run"
      ; "terminal_reason",
        Masc.Keeper_turn_terminal.(of_code ~source:"decision" "success" |> to_json)
      ]
  in
  let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper_name in
  write_file path (Yojson.Safe.to_string decision ^ "\n");
  let reason = "provider_attempt_effect_fenced" in
  append (effect_receipt ~trace ~turn:4 ~ended_at:"2026-06-01T00:00:04Z" ~reason ~code:reason);
  let summary, full = observe () in
  Alcotest.(check int) "the older decision is still present" 3
    Yojson.Safe.Util.(full |> member "latest_decision" |> member "turn_id" |> to_int);
  check_effect_turn ~turn:4 ~code:reason (summary, full)
;;

let write_completed_decision config name ?trace turn ~ts =
  let path = Masc.Keeper_types_support.keeper_decision_log_path config name in
  let json = `Assoc
    ([ "turn_id", `Int turn; "ts_unix", `Float ts
     ; "terminal_reason", Masc.Keeper_turn_terminal.(to_json (success ()))
     ; "telemetry", `Assoc [ "selected_model", `String "decision-model" ]
     ] @ Option.to_list (Option.map (fun id -> "trace_id", `String id) trace))
  in
  write_file path (Yojson.Safe.to_string json ^ "\n")
;;

let test_receipt_wins ~decision_turn ~same_trace ~during_pending () =
  let name = "review-wins" in
  with_turn_sources name @@ fun config trace append observe ->
  let decision_trace = if same_trace then trace else "earlier-trace" in
  (* The clock disagrees with the identity. A model's internal count is
     independent of the Keeper turn the receipt settled. *)
  write_completed_decision config name ~trace:decision_trace decision_turn ~ts:2_000_000_000.;
  let code = "opaque-marker" in
  let publish () =
    append (("agent_core_turn_count", `Int 1) ::
      effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
        ~reason:"terminal_effect_failed" ~code)
  in
  let pair =
    if during_pending then observe ~during_pending:publish ()
    else (publish (); observe ())
  in
  check_effect_turn ~turn:7 ~code pair;
  let open Yojson.Safe.Util in
  let full = snd pair in
  Alcotest.(check int) "current Keeper turn" 7 (full |> member "turn_id" |> to_int);
  Alcotest.(check int) "the original decision remains inspectable" decision_turn
    (full |> member "latest_decision" |> member "turn_id" |> to_int);
  if decision_turn <> 7 || not same_trace then
    Alcotest.(check string) "the old decision cannot supply the active model" "receipt-model"
      (full |> member "active_model" |> to_string)
;;

let test_new_decision_wins ~during_pending () =
  let name = "new-decision-wins" in
  with_turn_sources name @@ fun config trace append observe ->
  append (("agent_core_turn_count", `Int 4096) ::
    effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
      ~reason:"terminal_effect_failed" ~code:"old");
  let publish () =
    write_completed_decision config name ~trace 8 ~ts:1_700_000_000.
  in
  let summary, full =
    if during_pending then observe ~during_pending:publish ()
    else (publish (); observe ())
  in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check string) "the old review cannot reopen a completed turn" "Pass"
      (json |> member "disposition" |> to_string);
    Alcotest.(check bool) "no disposition attributed from another turn" true
      (json |> member "operator_disposition" = `Null);
    Alcotest.(check bool) "no stale execution model" true
      (json |> member "execution" |> member "provider_selected_model" = `Null))
    [ summary; full ];
  Alcotest.(check string) "the history preserves the original cause" "old"
    (full |> member "latest_receipt" |> member "terminal_reason_code" |> to_string);
  Alcotest.(check string) "the latest model" "decision-model"
    (full |> member "active_model" |> to_string)
;;

let test_missing_review_code () =
  with_turn_sources "missing-code" @@ fun _ trace append observe ->
  append (List.remove_assoc "terminal_reason_code"
    (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
       ~reason:"terminal_effect_failed" ~code:"discarded"));
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check bool) "no invented code" true (member "latest_terminal_reason" json = `Null);
    Alcotest.(check (option string)) "a known review still asks for inspection"
      (Some "review_effect_before_retry") (member "next_human_action" json |> to_string_option))
    [ summary; full ]
;;

let test_older_legacy_decision () =
  let name = "legacy-decision" in
  with_turn_sources name @@ fun config trace append observe ->
  write_completed_decision config name 90 ~ts:1_700_000_000.;
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"success");
  check_effect_turn ~turn:7 ~code:"success" (observe ());
  write_completed_decision config name 90 ~ts:1e18;
  check_effect_turn ~turn:7 ~code:"success" (observe ())
;;

let test_side_events_do_not_close_turns () =
  let name = "activity-after-receipt" in
  with_turn_sources name @@ fun config trace append observe ->
  write_completed_decision config name ~trace 6 ~ts:1_700_000_000.;
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"hold");
  List.iter
    (fun event ->
      Masc.Keeper_types_support.append_decision_record config name
        (`Assoc [ "event", `String event; "ts_unix", `Float 2_000_000_000.
                ; "keeper_turn_id", `Int 8; "trace_id", `String trace ]);
      let pair = observe () in
      check_effect_turn ~turn:7 ~code:"hold" pair;
      Alcotest.(check int) "the latest decision is a turn" 6
        Yojson.Safe.Util.(snd pair |> member "latest_decision" |> member "turn_id" |> to_int))
    [ "memory_search"; "tool_exec"; "post_turn_eval"; "future_event" ]
;;

let test_decision_review_without_receipt () =
  let name = "decision-only-effect" in
  with_turn_sources name @@ fun config trace append observe ->
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"prior");
  let terminal =
    Masc.Keeper_turn_terminal.of_disposition ~source:"typed_error"
      (Masc.Keeper_turn_disposition.Effect_review_required
         { reason = Tool_correction_lost; code = "current" })
  in
  Masc.Keeper_types_support.append_decision_record config name
    (`Assoc [ "event", `String "turn"; "ts_unix", `Float 2_000_000_000.
            ; "trace_id", `String trace; "turn_id", `Int 8
            ; "terminal_reason", Masc.Keeper_turn_terminal.to_json terminal ]);
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check string) "an explicit decision review keeps its alert" "Alert"
      (json |> member "disposition" |> to_string);
    Alcotest.(check bool) "the decision carries no receipt" true
      (json |> member "operator_disposition" = `Null);
    Alcotest.(check bool) "actionable" true (json |> member "needs_attention" |> to_bool))
    [summary; full];
  check_effect_turn ~turn:8 ~code:"current" (summary, full)
;;

let test_conflicting_review () =
  let name = "conflicting-review" in
  with_turn_sources name @@ fun config trace append observe ->
  let terminal =
    Masc.Keeper_turn_terminal.of_disposition
      (Masc.Keeper_turn_disposition.Effect_review_required
         { reason = Tool_correction_lost; code = "tool_correction_lost" })
  in
  Masc.Keeper_types_support.append_decision_record config name
    (`Assoc [ "event", `String "turn"; "ts_unix", `Float 1_900_000_000.
            ; "trace_id", `String trace; "turn_id", `Int 8
            ; "terminal_reason", Masc.Keeper_turn_terminal.to_json terminal ]);
  append [ "trace_id", `String trace; "turn_count", `Int 8
         ; "terminal_reason_code", `String "config_error"
         ; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Error)
         ; "ended_at", `String "2026-06-01T00:00:08Z"
         ; "operator_disposition", `String "operator_action_required"
         ; "operator_disposition_reason", `String "config_invalid" ];
  let summary, full = observe () in
  let compact = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "a stored conflict is a complete read" true
    (compact.completeness = Complete);
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    let field key = member key json |> to_string in
    Alcotest.(check string) "show the conflict" "conflicting_effect_review" (field "turn_issue");
    Alcotest.(check string) "keep the effect review" "effect_review_required"
      (field "disposition_reason");
    Alcotest.(check string) "same review action" "review_effect_before_retry" (field "next_human_action");
    Alcotest.(check bool) "the unrelated setup verdict is not displayed" true
      (member "operator_disposition" json = `Null))
    [ summary; full; compact.json ];
  Alcotest.(check string) "the receipt remains inspectable" "config_invalid"
    (member "latest_receipt" full |> member "operator_disposition_reason" |> to_string)
;;

let test_legacy_review_diagnostic () =
  let module Terminal = Masc.Keeper_turn_terminal in
  let check label expected fields =
    let row = `Assoc (("next_action", `String "review_effect_before_retry") :: fields) in
    let receipt_review = Keeper_terminal_reason.Terminal_effect_failed, "held" in
    Alcotest.(check bool) label expected (Option.is_some (Terminal.of_json ~receipt_review row))
  in
  let code = "code", `String "held" in
  check "the receipt can explain the original diagnostic" true [ code ];
  check "a disposition alone cannot stand in for the diagnostic" false [ "disposition", `String "held" ];
  check "duplicate originals" false [ code; code ];
  check "the redundant disposition must still agree" false [ code; "disposition", `String "success" ];
  check "the receipt and original must agree" false [ "code", `String "different" ]
;;

let test_legacy_review ~same_code ~same_turn ~duplicate () =
  let name = "legacy-review" in
  with_turn_sources name @@ fun config trace append observe ->
  let open Yojson.Safe.Util in
  let code = "legacy:opaque" in
  let decision =
    Masc.Keeper_turn_terminal.of_disposition
      (Masc.Keeper_turn_disposition.Effect_review_required
         { reason = Terminal_effect_failed; code })
    |> Masc.Keeper_turn_terminal.to_json |> to_assoc |> List.remove_assoc "effect_review_reason"
  in
  let decision =
    match duplicate with
    | `None -> decision
    | `Repeat -> ("next_action", `String "review_effect_before_retry") :: decision
    | `Null_first -> ("next_action", `Null) :: decision
    | `Null_last -> decision @ [ "next_action", `Null ]
  in
  Masc.Keeper_types_support.append_decision_record config name
    (`Assoc [ "event", `String "turn"; "ts_unix", `Float 1_900_000_000.
            ; "trace_id", `String trace; "turn_id", `Int 8
            ; "terminal_reason", `Assoc decision ]);
  append (effect_receipt ~trace ~turn:(if same_turn then 8 else 7)
            ~ended_at:"2026-06-01T00:00:08Z" ~reason:"terminal_effect_failed"
            ~code:(if same_code then code else "other"));
  let summary, full = observe () in
  let compact = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "a legacy decision is readable" true (compact.completeness = Complete);
  let supported = same_turn && same_code && duplicate = `None in
  List.iter (fun json ->
    Alcotest.(check (option string)) "only a matching review can explain the old action"
      (if supported then None else Some "invalid_decision_terminal")
      (member "turn_issue" json |> to_string_option);
    if not same_turn then
      Alcotest.(check string) "the unsupported decision is degraded" "Degraded"
        (member "disposition" json |> to_string);
    Alcotest.(check (option string)) "the independent receipt must belong to this exact turn"
      (Some (if same_turn then "review_effect_before_retry" else "inspect_keeper_runtime_trust"))
      (member "next_human_action" json |> to_string_option))
    [ summary; full; compact.json ];
  if supported then check_effect_turn ~turn:8 ~code (summary, full)
;;

let test_ambiguous_receipt_code ~first ~second () =
  let name = "ambiguous-receipt-code" in
  with_turn_sources name @@ fun config trace append observe ->
  let open Yojson.Safe.Util in
  append (("terminal_reason_code", `String first) ::
          effect_receipt ~trace ~turn:8 ~ended_at:"2026-06-01T00:00:08Z"
            ~reason:"terminal_effect_failed" ~code:second);
  let summary, full = observe () in
  List.iter (fun json ->
    Alcotest.(check (option string)) "the recorded effect review still stands"
      (Some "review_effect_before_retry") (member "next_human_action" json |> to_string_option);
    Alcotest.(check bool) "no arbitrary code on a valid review" true
      (member "latest_terminal_reason" json = `Null))
    [summary; full];
  let composite = Server_dashboard_http_composite_claims.composite_execution_receipt_json
      ~config ~keeper_name:name in
  Alcotest.(check bool) "the composite diagnostic is also ambiguous" true
    (member "terminal_reason_code" composite = `Null);
  Alcotest.(check int) "keep the original evidence" 2
    (member "latest_receipt" full |> to_assoc
     |> List.filter (fun (k, _) -> String.equal k "terminal_reason_code") |> List.length);
  Alcotest.(check bool) "the receipt diagnostic also rejects a repeated code" true
    (match Receipt.read_latest_receipt config name with
     | Latest_receipt_undecodable { field = "terminal_reason_code" } -> true
     | _ -> false)
;;

let test_retired_receipt_is_local () =
  let name = "retired-receipt" in
  with_turn_sources name @@ fun config trace append observe ->
  append [ "trace_id", `String trace; "turn_count", `Int 7
         ; "terminal_reason_code", `String "official_client_recovery_required"
         ; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Error)
         ; "ended_at", `String "2026-06-01T00:00:07Z"
         ; "operator_disposition", `String "operator_action_required"
         ; "operator_disposition_reason", `String "official_client_recovery_required" ];
  let open Yojson.Safe.Util in
  let summary, full = observe () in
  let compact = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "the retired action does not demand a fleet retry" true
    (compact.completeness = Complete);
  List.iter (fun json ->
    Alcotest.(check string) "the row remains degraded" "Degraded" (member "disposition" json |> to_string);
    Alcotest.(check string) "unsupported disposition stays visible" "invalid_receipt_disposition"
      (member "turn_issue" json |> to_string);
    Alcotest.(check string) "only inspection is justified" "inspect_keeper_runtime_trust"
      (member "next_human_action" json |> to_string))
    [summary; full; compact.json];
  Alcotest.(check string) "the historical wire fact is intact" "official_client_recovery_required"
    (full |> member "latest_receipt" |> member "operator_disposition_reason" |> to_string)
;;

let test_current_unreadable_turn () =
  let name = "unreadable-current-action" in
  with_turn_sources name @@ fun config trace append observe ->
  let open Yojson.Safe.Util in
  let check_invalid issue =
    let summary, full = observe () in
    List.iter (fun json ->
      let field key = member key json |> to_string in
      Alcotest.(check string) "degraded" "Degraded" (field "disposition");
      Alcotest.(check string) "which verdict failed" issue (field "disposition_reason");
      Alcotest.(check bool) "not healthy" true (member "needs_attention" json |> to_bool);
      List.iter (fun key ->
        Alcotest.(check bool) (key ^ " is unavailable") true (member key json = `Null))
        [ "operator_disposition"; "operator_disposition_reason" ];
      Alcotest.(check string) "inspect the evidence without authorizing a retry"
        "inspect_keeper_runtime_trust" (field "next_human_action"))
      [summary; full];
    let compact = Operator_control_snapshot_trust.keeper_runtime_trust_observation
        ~words:true ~config ~meta:(make_meta name)
    in
    Alcotest.(check bool) "a damaged field is local to this Keeper" true
      (compact.completeness = Complete);
    Alcotest.(check string) "the compact row retains the issue" issue
      (member "turn_issue" compact.json |> to_string);
    let module Bridge = Masc.Keeper_status_bridge in
    let meta = make_meta name in
    let reading = Bridge.observe_runtime config meta in
    let roster, _ = Bridge.runtime_attention ~meta reading in
    Alcotest.(check bool) "the roster must not claim the verdict is clear" true
      (match roster with Attention_blocked _ -> true | _ -> false);
    let reason, complete = Bridge.attention_of_reading meta reading (Approval_queue_ready 0) in
    Alcotest.(check bool) "a stored invalid row remains cacheable" true (complete = Complete);
    Alcotest.(check (option string)) "the roster reason calls for inspection" (Some "invalid_turn_verdict")
      (Option.map Masc.Keeper_attention_reason.to_wire reason);
    let first meta n =
      let reason, _ = Bridge.attention_of_reading meta reading (Approval_queue_ready n) in
      Option.map Masc.Keeper_attention_reason.to_wire reason
    in
    Alcotest.(check (option string)) "pending approval leads" (Some "approval_pending") (first meta 1);
    Alcotest.(check (option string)) "a pause is still a pause" (Some "paused")
      (first {meta with paused = true} 0)
  in
  let write turn terminal =
    Masc.Keeper_types_support.append_decision_record config name
      (`Assoc [ "event", `String "turn"; "ts_unix", `Float (float_of_int turn)
              ; "trace_id", `String trace; "turn_id", `Int turn
              ; "terminal_reason", `Assoc terminal ])
  in
  write 2 [ "code", `String "success"; "disposition", `String "success"
          ; "next_action", `String "review_effect_before_retry" ];
  check_invalid "invalid_decision_terminal";
  let cause = "effect_review_reason", `String "tool_correction_lost" in
  write 3 [ "code", `String "tool_correction_lost"; "disposition", `String "tool_correction_lost"
          ; cause; cause ];
  check_invalid "invalid_decision_terminal";
  let kind = "operator_disposition", `String "pass" in
  let reason = "operator_disposition_reason", `String "healthy" in
  List.iteri (fun i pair ->
    append ([ "trace_id", `String trace; "turn_count", `Int (4 + i)
            ; "terminal_reason_code", `String "opaque"; "outcome", `String "error"
            ; "ended_at", `String "2026-06-01T00:00:07Z" ] @ pair);
    check_invalid "invalid_receipt_disposition")
    [ [ kind; "operator_disposition_reason", `String "config_invalid" ]
    ; [ kind; reason; reason ]
    ; [ "operator_disposition", `String "operator_action_required"
      ; "operator_disposition_reason", `String "official_client_recovery_required" ] ];
  write 7 [ "code", `String "held"; "next_action", `String "review_effect_before_retry" ];
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:08Z"
            ~reason:"terminal_effect_failed" ~code:"held");
  let legacy = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "legacy action plus typed receipt is complete" true
    (legacy.completeness = Complete);
  Alcotest.(check bool) "typed receipt settles the legacy action" true
    (member "turn_issue" legacy.json = `Null);
  Alcotest.(check string) "the receipt's review stays visible" "review_effect_before_retry"
    (member "next_human_action" legacy.json |> to_string);
  write 8 [ "code", `String "success" ];
  let recovered = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "the next verified turn recovers" true (recovered.completeness = Complete);
  Alcotest.(check string) "legacy code still works" "Pass"
    (member "disposition" recovered.json |> to_string)
;;

let test_precision_of_legacy_clock () =
  let name = "two-clocks" in
  with_turn_sources name @@ fun config trace append observe ->
  let ended_at = "2026-06-01T00:00:07Z" in
  let second = Option.get (Masc_domain.parse_iso8601_opt ended_at) in
  write_completed_decision config name 5 ~ts:(second +. 0.5);
  append (effect_receipt ~trace ~turn:7 ~ended_at ~reason:"terminal_effect_failed" ~code:"held");
  check_effect_turn ~turn:7 ~code:"held" (observe ())
;;

let test_ambiguous_receipt_turn () =
  let name = "ambiguous-number" in
  with_turn_sources name @@ fun config trace append observe ->
  write_completed_decision config name ~trace 7 ~ts:1_700_000_000.;
  append (("turn_count", `Int 6) ::
    effect_receipt ~trace ~turn:8 ~ended_at:"2026-06-01T00:00:08Z"
      ~reason:"terminal_effect_failed" ~code:"held");
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check bool) "an ambiguous number cannot confer a current action" false
      (member "next_human_action" json = `String "review_effect_before_retry")) [summary; full];
  Alcotest.(check (option int)) "the independently verified decision keeps its turn"
    (Some 7) (member "turn_id" full |> to_int_option);
  Alcotest.(check string) "keep the alert in history" "effect_review_required"
    (full |> member "latest_receipt" |> member "operator_disposition" |> to_string);
  full |> member "causal_timeline" |> to_list |> List.iter (fun event ->
    Alcotest.(check bool) "no ambiguous number in the timeline" true
      (Option.for_all (Int.equal 7) (member "keeper_turn_id" event |> to_int_option)))
;;

let test_old_trace_is_history () =
  let name = "keeper-recreated" in
  with_turn_sources name @@ fun config _ append observe ->
  write_completed_decision config name ~trace:"retired" 7 ~ts:1_700_000_000.;
  append (effect_receipt ~trace:"retired" ~turn:8 ~ended_at:"2026-06-01T00:00:08Z"
    ~reason:"terminal_effect_failed" ~code:"earlier");
  let _, full = observe () in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "a new trace has no observed model" true (member "active_model" full = `Null);
  Alcotest.(check bool) "a new trace has no observed number" true (member "turn_id" full = `Null);
  Alcotest.(check bool) "a retired trace cannot supply a current terminal result"
    true (member "latest_terminal_reason" full = `Null);
  Alcotest.(check string) "the previous trace remains available" "retired"
    (full |> member "latest_receipt" |> member "trace_id" |> to_string)
;;

let test_ambiguous_trace_does_not_replace_review () =
  let name = "trace-ambiguity" in
  with_turn_sources name @@ fun config trace append observe ->
  let decision markers =
    Masc.Keeper_types_support.append_decision_record config name
      (`Assoc (markers @ [ "event", `String "turn"; "ts_unix", `Float 2_000_000_000.
        ; "turn_id", `Int 9; "terminal_reason", Masc.Keeper_turn_terminal.(to_json (success ())) ]))
  in
  append (effect_receipt ~trace ~turn:8 ~ended_at:"2026-06-01T00:00:08Z"
    ~reason:"terminal_effect_failed" ~code:"held");
  List.iter (fun markers ->
    decision markers;
    check_effect_turn ~turn:8 ~code:"held" (observe ()))
    [ [ "trace_id", `String "retired"; "trace_id", `String "retired" ]
    ; [ "trace_id", `Null ]; [ "trace_id", `String "" ] ]
;;

let test_tool_trace_fallback () =
  let name = "tool-trace-fallback" in
  with_turn_sources name @@ fun config trace _ observe ->
  let module Log = Masc.Keeper_tool_call_log in
  Log.reset_for_testing ();
  Log.init ~base_path:config.base_path ();
  Fun.protect ~finally:Log.reset_for_testing @@ fun () ->
  let store = Option.get (Log.store ()) in
  let check_turn source turn expected =
    Dated_jsonl.append store
      (`Assoc [ "keeper", `String name; "ts", `Float (1_700_000_000. +. float_of_int turn)
              ; "trace_id", `String source; "keeper_turn_id", `Int turn
              ; "tool", `String "fixture"; "disposition", `String "completed" ]);
    let _, full = observe () in
    Alcotest.(check (option int)) "a tool can supply its own trace's turn"
      expected Yojson.Safe.Util.(full |> member "turn_id" |> to_int_option)
  in
  check_turn "retired" 7 None;
  check_turn trace 8 (Some 8)
;;

let test_trust_follows_the_trace ~compact () =
  let name = if compact then "compact-same-name" else "full-same-name" in
  with_turn_sources name @@ fun config trace append _ ->
  let first = make_meta name in
  let trace_id = Result.get_ok (Keeper_id.Trace_id.of_string "new-trace") in
  let next = { first with runtime = { first.runtime with trace_id } } in
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"prior");
  let read meta =
    if compact then
      (Operator_control_snapshot_trust.keeper_runtime_trust_observation
         ~words:true ~config ~meta).json
    else detail_trust ~config ~meta
  in
  let open Yojson.Safe.Util in
  let shown meta = read meta |> member "operator_disposition" |> to_string_option in
  Alcotest.(check (option string)) "the first trace has an alert"
    (Some "effect_review_required") (shown first);
  Alcotest.(check (option string)) "the new trace cannot reuse that alert" None (shown next);
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  Registry.For_testing.unregister ~base_path name;
  let replacement = Registry.For_testing.register ~base_path name next in
  Fun.protect ~finally:(fun () -> ignore (Registry.unregister_exact replacement)) @@ fun () ->
  Alcotest.(check (option string)) "the metadata of a retired trace has no claim" None (shown first);
  if compact then
    let current = Operator_control_snapshot_trust.keeper_runtime_trust_observation
        ~words:true ~config ~meta:first in
    Alcotest.(check bool) "a retired owner is not current" true
      (match current.completeness with Partial _ -> true | Complete -> false)
;;

let test_trace_change_in_place () =
  let name = "changed-trace-in-lane" in
  with_turn_sources name @@ fun config trace append _ ->
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  let entry = Option.get (Registry.get ~base_path name) in
  let meta = entry.meta in
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"prior");
  let observe () = detail_trust ~config ~meta in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "the known intervention is shown" true
    (member "operator_disposition" (observe ()) <> `Null);
  let trace_id = Result.get_ok (Keeper_id.Trace_id.of_string "replacement-on-same-lane") in
  let updated = {meta with runtime = {meta.runtime with trace_id}} in
  let result = Registry.update_entry_exact entry (fun current -> {current with meta = updated}) in
  Alcotest.(check bool) "commit the new owner trace" true (result = Registry.Exact_updated);
  let current = Option.get (Registry.get ~base_path name) in
  Alcotest.(check bool) "registration retained" true
    (Masc.Keeper_lane.Id.equal (Masc.Keeper_lane.id entry.lane) (Masc.Keeper_lane.id current.lane));
  let obsolete = observe () in
  Alcotest.(check bool) "the old trace no longer has an action" true
    (member "operator_disposition" obsolete = `Null);
  Alcotest.(check string) "a changed trace degrades the next read" "trace_changed"
    (member "disposition_reason" obsolete |> to_string)
;;

let test_current_actions_in_same_lane () =
  let name = "action-before-turn-commit" in
  with_turn_sources name @@ fun config trace append _ ->
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  let meta = make_meta name in
  let profile_snapshot = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let check_action expected =
    let sample, _ = Operator_control_snapshot_trust.fleet_rows ~keeper_names:[name]
        ~profile_snapshot ~config in
    let compact, _ = sample ~words:true ~meta in
    let detail = detail_trust ~config ~meta in
    List.iter (fun json ->
      Alcotest.(check (option string)) "one action at a fixed turn and registration" expected
        Yojson.Safe.Util.(member "next_human_action" json |> to_string_option))
      [ compact.json; detail ]
  in
  let review = Some "review_effect_before_retry" in
  check_action None;
  Registry.set_failure_reason ~base_path name (Some (Registry.Turn_effect_review
    { reason = Terminal_effect_failed; runtime_id = None; code = "terminal_effect_failed"
    ; detail = "effect outcome is unknown" }));
  check_action review;
  Registry.set_failure_reason ~base_path name None;
  check_action None;
  append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-01-01T00:00:00Z"
    ~reason:"terminal_effect_failed" ~code:"terminal_effect_failed");
  check_action review
;;

let publish_effect_decision config name ~trace ~turn ~code =
  let terminal =
    Masc.Keeper_turn_terminal.of_disposition
      (Masc.Keeper_turn_disposition.Effect_review_required { reason = Tool_correction_lost; code })
  in
  Masc.Keeper_types_support.append_decision_record config name
    (`Assoc [ "event", `String "turn"; "ts_unix", `Float 2_000_000_000.
            ; "trace_id", `String trace; "turn_id", `Int turn
            ; "terminal_reason", Masc.Keeper_turn_terminal.to_json terminal ])
;;

let test_decision_moves_the_next_read ~compact () =
  let name = "decision-after-pass" in
  with_turn_sources name @@ fun config trace _ _ ->
  let meta = make_meta name in
  let read () =
    if compact then
      (Operator_control_snapshot_trust.keeper_runtime_trust_observation
         ~words:true ~config ~meta).json
    else detail_trust ~config ~meta
  in
  let open Yojson.Safe.Util in
  write_completed_decision config name ~trace 7 ~ts:1_900_000_000.;
  let first = read () in
  Alcotest.(check string) "start healthy" "Pass" (member "disposition" first |> to_string);
  publish_effect_decision config name ~trace ~turn:8 ~code:"new-effect";
  let current = read () in
  Alcotest.(check (option string)) "decision alone changes the proposed action"
    (Some "review_effect_before_retry") (member "next_human_action" current |> to_string_option)
;;

let test_receipt_body_moves_a_warm_read () =
  let name = "same-disposition" in
  with_turn_sources name @@ fun config trace append _ ->
  let meta = make_meta name in
  let record code =
    append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
              ~reason:"terminal_effect_failed" ~code)
  in
  let open Yojson.Safe.Util in
  let shown () = detail_trust ~config ~meta |> member "latest_terminal_reason"
      |> member "code" |> to_string in
  record "operation-1";
  Alcotest.(check string) "the original reference" "operation-1" (shown ());
  record "operation-2";
  Alcotest.(check string) "same verdict and turn, new diagnostic" "operation-2" (shown ())
;;

let test_decision_after_report ~failure () =
  let name = "decision-after-report" in
  with_failure_turn ~failure name @@ fun config trace get _ finish repeat ->
  publish_effect_decision config name ~trace ~turn:7 ~code:"decision-only";
  let check () =
    let entry = get () in
    let state = K.observe_status ~config ~meta:entry.meta in
    let open Yojson.Safe.Util in
    List.iter (fun json ->
      Alcotest.(check (option string)) "an older report cannot hide the decision"
        (Some "review_effect_before_retry") (member "next_human_action" json |> to_string_option))
      [ state.trust; state.runtime; K.summary_json ~words:true ~config ~meta:entry.meta ];
    Alcotest.(check bool) "the original failure stays in the registry" true
      (entry.last_failure_reason = Some failure);
    let row = observed_roster config entry in
    Alcotest.(check bool) "the roster and composite use the decision" true
      (row.actions.report = Decision_review && not row.actions.receipt_current)
  in
  check ();
  finish ();
  check ();
  repeat ();
  let entry = get () in
  let current = observed_roster config entry in
  Alcotest.(check bool) "do not replace a failure observed after the same turn" false
    (current.actions.report = Decision_review);
  let composite = Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config entry in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "composite cannot restore the older action" false
    (member "runtime_attention" composite |> member "source" = `String "turn_decision")
;;

let test_decision_conflicts_with_setup_after_failure () =
  let name = "conflicting-setup" in
  with_failure_turn name @@ fun config trace get append finish repeat ->
  Alcotest.(check bool) "an independent heartbeat failure" true
    (Masc.Keeper_registry.record_heartbeat_failure_exact (get ()) ~consecutive:1);
  append (composite_failure ~trace ~turn:7 ~at:"2026-01-01T00:00:00Z"
    ~code:"config_error" config_action);
  let meta = (get ()).meta in
  let compact () = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta in
  let open Yojson.Safe.Util in
  ignore (compact ());
  ignore (detail_trust ~config ~meta);
  publish_effect_decision config name ~trace ~turn:7 ~code:"unknown-effect";
  let state = K.observe_status ~config ~meta in
  let check json =
    Alcotest.(check (option string)) "a receipt cannot reassert the rejected setup action"
      (Some "review_effect_before_retry") (member "next_human_action" json |> to_string_option)
  in
  check state.trust;
  check state.runtime;
  let row = compact () in
  Alcotest.(check bool) "a diagnosed conflict is a complete read" true
    (row.completeness = Complete);
  List.iter (fun json ->
    check json;
    Alcotest.(check (option string)) "show one diagnosable conflict"
      (Some "conflicting_effect_review") (member "turn_issue" json |> to_string_option))
    [row.json; detail_trust ~config ~meta];
  let roster = observed_roster config (get ()) in
  Alcotest.(check (option string)) "the heartbeat remains available separately"
    (Some "heartbeat") (Option.map (fun (f : Masc.Keeper_roster_row.last_failure) -> f.cause) roster.last_failure);
  Alcotest.check receipt_disposition "preserve the receipt" (Some (Disp_operator_action_required,
    Reason_config_invalid)) roster.actions.recorded;
  Alcotest.check receipt_disposition "the selected turn owns the action"
    (Some (Receipt.intervention_disposition (Review_effect Tool_correction_lost)))
    roster.actions.effective;
  finish ();
  let composite = Server_dashboard_http_composite_enrich.dashboard_keeper_composite_json ~config (get ()) in
  Alcotest.(check (option string)) "the decision supplied this action" (Some "turn_decision")
    (member "runtime_attention" composite |> member "source" |> to_string_option);
  repeat ();
  let latest = observed_roster config (get ()) in
  Alcotest.(check bool) "a new registry report still wins" true
    (latest.actions.report = Active_report Repair_configuration)
;;

let test_fleet_observes_once () =
  let name = "fleet-shared-reading" in
  with_turn_sources name @@ fun config _ _ _ ->
  let module Registry = Masc.Keeper_registry in
  let meta = make_meta name in
  let base_path = config.base_path in
  let profile_snapshot = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let sources, _ = K.fleet_sources ~keeper_names:[name] ~profile_snapshot ~config in
  let before = sources ~meta in
  let summary = before.read_summary ~words:true in
  Registry.set_failure_reason ~base_path name
    (Some (Registry.Turn_configuration_error {code = "invalid"; field = None; detail = "changed"}));
  Alcotest.(check bool) "first observation is complete" true
    (summary.completeness = Masc.Dashboard_projection_read.Complete);
  Alcotest.(check bool) "no future blocker on an earlier row" true
    (Option.is_none (before.read_runtime ()).blocker);
  let during = sources ~meta in
  let reading = during.read_runtime () in
  Registry.set_failure_reason ~base_path name None;
  let held = during.read_summary ~words:true in
  let reason (observation : Masc.Dashboard_projection_read.observation) =
    Yojson.Safe.Util.(observation.json
      |> member "disposition_reason" |> to_string) in
  let blocker = (Option.get reading.blocker).surface.blocker_class in
  Alcotest.(check string) "the report belongs to the same row even after recovery"
    (Masc.Keeper_status_bridge.runtime_blocker_class_to_string blocker) (reason held);
  let row, _ = Operator_control_snapshot_trust.fleet_rows ~keeper_names:[name]
      ~profile_snapshot ~config in
  let next, cleared = row ~words:true ~meta in
  Alcotest.(check bool) "a new row observes the recovery" true
    (Option.is_none cleared.blocker && String.equal (reason summary) (reason next))
;;

let test_registration_authority ~compact () =
  let name = if compact then "compact-member" else "full-member" in
  with_turn_sources name @@ fun config _ _ _ ->
  let module Registry = Masc.Keeper_registry in
  let module Trust = Operator_control_snapshot_trust in
  let meta = make_meta name in
  let base_path = config.base_path in
  let reason () =
    let value =
      if compact then (Trust.keeper_runtime_trust_observation ~words:true ~config ~meta).json
      else detail_trust ~config ~meta
    in
    Yojson.Safe.Util.(member "disposition_reason" value |> to_string)
  in
  let fail_turn () =
    Registry.set_failure_reason ~base_path name
      (Some (Registry.Turn_effect_review
        { reason = Terminal_effect_failed; runtime_id = None; code = "terminal_effect_failed"
        ; detail = "no durable outcome" }))
  in
  fail_turn ();
  let blocked = reason () in
  Registry.For_testing.unregister ~base_path name;
  let unregistered = reason () in
  Alcotest.(check bool) "no old intervention after unregister" true (blocked <> unregistered);
  let replacement = Registry.For_testing.register ~base_path name meta in
  Fun.protect ~finally:(fun () -> ignore (Registry.unregister_exact replacement)) @@ fun () ->
  Alcotest.(check bool) "a new lane with the same trace starts without it" true
    (blocked <> reason ());
  fail_turn ();
  Alcotest.(check string) "an offline observation does not hide the new failure" blocked (reason ())
;;

let test_replace_during_compact ~replace_again () =
  let name = "swapped-row" in
  with_turn_sources name @@ fun config _ _ _ ->
  let module Registry = Masc.Keeper_registry in
  let module Trust = Operator_control_snapshot_trust in
  let meta = make_meta name in
  let base_path = config.base_path in
  let replace () =
    Registry.For_testing.unregister ~base_path name;
    ignore (Registry.For_testing.register ~base_path name meta)
  in
  Fun.protect ~finally:(fun () -> Registry.For_testing.unregister ~base_path name) @@ fun () ->
  Registry.set_failure_reason ~base_path name
    (Some (Registry.Turn_configuration_error {code = "invalid"; field = None; detail = "retired"}));
  let first = ref true in
  let source ~meta =
    let request = K.summary_source ~config ~meta in
    (* Replacement after the lazy runtime was forced, before publication. *)
    ignore (request.read_runtime ());
    if !first || replace_again then replace ();
    first := false;
    request
  in
  let result, reading = Trust.observe_row ~words:true ~source ~config ~meta in
  if replace_again then (
    Alcotest.(check bool) "another replacement cannot publish a claim" true (result.json = `Null);
    match result.completeness with
    | Partial _ -> ()
    | Complete -> Alcotest.fail "changing registrations settled as complete")
  else (
    let current = K.summary_observation ~words:true ~config ~meta in
    let reason json = Yojson.Safe.Util.(member "disposition_reason" json |> to_string) in
    Alcotest.(check bool) "the new registration supplied the runtime" true
      (Masc.Keeper_status_bridge.registration_matches config meta reading);
    Alcotest.(check bool) "replaced setup blocker is gone" true
      (Option.is_none reading.blocker);
    Alcotest.(check string) "summary follows the same lane" (reason current.json) (reason result.json))
;;

let test_turn_store_failure ~source ~surface () =
  let name = "turn-store-read" in
  with_turn_sources name @@ fun config _ _ _ ->
  let open Yojson.Safe.Util in
  let module Storage = Masc.Keeper_types_support in
  let meta = make_meta name in
  let decision = Storage.keeper_decision_log_path config name in
  let store = Storage.keeper_execution_receipt_store config name in
  let foreign = Filename.concat (Dated_jsonl.base_dir store) "notes.txt" in
  let read () =
    match surface with
    | `Full ->
      let json = detail_trust ~config ~meta in
      let diagnostics = member "projection_diagnostics" json in
      json, (diagnostics <> `Null && member "read_completeness" diagnostics = `String "partial")
    | `Summary | `Compact ->
      let row =
        if surface = `Summary then K.summary_observation ~words:true ~config ~meta
        else Operator_control_snapshot_trust.keeper_runtime_trust_observation
               ~words:true ~config ~meta
      in
      row.json, (match row.completeness with Partial _ -> true | Complete -> false)
  in
  let check_empty () =
    let json, incomplete = read () in
    Alcotest.(check bool) "a missing store is readable" false incomplete;
    Alcotest.(check bool) "no diagnostics when neither store has a row" true
      (member "turn_issue" json = `Null)
  in
  check_empty ();
  if source <> `Receipt then mkdir_p decision;
  if source <> `Decision then write_file foreign "a strict reader refuses this file";
  let issue = match source with
    | `Receipt -> "receipt_store_unreadable"
    | `Decision -> "decision_store_unreadable"
    | `Both -> "turn_stores_unreadable"
  in
  let json, incomplete = read () in
  Alcotest.(check bool) "a failed read cannot reuse a complete empty row" true incomplete;
  Alcotest.(check string) "do not infer health from an unreadable store" "Degraded"
    (member "disposition" json |> to_string);
  Alcotest.(check (option string)) "which store failed" (Some issue)
    (member "turn_issue" json |> to_string_option);
  let status = K.observe_status ~config ~meta in
  let _, completeness = Masc.Keeper_status_bridge.attention_of_reading meta status.reading
      (Approval_queue_ready 0) in
  Alcotest.(check bool) "attention cannot claim a complete read" true
    (match completeness with Partial _ -> true | Complete -> false);
  if source <> `Decision then Sys.remove foreign;
  if source <> `Receipt then Unix.rmdir decision;
  check_empty ()
;;

let test_strict_receipt_history () =
  let name = "unconfirmed-history" in
  with_turn_sources name @@ fun config trace append _ ->
  let open Yojson.Safe.Util in
  let meta = make_meta name in
  let store = Masc.Keeper_types_support.keeper_execution_receipt_store config name in
  append (effect_receipt ~trace ~turn:8 ~ended_at:"2026-06-01T00:00:08Z"
            ~reason:"terminal_effect_failed" ~code:"last-visible");
  let foreign = Filename.concat (Dated_jsonl.base_dir store) "notes.txt" in
  write_file foreign "a strict reader refuses this file";
  let status = K.observe_status ~config ~meta in
  Alcotest.(check string) "retain the fallback for inspection" "last-visible"
    (member "latest_receipt" status.trust |> member "terminal_reason_code" |> to_string);
  Alcotest.(check bool) "an unverified row cannot supply the current action" false
    status.reading.actions.receipt_current;
  Alcotest.(check bool) "no action from the fallback alone" true
    (member "operator_disposition" status.trust = `Null);
  Alcotest.(check bool) "keep the independent historical disposition" true
    (Option.is_some status.reading.actions.recorded);
  Sys.remove foreign;
  Alcotest.(check string) "repair makes the same evidence actionable"
    "effect_review_required" (member "operator_disposition" (detail_trust ~config ~meta) |> to_string)
;;

(* One trust record for two readers. The record of a turn, its receipt and
   what blocks the Keeper quote a provider, a tool or the Keeper. Who may not
   read the Keeper gets the same verdict, without the sentence. *)
let test_the_words_are_for_the_keepers_readers () =
  let name = "quoted-turn" in
  with_turn_sources name @@ fun config trace append _ ->
  let module Evidence = Keeper_runtime_walk_evidence in
  let said = "the tide table hid under the third lamp" in
  let meta = make_meta name in
  let open Yojson.Safe.Util in
  let holds_it json = String_util.contains_substring (Yojson.Safe.to_string json) said in
  let verdict json =
    List.map (fun key -> key, member key json)
      [ "disposition"; "disposition_reason"; "needs_attention"; "attention_reason"
      ; "next_human_action"; "latest_next_action"; "turn_issue" ]
    @ [ "event", json |> member "latest_causal_event" |> member "kind"
      ; "source", json |> member "latest_terminal_reason" |> member "source" ]
  in
  let two_readers what =
    let inside = K.summary_json ~words:true ~config ~meta in
    let outside = K.summary_json ~words:false ~config ~meta in
    Alcotest.(check bool) (what ^ ": the Keeper's reader gets the sentence") true
      (holds_it (member "latest_terminal_reason" inside)
       && holds_it (member "latest_causal_event" inside));
    Alcotest.(check bool) (what ^ ": another reader does not") false (holds_it outside);
    Alcotest.(check bool) (what ^ ": both get one verdict") true (verdict inside = verdict outside);
    inside, outside
  in
  Masc.Keeper_types_support.append_decision_record config name
    (`Assoc [ "event", `String "turn"; "ts_unix", `Float 1_700_000_000.
            ; "trace_id", `String trace; "turn_id", `Int 7
            ; "terminal_reason", Masc.Keeper_turn_terminal.(of_code said |> to_json) ]);
  ignore (two_readers "a decision" : Yojson.Safe.t * Yojson.Safe.t);
  let refused =
    Evidence.observe_failure ~runtime_id:"main" ~attempt:0
      ~dispatch:Runtime_attempt_dispatch.Dispatched
      (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
         { message = said; reason = Agent_core.Retry.Unknown_invalid_request }))
  in
  let lane =
    Evidence.to_yojson
      { Evidence.failures = [ refused ]; terminal = Evidence.Terminal_not_observed }
  in
  append
    (composite_failure ~trace ~turn:8 ~at:"2026-01-01T00:00:00Z" ~code:said
       [ "error", `Assoc [ "kind", `String "api"; "message", `String said ]
       ; "operator_disposition", `String "retry_later"
       ; "operator_disposition_reason", `String "provider_runtime_error"
       ; "sandbox", `Assoc [ "kind", `String "microvm"; "sandbox_root", `String said ]
       ; "runtime", `Assoc [ "outcome", `String "failed"; "lane_evidence", lane ] ]);
  let inside, outside = two_readers "a receipt" in
  let walk json = json |> member "execution" |> member "runtime_lane_observation" in
  Alcotest.(check bool) "the candidate walk goes with the words" true
    (holds_it (walk inside) && walk outside = `Null);
  append (effect_receipt ~trace ~turn:9 ~ended_at:"2026-01-01T00:00:01Z"
            ~reason:"terminal_effect_failed" ~code:said);
  let inside = K.summary_json ~words:true ~config ~meta in
  let outside = K.summary_json ~words:false ~config ~meta in
  Alcotest.(check bool) "an effect review: the code stays with the Keeper's readers" true
    (holds_it inside && not (holds_it outside));
  Alcotest.(check (option string)) "an effect review: every reader sees what is asked"
    (Some "review_effect_before_retry") (member "next_human_action" outside |> to_string_option);
  Masc.Keeper_registry.set_failure_reason ~base_path:config.base_path name
    (Some (Masc.Keeper_registry.Exception said));
  ignore (two_readers "an active blocker" : Yojson.Safe.t * Yojson.Safe.t)
;;

let test_unconfirmed_roster ~has_review () =
  let name = "action-on-partial-read" in
  with_turn_sources name @@ fun config trace append _ ->
  let get () = Option.get (Masc.Keeper_registry.get ~base_path:config.base_path name) in
  let path = Masc.Keeper_types_support.keeper_decision_log_path config name in
  if has_review then
    append (effect_receipt ~trace ~turn:7 ~ended_at:"2026-01-01T00:00:00Z"
              ~reason:"terminal_effect_failed" ~code:"observed")
  else append (passing_receipt trace);
  let known = (observed_roster config (get ())).actions in
  mkdir_p path;
  let row = observed_roster config (get ()) in
  Alcotest.check receipt_disposition "history remains readable" known.recorded row.actions.recorded;
  Alcotest.check receipt_disposition "only verified interventions remain actionable"
    (if has_review then known.effective else None) row.actions.effective;
  Alcotest.(check bool) "a read failure cannot be shown as clear" true
    (match row.attention with
     | Attention_blocked { summary; headline = _ } -> String.trim (Lazy.force summary) <> ""
     | Attention_retrying | Attention_clear -> false);
  Unix.rmdir path;
  Alcotest.check receipt_disposition "a repaired store restores the verified action"
    known.effective (observed_roster config (get ())).actions.effective
;;

let test_recovery_needs_readable_evidence ~receipt ~crashed () =
  let name = "unverified-recovery" in
  let prepare config trace append =
    append (passing_receipt trace);
    if receipt then (
      let store = Masc.Keeper_types_support.keeper_execution_receipt_store config name in
      write_file (Filename.concat (Dated_jsonl.base_dir store) "notes.txt") "not a month")
    else mkdir_p (Masc.Keeper_types_support.keeper_decision_log_path config name)
  in
  with_advice ~prepare name @@ fun _ _ read ->
  let open Keeper_state_machine in
  let _, attention, actions = read {default_conditions with fiber_alive = not crashed} in
  Alcotest.(check (list string)) "no unverified recovery"
    [Masc.Operator_action_catalog.to_string Keeper_probe] actions;
  let open Yojson.Safe.Util in
  Alcotest.(check string) "identify the missing evidence"
    (if receipt then "receipt_store_unreadable" else "decision_store_unreadable")
    (member "reason" attention |> to_string);
  Alcotest.(check string) "blocked by turn evidence" "turn_read_failure"
    (member "source" attention |> to_string)
;;

let test_superseding_code ~duplicate_code () =
  with_failure_turn "superseding-code" @@ fun config trace get append _ _ ->
  let extra =
    if duplicate_code then "terminal_reason_code", `String "conflict"
    else "outcome", `String "conflict"
  in
  append (extra :: effect_receipt ~trace ~turn:7 ~ended_at:"2026-01-01T00:00:00Z"
           ~reason:"terminal_effect_failed" ~code:"original");
  let open Yojson.Safe.Util in
  let meta = (get ()).meta in
  List.iter (fun json ->
    let code = match member "latest_terminal_reason" json with
      | `Null -> None
      | reason -> member "code" reason |> to_string_option
    in
    Alcotest.(check (option string)) "no code can come from a blocker label"
      (if duplicate_code then None else Some "original") code;
    Alcotest.(check string) "the verified action survives" "review_effect_before_retry"
      (member "next_human_action" json |> to_string))
    [K.summary_json ~words:true ~config ~meta; detail_trust ~config ~meta]
;;

let test_partial_turn_attention ~cancelled () =
  let name = "attention-on-partial-read" in
  with_turn_sources name @@ fun config trace _ _ ->
  let module Bridge = Masc.Keeper_status_bridge in
  let module Storage = Masc.Keeper_types_support in
  let meta = make_meta name in
  if cancelled then
    Storage.append_decision_record config name
      (`Assoc [ "event", `String "turn"; "trace_id", `String trace; "turn_id", `Int 7
              ; "ts_unix", `Float 1_800_000_000.
              ; "terminal_reason", Masc.Keeper_turn_terminal.(to_json (of_code "external_cancel")) ]);
  let store = Storage.keeper_execution_receipt_store config name in
  let foreign = Filename.concat (Dated_jsonl.base_dir store) "notes.txt" in
  write_file foreign "not a month";
  let status = K.observe_status ~config ~meta in
  let open Yojson.Safe.Util in
  let next json = member "next_human_action" json |> to_string_option in
  let inspect = Some "inspect_keeper_runtime_trust" in
  if cancelled then (
    Alcotest.(check (option string)) "the earlier decision is visible as history"
      (Some "rerun_if_still_relevant") (member "latest_next_action" status.trust |> to_string_option);
    Alcotest.(check (option string)) "unverified history cannot advise a rerun"
      inspect (next status.runtime));
  let attention, completeness = Bridge.attention_of_reading meta status.reading (Approval_queue_ready 0) in
  Alcotest.(check bool) "a live Keeper with a failed read needs attention" true
    (Option.is_some attention);
  Alcotest.(check (option string)) "operator projections use the same reason" (Some "turn_read_failure")
    (Option.map Masc.Keeper_attention_reason.to_wire attention);
  Alcotest.(check bool) "the projection still requires a retry" true (completeness <> Complete);
  List.iter (fun json ->
    Alcotest.(check (option string)) "current advice only" inspect (next json))
    [status.runtime; status.trust; `Assoc status.attention_fields];
  Sys.remove foreign;
  let repaired = Bridge.observe_runtime config meta in
  let attention, _ = Bridge.attention_of_reading meta repaired (Approval_queue_ready 0) in
  Alcotest.(check bool) "the read failure clears immediately" true (Option.is_none attention)
;;

let test_damaged_turn_intervention ~crashed () =
  let name = "damaged-turn-intervention" in
  let prepare config trace _ =
    let cause = "effect_review_reason", `String "tool_correction_lost" in
    Masc.Keeper_types_support.append_decision_record config name
      (`Assoc [ "event", `String "turn"; "turn_id", `Int 2; "trace_id", `String trace
              ; "ts_unix", `Float 1_700_000_000.
              ; "terminal_reason", `Assoc [ "code", `String "tool_correction_lost"; cause; cause ] ])
  in
  with_advice ~prepare name @@ fun _ _ read ->
  let open Keeper_state_machine in
  let _, attention, actions = read {default_conditions with fiber_alive = not crashed} in
  Alcotest.(check (list string)) "review the current evidence before any recovery"
    [Masc.Operator_action_catalog.to_string Keeper_probe] actions;
  let open Yojson.Safe.Util in
  Alcotest.(check string) "a verdict is different from a read failure" "invalid_turn_verdict"
    (member "source" attention |> to_string);
  Alcotest.(check string) "the exact verdict issue stays visible" "invalid_decision_terminal"
    (member "reason" attention |> to_string)
;;

let test_review_attention ?(streak = false) ~unreadable () =
  let name = "effect-in-projections" in
  with_turn_sources name @@ fun config trace append _ ->
  let module Bridge = Masc.Keeper_status_bridge in
  append (effect_receipt ~trace ~turn:1 ~ended_at:"2026-06-01T00:00:01Z"
    ~reason:"terminal_effect_failed" ~code:"terminal_effect_failed");
  if streak then Masc.Keeper_registry.increment_turn_failures ~base_path:config.base_path name;
  if unreadable then mkdir_p (Masc.Keeper_types_support.keeper_decision_log_path config name);
  let meta = make_meta name in
  let status = K.observe_status ~config ~meta in
  let attention, _ = Bridge.attention_of_reading meta status.reading (Approval_queue_ready 0) in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check (option string)) "the verified effect needs review" (Some "review_effect_before_retry")
      (member "next_human_action" json |> to_string_option))
    [status.trust; status.runtime; `Assoc status.attention_fields];
  Alcotest.(check (option string)) "one operator reason" (Some "effect_review_required")
    (Option.map Masc.Keeper_attention_reason.to_wire attention);
  let attention, _ = Bridge.runtime_attention ~meta status.reading in
  Alcotest.(check bool) "the roster cannot claim this Keeper is clear" true
    (match attention with Attention_blocked _ -> true | _ -> false)
;;

let test_runtime_summary () =
  let module Timeline = Masc.Keeper_runtime_trust_timeline in
  let open Yojson.Safe.Util in
  let fields =
    [ "ended_at", `String "2026-06-01T00:00:00Z"
    ; "outcome", `String (Receipt.outcome_kind_to_receipt_tag `Ok) ]
  in
  let check extras severity label =
    let event = Timeline.receipt_timeline_event ~observed_at_unix:1_700_000_100. (`Assoc (extras @ fields)) in
    Alcotest.(check string) "runtime evidence controls severity" severity (member "severity" event |> to_string);
    Alcotest.(check bool) ("summary ends with runtime=" ^ label) true
      (String.ends_with ~suffix:("runtime=" ^ label) (member "summary" event |> to_string))
  in
  check [] "ok" "not_observed";
  let completed = `Assoc [ "outcome", `String "completed" ] in
  check ["runtime", completed; "runtime", `Null] "warn" "unknown";
  check ["runtime", `Assoc [ "outcome", `String "completed"; "outcome", `String "failed" ]]
    "warn" "unknown"
;;

let test_receipt_severity ~outcomes ~expected () =
  let module Timeline = Masc.Keeper_runtime_trust_timeline in
  let fields = List.map (fun outcome ->
    "outcome", `String (Receipt.outcome_kind_to_receipt_tag outcome)) outcomes in
  let row = `Assoc (("ended_at", `String "2026-06-01T00:00:00Z") :: fields) in
  let event = Timeline.receipt_timeline_event ~observed_at_unix:1_700_000_100. row in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the timeline can only confirm a unique outcome" expected
    (member "severity" event |> to_string)
;;

let test_status_after_trace_change () =
  let name = "changed-during-read" in
  with_turn_sources name @@ fun config _ append _ ->
  let module Registry = Masc.Keeper_registry in
  let base_path = config.base_path in
  let before = make_meta name in
  let trace_id = Result.get_ok (Keeper_id.Trace_id.of_string "old-owner") in
  let stale = { before with runtime = { before.runtime with trace_id } } in
  append (effect_receipt ~trace:"old-owner" ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
    ~reason:"terminal_effect_failed" ~code:"prior");
  let snapshot () = K.observe_status ~config ~meta:stale in
  let check () =
    let open Yojson.Safe.Util in
    let current = snapshot () in
    let summary = K.summary_observation ~words:true ~config ~meta:stale in
    let listed = Result.get_ok (Keeper_id.Keeper_name.of_string name) in
    let roster = Masc.Keeper_tool_surface_ops.ready_row ~runtime_class:"keeper"
        ~now:(Time_compat.now ()) config ~name:listed stale ~group:None in
    Alcotest.(check bool) "another trace cannot yield a ready roster row" true (Option.is_none roster);
    (* The row that stands in for it quotes no file, so nobody has to be told
       that the settings did not read. *)
    let module Row = Masc.Keeper_roster_row in
    let changed =
      Masc.Keeper_tool_surface_ops.changed_trace_row ~runtime_class:"keeper" config listed in
    let told reads =
      Row.row_to_json (Row.row_for_reader ~reads:(Fun.const reads) (Row.Unreadable changed))
      |> member "effective_meta_error" |> member "message" |> to_string
    in
    Alcotest.(check string) "who may not read the Keeper gets the same cause"
      (told true) (told false);
    Alcotest.(check (option string)) "partial detail" (Some "partial")
      (current.trust |> member "projection_diagnostics" |> member "read_completeness" |> to_string_option);
    Alcotest.(check bool) "the old receipt stays historical even without a live turn" true
      (member "operator_disposition" current.trust = `Null);
    Alcotest.(check bool) "do not combine another trace's turn with this one" true
      (member "turn_id" current.trust = `Null);
    Alcotest.(check bool) "another owner's failure is not ours" true
      (Option.is_none current.reading.registry_entry && Option.is_none current.reading.blocker);
    Alcotest.(check bool) "the summary is a partial read" true
      (match summary.completeness with Partial _ -> true | Complete -> false);
    Alcotest.(check string) "a partial read is not proof of health" "Degraded"
      (member "disposition" current.trust |> to_string);
    Alcotest.(check bool) "the stale read cannot establish keepalive status" true
      (List.assoc "keepalive_running" (to_assoc current.runtime) = `Null);
    Alcotest.(check string) "the public reason distinguishes a trace change" "trace_changed"
      (member "disposition_reason" current.trust |> to_string);
    Alcotest.(check bool) "the history survives the incomplete read" true
      (member "latest_receipt" current.trust <> `Null)
  in
  check ();
  let observation_token = Masc.Keeper_turn_observation_token.fresh () in
  Registry.mark_turn_started ~observation_token ~turn_id:8 ~base_path ~wake:Registry.Chat_request name;
  Registry.set_failure_reason ~base_path name
    (Some (Registry.Turn_configuration_error
      { code = "invalid"; field = None; detail = "other trace" }));
  Fun.protect ~finally:(fun () -> Registry.mark_turn_finished ~observation_token ~base_path name)
    check
;;

let test_duplicate_clocks () =
  let module Timeline = Masc.Keeper_runtime_trust_timeline in
  let check_none = Alcotest.(check (option (float 0.))) in
  List.iter (fun (first, second) ->
    let repeated key = [key, `Float first; key, `Float second] in
    let call = `Assoc (("tool", `String "fixture") :: repeated "ts") in
    Alcotest.(check bool) "tool time must be unique" true
      (Result.is_error (Timeline.timeline_call call));
    check_none "a repeated primary clock cannot fall through to the fallback" None
      (Timeline.decision_time (`Assoc (repeated "ts_unix" @ [ "wall_clock", `Float second ])));
    check_none "a repeated fallback clock is not evidence" None
      (Timeline.decision_time (`Assoc (repeated "wall_clock"))))
    [1., 3.; 3., 1.; 2., 2.];
  let at = `String "2026-06-01T00:00:00Z" in
  check_none "receipt timestamps must also be unique" None
    (Timeline.receipt_time (`Assoc ["ended_at", at; "ended_at", at]))
;;

let test_current_decision_events () =
  let module Outcome = Keeper_decision_outcome in
  List.iter
    (fun (outcome, expected_severity) ->
      let wire = Outcome.to_string outcome in
      let row = `Assoc
        [ "event", `String "turn"; "outcome", `String wire
        ; "ts_unix", `Float 1_700_000_000.5; "trace_id", `String "trace"; "turn_id", `Int 7 ]
      in
      let event = Option.get
        (Masc.Keeper_runtime_trust_timeline.decision_timeline_event ~observed_at_unix:1_700_000_100. row) in
      let open Yojson.Safe.Util in
      Alcotest.(check string) wire expected_severity (member "severity" event |> to_string);
      Alcotest.(check int) "Keeper turn" 7 (member "keeper_turn_id" event |> to_int))
    Outcome.[ Success, "ok"; Input_required, "ok"; Checkpoint, "ok"; Failed, "bad"; Rested, "warn" ]
;;

let test_decision_event_requires_writer_evidence () =
  let module Timeline = Masc.Keeper_runtime_trust_timeline in
  let observed_at_unix = 1_700_000_100. in
  let kept label event =
    let open Yojson.Safe.Util in
    Alcotest.(check (float 0.)) (label ^ " is dated by the observation") observed_at_unix
      (member "ts_unix" event |> to_float);
    Alcotest.(check bool) (label ^ " is only an observation") true
      (member "observation_only" event |> to_bool);
    Alcotest.(check bool) (label ^ " says its time was unreadable") true
      (String.ends_with ~suffix:"recorded time unreadable" (member "summary" event |> to_string))
  in
  kept "a pending approval"
    (Timeline.live_pending_approval_timeline_event ~observed_at_unix
       (`Assoc [ "requested_at", `Float 1e18 ]));
  kept "an approval audit row"
    (Option.get (Timeline.approval_event_timeline_event ~observed_at_unix
       (`Assoc [ "event", `String "pending"; "ts", `Float 1e18 ])));
  kept "a transition"
    (Timeline.transition_timeline_event ~observed_at_unix
       (`Assoc [ "wall_clock_at_decision", `Int max_int ]));
  let event = "event", `String "turn" and turn = "turn_id", `Int 3 in
  let outcome = "outcome", `String (Keeper_decision_outcome.to_string Success) in
  let at = "ts_unix", `Float 1_700_000_000. and old = "wall_clock", `Float 1_700_000_000. in
  let decision fields = Timeline.decision_timeline_event ~observed_at_unix (`Assoc fields) in
  List.iter (fun clock -> kept "a decision" (Option.get (decision (event :: outcome :: turn :: clock))))
    [ [old]; ["ts_unix", `Float 1e18]; ["ts_unix", `Int max_int]; [at; at] ];
  List.iter (fun fields ->
    Alcotest.(check bool) "no inferred outcome" true (Option.is_none (decision fields)))
    [ [old; "turn_verdict", `String "run"; turn]
    ; [event; outcome; at; turn; turn]
    ; [event; outcome; at; turn; outcome]
    ; ["event", `String "tool_call"; outcome; turn; at]
    ; [event; "outcome", `String "unmapped"; turn; at] ]
;;

let test_impossible_approval_clocks_stay_visible () =
  let name = "impossible-approval-clocks" in
  with_turn_sources name @@ fun config _ _ _ ->
  let audit =
    Dated_jsonl.open_store
      Dated_jsonl.Store.(at (root_of_base_path ~base_path:config.base_path) Root.Audit_approvals)
  in
  Dated_jsonl.append audit
    (`Assoc [ "event", `String "pending"; "ts", `Float 1e18; "keeper", `String name; "tool", `String "work" ]);
  let request =
    `Assoc [ "id", `String "a"; "requested_at", `Float 1e18
           ; "keeper_name", `String name; "tool_name", `String "work" ]
  in
  let meta = make_meta name in
  let full = K.For_testing.snapshot_json_inner_with_pending_reader ~config ~meta
      ~read_pending:(fun ~base_path:_ -> Ok [ request ])
  in
  let open Yojson.Safe.Util in
  let kinds = full |> member "causal_timeline" |> to_list |> List.map (fun e -> member "kind" e |> to_string) in
  List.iter (fun kind -> Alcotest.(check bool) (kind ^ " stays on the timeline") true (List.mem kind kinds))
    [ "approval_pending_live"; "approval_requested" ];
  List.iter (fun json ->
    Alcotest.(check bool) "an impossible audit time is not shown as a date" true
      (json |> member "approval" |> member "latest_event_at" = `Null))
    [ K.summary_json ~words:true ~config ~meta; full ]
;;

(* One record gives a turn both its outcome and its reason. A clock that
   cannot be read must not leave one of them out. *)
let test_impossible_turn_clocks_stay_visible () =
  let open Yojson.Safe.Util in
  let rows full =
    member "causal_timeline" full |> to_list
    |> List.map (fun row -> member "kind" row |> to_string, row)
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  let undated label expected full =
    let rows = rows full in
    Alcotest.(check (list string)) label expected (List.map fst rows);
    List.iter (fun (kind, row) ->
      Alcotest.(check bool) (kind ^ " is only an observation") true
        (member "observation_only" row |> to_bool);
      Alcotest.(check bool) (kind ^ " says its time was unreadable") true
        (String.ends_with ~suffix:"recorded time unreadable" (member "summary" row |> to_string)))
      rows
  in
  let review = "review_effect_before_retry" in
  (with_turn_sources "impossible-receipt-clock" @@ fun _ trace append observe ->
   append (effect_receipt ~trace ~turn:3 ~ended_at:"no such time"
     ~reason:"terminal_effect_failed" ~code:"opaque");
   let _, full = observe () in
   undated "a receipt keeps its row and its reason" [ "execution_receipt"; "terminal_reason" ] full;
   Alcotest.(check (list (option string))) "both still name the action" [ Some review; Some review ]
     (List.map (fun (_, row) -> member "next_human_action" row |> to_string_option) (rows full)));
  with_turn_sources "impossible-decision-clock" @@ fun config trace _ observe ->
  write_file (Masc.Keeper_types_support.keeper_decision_log_path config "impossible-decision-clock")
    (Yojson.Safe.to_string
       (`Assoc
           [ "event", `String "turn"; "trace_id", `String trace; "turn_id", `Int 3
           ; "ts_unix", `Float 1e18
           ; "outcome", `String (Keeper_decision_outcome.to_string Success)
           ; "terminal_reason", Masc.Keeper_turn_terminal.(to_json (success ())) ])
     ^ "\n");
  let _, full = observe () in
  undated "a decision keeps its outcome and its reason" [ "decision"; "terminal_reason" ] full
;;

let test_terminal_event_wins_equal_times () =
  with_turn_sources "receipt-tie" @@ fun _ trace append observe ->
  append (effect_receipt ~trace ~turn:3 ~ended_at:"2026-06-01T00:00:03Z"
    ~reason:"terminal_effect_failed" ~code:"opaque");
  let summary, full = observe () in
  List.iter (fun json ->
    let open Yojson.Safe.Util in
    let latest = member "latest_causal_event" json in
    Alcotest.(check (option string)) "an equal-time receipt cannot hide its action"
      (Some "review_effect_before_retry") (member "next_human_action" latest |> to_string_option))
    [summary; full]
;;

let test_parallel_approval_events () =
  let name = "two-simultaneous-approvals" in
  with_turn_sources name @@ fun config _ _ _ ->
  let meta = make_meta name in
  let request id =
    `Assoc [ "id", `String id; "requested_at", `Float 1_700_000_000.
           ; "keeper_name", `String name; "tool_name", `String "work"
           ; "task_id", `String ("task-" ^ id) ]
  in
  let full = K.For_testing.snapshot_json_inner_with_pending_reader ~config ~meta
      ~read_pending:(fun ~base_path:_ -> Ok [ request "a"; request "b" ])
  in
  let open Yojson.Safe.Util in
  let tasks =
    full |> member "causal_timeline" |> to_list
    |> List.filter_map (fun event ->
      if member "kind" event = `String "approval_pending_live"
      then to_string_option (member "task_id" event) else None)
  in
  Alcotest.(check (list string)) "distinct simultaneous requests keep queue order"
    [ "task-a"; "task-b" ] tasks
;;

let with_tool_rows f =
  let name = "simultaneous-tool-calls" in
  with_turn_sources name @@ fun config trace receipt observe ->
  let module Log = Masc.Keeper_tool_call_log in
  Log.reset_for_testing ();
  Log.init ~base_path:config.base_path ();
  Fun.protect ~finally:Log.reset_for_testing @@ fun () ->
  let store = Option.get (Log.store ()) in
  let append ?(ids = []) ?(trace_id = trace) keeper task ts =
    Dated_jsonl.append store
      (`Assoc (ids @ [ "keeper", `String keeper; "trace_id", `String trace_id; "ts", `Float ts
              ; "tool", `String "work"; "task_id", `String task
              ; "execution_id", `String task; "disposition", `String "completed"
              ; "mcp_view", `String "not-in-model-status"
              ; "mcp_images", `List [ `String "not-in-model-status" ] ]))
  in
  f config name trace append receipt observe
;;

(* The timeline shows twelve rows. A row with no readable time gets a place
   only when the dated rows leave one. The approval itself is counted either
   way. *)
let test_dated_rows_come_before_observations () =
  with_tool_rows @@ fun config name _ append _ _ ->
  let open Yojson.Safe.Util in
  let audit =
    Dated_jsonl.open_store
      Dated_jsonl.Store.(at (root_of_base_path ~base_path:config.base_path) Root.Audit_approvals)
  in
  let resolve ts =
    Dated_jsonl.append audit
      (`Assoc [ "event", `String "resolved"; "ts", `Float ts; "keeper", `String name
              ; "tool", `String "work" ])
  in
  let request =
    `Assoc [ "id", `String "a"; "requested_at", `Float 1e18
           ; "keeper_name", `String name; "tool_name", `String "work" ]
  in
  let meta = make_meta name in
  let check label expected =
    let full = K.For_testing.snapshot_json_inner_with_pending_reader ~config ~meta
        ~read_pending:(fun ~base_path:_ -> Ok [ request ])
    in
    let rows = member "causal_timeline" full |> to_list in
    let observed = List.filter (fun row -> member "observation_only" row |> to_bool) rows in
    Alcotest.(check int) "twelve rows" 12 (List.length rows);
    Alcotest.(check (list string)) label expected
      (List.map (fun row -> member "kind" row |> to_string) observed);
    Alcotest.(check int) "the approval is counted" 1
      (full |> member "approval" |> member "pending_count" |> to_int)
  in
  List.iter (fun i ->
    append name (Printf.sprintf "call-%d" i) (1_700_000_000. +. float_of_int i))
    (List.init 6 Fun.id);
  List.iter (fun i -> resolve (1_700_000_100. +. float_of_int i)) (List.init 5 Fun.id);
  check "eleven dated rows leave one place" [ "approval_pending_live" ];
  resolve 1_700_000_200.;
  check "twelve dated rows leave none" []
;;

let test_prior_turn_is_history source () =
  with_tool_rows @@ fun config name trace append receipt observe ->
  let module Registry = Masc.Keeper_registry in
  let observation_token = Masc.Keeper_turn_observation_token.fresh () in
  let base_path = config.base_path in
  Registry.mark_turn_started ~observation_token ~turn_id:8
    ~base_path ~wake:Registry.Chat_request name;
  Fun.protect
    ~finally:(fun () -> Registry.mark_turn_finished ~observation_token ~base_path name)
    (fun () ->
       let record =
         match source with
         | `Receipt ->
           receipt (effect_receipt ~trace ~turn:7 ~ended_at:"2026-06-01T00:00:07Z"
             ~reason:"terminal_effect_failed" ~code:"opaque");
           "latest_receipt"
         | `Decision | `Duplicate ->
           let terminal =
             Masc.Keeper_turn_terminal.of_disposition ~source:"typed_error"
               (Masc.Keeper_turn_disposition.Effect_review_required
                  { reason = Tool_correction_lost; code = "opaque" })
           in
           let ids =
             if source = `Decision then [ "turn_id", `Int 7 ]
             else [ "turn_id", `Int 8; "turn_id", `Int 8 ]
           in
           Masc.Keeper_types_support.append_decision_record config name
             (`Assoc (ids @ [ "event", `String "turn"; "ts_unix", `Float 2_000_000_000.
                 ; "trace_id", `String trace
                 ; "terminal_reason", Masc.Keeper_turn_terminal.to_json terminal ]));
           "latest_decision"
         | `Tool ->
           append ~ids:[ "keeper_turn_id", `Int 7 ] name "old-call" 1_700_000_000.;
           "latest_tool_call"
       in
       let summary, full = observe () in
       let detail = K.observe_status ~config ~meta:(make_meta name) in
       let open Yojson.Safe.Util in
       List.iter (fun json ->
         Alcotest.(check bool) "the previous effect does not direct the current turn" false
           (member "next_human_action" json = `String "review_effect_before_retry"))
         [summary; full; detail.runtime; detail.trust];
       Alcotest.(check (option int)) "the live Keeper turn stays current" (Some 8)
         (member "turn_id" full |> to_int_option);
       Alcotest.(check bool) "the original row remains inspectable" true
         (member record full <> `Null))
;;

let test_tool_then_receipt () =
  with_tool_rows @@ fun _ name trace append receipt observe ->
  let ended_at = "2026-06-01T00:00:07Z" in
  let second = Option.get (Masc_domain.parse_iso8601_opt ended_at) in
  let turn n = [ "keeper_turn_id", `Int n ] in
  receipt (effect_receipt ~trace ~turn:3 ~ended_at ~reason:"terminal_effect_failed" ~code:"opaque");
  let check ?trace_id ids fraction terminal =
    append ~ids ?trace_id name (string_of_float fraction) (second +. fraction);
    let summary, full = observe () in
    List.iter (fun json ->
      let open Yojson.Safe.Util in
      let event = json |> member "latest_causal_event" in
      Alcotest.(check (option string)) "receipt precision cannot undo the accepted turn order"
        (if terminal then Some "review_effect_before_retry" else None)
        (event |> member "next_human_action" |> to_string_option))
      [summary; full];
    let open Yojson.Safe.Util in
    let order =
      full |> member "causal_timeline" |> to_list
      |> List.filter_map (fun event ->
        match member "kind" event with
        | `String "execution_receipt" -> Some "closed"
        | `String "tool_call" -> to_string_option (member "task_id" event)
        | _ -> None)
    in
    let position id = Option.get (List.find_index (String.equal id) order) in
    Alcotest.(check bool) "later turns do not invert a completed turn's history" true
      (position "closed" < position (string_of_float 0.125))
  in
  check (turn 3) 0.125 true;
  check (turn 4) 0.250 false;
  check ~trace_id:"unrelated" (turn 3) 0.375 false;
  check [ "turn_id", `Int 3 ] 0.500 false;
  check (turn 3 @ turn 3) 0.625 false;
  check (turn 3) 1.125 false
;;

let test_calls_tie_across_turns fraction () =
  with_tool_rows @@ fun _ name trace append receipt observe ->
  let ended_at = "2026-06-01T00:00:07Z" in
  let ts = Option.get (Masc_domain.parse_iso8601_opt ended_at) +. fraction in
  let call turn id = append ~ids:[ "keeper_turn_id", `Int turn ] name id ts in
  call 3 "a";
  call 3 "b";
  receipt (effect_receipt ~trace ~turn:3 ~ended_at ~reason:"terminal_effect_failed" ~code:"opaque");
  call 4 "c";
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  let tasks =
    full |> member "causal_timeline" |> to_list
    |> List.filter_map (fun event ->
      match member "kind" event with
      | `String "execution_receipt" -> Some "closed"
      | `String "tool_call" -> to_string_option (member "task_id" event)
      | _ -> None)
  in
  Alcotest.(check (list string)) "a receipt closes only its own turn"
    [ "c"; "closed"; "b"; "a" ] tasks;
  List.iter (fun json ->
    Alcotest.(check (option string)) "the later turn owns the newest event" (Some "c")
      (json |> member "latest_causal_event" |> member "task_id" |> to_string_option))
    [summary; full]
;;

let test_tools_in_one_second () =
  with_tool_rows @@ fun _ name _ append _ observe ->
  append name "earlier" 1_700_000_000.125;
  append name "later" 1_700_000_000.750;
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  let calls =
    member "causal_timeline" full |> to_list
    |> List.filter_map (fun event ->
      if member "kind" event = `String "tool_call"
      then to_string_option (member "task_id" event) else None)
  in
  Alcotest.(check (list string)) "every ledger entry occurs once in order"
    [ "later"; "earlier" ] calls;
  List.iter (fun json ->
    Alcotest.(check string) "newest event" "later"
      (json |> member "latest_causal_event" |> member "task_id" |> to_string))
    [summary; full]
;;

let test_command_results_in_trust () =
  with_tool_rows @@ fun config name trace _ _ _ ->
  let module Command = Masc.Keeper_command_result in
  let open Yojson.Safe.Util in
  let meta = make_meta name in
  let command =
    Alcotest.testable
      (fun ppf result -> Format.pp_print_string ppf (Yojson.Safe.to_string (Command.to_json result)))
      ( = )
  in
  let check ?(tool_name = "Execute") ?(wire_outcome = Tool_result.Ok)
      ?(disposition = Tool_result.Completed ()) ?evidence ?fact task_id expected severity =
    let fields = Option.value evidence
        ~default:(List.map Command.evidence_field (Option.to_list expected)) in
    (* Deliberately contradict the producer evidence with a zero exit in the output. *)
    Masc.Keeper_tool_call_log.log_call ~keeper_name:name ~trace_id:trace ~keeper_turn_id:4
      ~task_id ~tool_name ~input:(`Assoc [ "command", `String "private-input" ])
      ~output_text:{|{"status":{"kind":"exit","code":0},"output":"private-output"}|}
      ~duration_ms:3. ~wire_outcome ~disposition ~execution_evidence:(`Assoc fields)
      ~on_committed:(fun () -> ()) ();
    let full = (K.observe_status ~config ~meta).trust in
    let public = K.summary_json ~words:false ~config ~meta in
    let latest = member "latest_tool_call" full in
    Alcotest.(check (option command)) (task_id ^ " retains producer evidence") expected
      (Command.of_evidence ~tool:tool_name (Some latest));
    let event = full |> member "causal_timeline" |> to_list
      |> List.find (fun event -> member "task_id" event = `String task_id) in
    List.iter (fun event ->
      Alcotest.(check string) "same recorded operation" task_id (member "task_id" event |> to_string);
      Alcotest.(check string) task_id severity (member "severity" event |> to_string);
      Option.iter (fun data ->
        Alcotest.(check bool) (task_id ^ " reports observed value") true
          (String_util.contains_substring (member "summary" event |> to_string) data)) fact;
      Alcotest.(check bool) "no input, output or background receipt address" false
        (String_util.contains_substring (Yojson.Safe.to_string event) "private-"))
      [ event; member "latest_causal_event" full; member "latest_causal_event" public ]
  in
  let zero = Command.Process (Unix.WEXITED 0) in
  check "clean-exit" (Some zero) "ok";
  check ~tool_name:"tool_execute" ~fact:"124" "exit-124" (Some (Process (Unix.WEXITED 124))) "bad";
  check ~fact:"37.5" "deadline" (Some (Timed_out (Named_by_caller 37.5))) "bad";
  check ~fact:"SIGTERM" "signal" (Some (Process (Unix.WSIGNALED Sys.sigterm))) "bad";
  check "pending" (Some (Started "private-receipt")) "warn";
  check "uncertain" (Some Effect_unknown) "warn";
  check ~evidence:[] "absent" (Some Unknown) "warn";
  check ~evidence:[ Command.evidence_field zero; Command.evidence_field Unknown ]
    "ambiguous" (Some Unknown) "warn";
  check ~wire_outcome:Tool_result.Error ~fact:(Process_exit_text.of_status (Unix.WEXITED 0))
    "lost-reply" (Some zero) "bad";
  check ~wire_outcome:Tool_result.Unknown "unconfirmed-reply" (Some zero) "warn";
  check ~disposition:(Tool_result.Failed Tool_result.Runtime_failure) "failed-call" (Some zero) "bad";
  check ~disposition:(Tool_result.Deferred ()) "deferred-call" (Some zero) "warn";
  check ~tool_name:"Read" ~evidence:[ Command.evidence_field (Process (Unix.WEXITED 1)) ]
    "unrelated" None "ok"
;;

let test_latest_outside_global_tail () =
  with_tool_rows @@ fun _ name _ append _ observe ->
  append name "own" 1_700_000_000.;
  for i = 1 to 25 do append "neighbor" (string_of_int i) (1_700_000_000. +. float_of_int i) done;
  let summary, full = observe () in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check (option string)) "a quiet Keeper retains the same causal event" (Some "own")
      (member "latest_causal_event" json |> member "task_id" |> to_string_option))
    [full; summary];
  let last = member "latest_tool_call" full in
  Alcotest.(check bool) "the indexed call remains available" true (last <> `Null);
  Alcotest.(check string) "own Keeper" "own" (last |> member "task_id" |> to_string);
  List.iter (fun field ->
    Alcotest.(check bool) ("excluded " ^ field) true (member field last = `Null))
    [ "mcp_images"; "mcp_view" ]
;;

let test_only_keeper_turn_ids () =
  with_tool_rows @@ fun _ name _ append _ observe ->
  append ~ids:[ "turn", `Int 33 ] name "agent" 1_700_000_000.;
  append ~ids:[ "turn_id", `Int 22 ] name "decision" 1_700_000_001.;
  append ~ids:[ "keeper_turn_id", `Int 19; "keeper_turn_id", `Int 19 ] name "duplicate" 1_700_000_002.;
  append ~ids:[ "keeper_turn_id", `Int 0; "turn", `Int 44 ] name "real" 1_700_000_003.;
  let _, detail = observe () in
  let open Yojson.Safe.Util in
  let turns =
    member "causal_timeline" detail |> to_list
    |> List.filter_map (fun row ->
      if member "kind" row = `String "tool_call"
      then Some (member "keeper_turn_id" row |> to_int_option)
      else None)
  in
  Alcotest.(check (list (option int))) "only a unique Keeper id is evidence"
    [ Some 0; None; None; None ] turns
;;

let test_tool_time_isolation () =
  with_tool_rows @@ fun config name _ append _ _ ->
  append name "out-of-range" 1e18;
  append "neighbor" "healthy" 1_700_000_000.;
  let profile_snapshot = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path in
  let view, _ = K.fleet_readers ~keeper_names:[name; "neighbor"]
      ~profile_snapshot ~config in
  let broken = view ~words:true ~meta:(make_meta name) in
  let healthy = view ~words:true ~meta:(make_meta "neighbor") in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "the bad timestamp is visible" true (broken.completeness <> Complete);
  Alcotest.(check bool) "other tool calls remain available" true (healthy.completeness = Complete);
  Alcotest.(check (option string)) "the healthy observation survives" (Some "healthy")
    (member "latest_causal_event" healthy.json |> member "task_id" |> to_string_option);
  let detail = detail_trust ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "detail exposes the failed observation" true
    (member "recent_tool_calls_unavailable" detail <> `Null);
  Alcotest.(check bool) "no invented timestamp" true (member "latest_tool_call" detail = `Null)
;;

let test_projector_does_not_rebuild () =
  with_tool_rows @@ fun _ name _ append _ _ ->
  let module Index = Masc.Keeper_tool_call_index in
  let store = Option.get (Masc.Keeper_tool_call_log.store ()) in
  append name "work" 1_700_000_000.;
  ignore (Result.get_ok (Index.recent_rows ~store ~keeper_name:name ~n:1 ()));
  let ledger_dir = Dated_jsonl.base_dir store in
  let path = Index.database_path ~ledger_dir in
  let before = Unix.stat path in
  let calls = ref 0 in
  let project _ = incr calls; raise (Unix.Unix_error (Unix.EOVERFLOW, "project", "")) in
  (match Index.latest_by_keeper ~store ~keeper_names:[name] ~project with
   | exception Unix.Unix_error (Unix.EOVERFLOW, "project", "") -> ()
   | _ -> Alcotest.fail "the projector failure was handled as a ledger error");
  Alcotest.(check int) "no storage retry" 1 !calls;
  Alcotest.(check int) "same database" before.st_ino (Unix.stat path).st_ino
;;

let test_tool_projection_capture () =
  with_tool_rows @@ fun config name _ append _ _ ->
  let profiles = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path in
  let read () =
    let observe, _ = K.fleet_readers ~keeper_names:[ name; "neighbor"; "empty"; name ] ~profile_snapshot:profiles ~config in
    fun keeper ->
      let open Yojson.Safe.Util in
      let result = observe ~words:true ~meta:(make_meta keeper) in
      match member "latest_causal_event" result.json with
      | `Null -> None
      | event -> event |> member "task_id" |> to_string_option
  in
  append name "first" 1_700_000_000.;
  append "neighbor" "older" 1_700_000_002.;
  append "neighbor" "other" 1_700_000_002.;
  let captured = read () in
  Alcotest.(check (option string)) "first row opens the view" (Some "first") (captured name);
  append "neighbor" "new" 1_700_000_003.;
  Alcotest.(check (option string)) "a sibling sees the exact same ledger" (Some "other")
    (captured "neighbor");
  let next = read () in
  Alcotest.(check (option string)) "a new view sees the append" (Some "new") (next "neighbor");
  Alcotest.(check (option string)) "a Keeper with no activity" None (next "empty")
;;

let test_tool_projection_index_error () =
  with_tool_rows @@ fun config name _ append _ observe ->
  append name "first" 1_700_000_000.;
  let ledger_dir = Option.get (Masc.Keeper_tool_call_log.store_dir ()) in
  let index_path = Masc.Keeper_tool_call_index.database_path ~ledger_dir in
  let meta = make_meta name in
  Unix.mkdir index_path 0o700;
  let _, detail = observe () in
  let summary = K.summary_observation ~words:true ~config ~meta:(make_meta name) in
  let open Yojson.Safe.Util in
  let unavailable json = member "recent_tool_calls_unavailable" json |> to_string_option in
  Alcotest.(check bool) "failed to read the index" true (Option.is_some (unavailable detail));
  Alcotest.(check bool) "summary also carries the error" true (Option.is_some (unavailable summary.json));
  let outside = K.summary_observation ~words:false ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "a reader who may not read the Keeper learns that the calls did not read" true
    (Option.is_some (unavailable outside.json));
  Alcotest.(check bool) "but not the ledger's error" false
    (String_util.contains_substring (Yojson.Safe.to_string outside.json)
       (Option.get (unavailable summary.json)));
  (match summary.completeness with
   | Partial _ -> ()
   | Complete -> Alcotest.fail "the ledger could not be read");
  let compact () = Operator_control_snapshot_trust.keeper_runtime_trust_observation
      ~words:true ~config ~meta
  in
  let full () = detail_trust ~config ~meta:(make_meta name) in
  Alcotest.(check bool) "unavailable in the detail" true (Option.is_some (unavailable (full ())));
  for _ = 1 to 2 do
    let failed = compact () in
    match failed.completeness with
    | Partial _ ->
      Alcotest.(check bool) "the index error survives each read" true
        (Option.is_some (unavailable failed.json))
    | Complete -> Alcotest.fail "the index still cannot be read"
  done;
  Unix.rmdir index_path;
  let recovered = compact () in
  Alcotest.(check bool) "a healthy read is complete" true (recovered.completeness = Complete);
  Alcotest.(check (option string)) "the retained call returns after repair" (Some "first")
    (member "latest_causal_event" recovered.json |> member "task_id" |> to_string_option);
  Alcotest.(check (option string)) "a detailed read can recover too" (Some "first")
    (member "latest_tool_call" (full ()) |> member "task_id" |> to_string_option)
;;

let test_tool_projection_workspace () =
  with_tool_rows @@ fun config name _ append _ _ ->
  append name "foreign" 1_700_000_000.;
  let base_path = Filename.concat config.base_path "other" in
  Unix.mkdir base_path 0o700;
  let config = { config with base_path } in
  let meta = make_meta name in
  let summary = K.summary_observation ~words:true ~config ~meta in
  let detail = K.For_testing.snapshot_json_inner_with_pending_reader ~config ~meta
      ~read_pending:(fun ~base_path:_ -> Ok []) in
  let open Yojson.Safe.Util in
  List.iter (fun json ->
    Alcotest.(check bool) "the other workspace is unavailable" true
      (member "recent_tool_calls_unavailable" json <> `Null);
    Alcotest.(check bool) "no cross-workspace call" true (member "latest_tool_call" json = `Null);
    Alcotest.(check bool) "no cross-workspace cause" true (member "latest_causal_event" json = `Null))
    [ summary.json; detail ]
;;

let test_active_blocker_overrides_success_until_cleared () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  init_runtime_default_for_tests ();
  let base_dir = temp_dir () in
  let config = Masc.Workspace.default_config base_dir in
  let initial = make_meta "runtime-trust-receipt-scope" in
  let meta =
    { initial with runtime =
        { initial.runtime with usage =
            { initial.runtime.usage with total_turns = 7; last_turn_ts = 1000.5 } } }
  in
  let entry = Masc.Keeper_registry.register_offline ~base_path:base_dir meta.name meta in
  Fun.protect
    ~finally:(fun () ->
      ignore (Masc.Keeper_registry.unregister_exact entry);
      Fs_compat.remove_tree base_dir)
    (fun () ->
      Masc.Keeper_registry.set_failure_reason ~base_path:base_dir meta.name
        (Some (Masc.Keeper_registry.Exception "scope fixture failure"));
      let store = Masc.Keeper_types_support.keeper_execution_receipt_store config meta.name in
      let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let observe receipt_trace turn =
        Dated_jsonl.append store
          (`Assoc
            [ "trace_id", `String receipt_trace; "turn_count", `Int turn
            ; "ended_at", `String "1970-01-01T00:16:40Z"
            ; "operator_disposition", `String "pass"
            ; "operator_disposition_reason", `String "healthy"
            ; "terminal_reason_code", `String "success" ]);
        K.For_testing.snapshot_json_inner_with_pending_reader
          ~read_pending:(fun ~base_path:_ -> Ok []) ~config ~meta
      in
      let open Yojson.Safe.Util in
      List.iter (fun (label, receipt_trace, turn, expected) ->
        let snapshot = observe receipt_trace turn in
        Alcotest.(check string) (label ^ " disposition") expected
          (snapshot |> member "disposition" |> to_string);
        Alcotest.(check string) (label ^ " history retained") receipt_trace
          (snapshot |> member "latest_receipt" |> member "trace_id" |> to_string);
        (* The Alert's cause is the blocker, not the success before it, and
           the registry recorded when its failure happened. *)
        let causal = snapshot |> member "latest_causal_event" in
        Alcotest.(check string) (label ^ " causal event is the blocker")
          "runtime_blocker" (causal |> member "kind" |> to_string);
        Alcotest.(check bool) (label ^ " blocker is dated by its failure")
          false (causal |> member "observation_only" |> to_bool))
        [ "previous turn in same second", trace_id, 6, "Alert"
        ; "different trace with same turn", "previous-trace", 7, "Alert"
        ; "same turn before later failure", trace_id, 7, "Alert" ];
      Alcotest.(check string) "the summary names the same cause" "runtime_blocker"
        (K.summary_json ~words:true ~config ~meta
         |> member "latest_causal_event" |> member "kind" |> to_string);
      Masc.Keeper_registry.set_failure_reason ~base_path:base_dir meta.name None;
      let recovered = observe trace_id 7 in
      Alcotest.(check string) "registry recovery restores receipt disposition" "Pass"
        (recovered |> member "disposition" |> to_string);
      Alcotest.(check bool) "a cleared blocker is no longer the cause" false
        (String.equal "runtime_blocker"
           (recovered |> member "latest_causal_event" |> member "kind" |> to_string)))
;;

let test_historical_runtime_observation_projections () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  init_runtime_default_for_tests ();
  let base_dir = temp_dir () in
  let config = Masc.Workspace.default_config base_dir in
  let meta = make_meta "runtime-walk-history" in
  let entry = Masc.Keeper_registry.register_offline ~base_path:base_dir meta.name meta in
  Fun.protect
    ~finally:(fun () ->
      ignore (Masc.Keeper_registry.unregister_exact entry);
      Fs_compat.remove_tree base_dir)
    (fun () -> Masc_test_deps.with_workspace base_dir @@ fun () ->
      Masc.Keeper_registry.set_failure_reason ~base_path:base_dir meta.name
        (Some (Masc.Keeper_registry.Exception "current failure"));
      let store = Masc.Keeper_types_support.keeper_execution_receipt_store config meta.name in
      let project () =
        let trust = K.summary_json ~words:true ~config ~meta in
        let compact = Server_dashboard_http_composite_claims.composite_execution_receipt_json
          ~config ~keeper_name:meta.name in
        let open Yojson.Safe.Util in
        let trust_observation = trust |> member "execution" |> member "runtime_lane_observation" in
        let compact_observation = compact |> member "runtime_lane_observation" in
        Alcotest.(check bool) "trust and compact relay the same historical observation"
          true (trust_observation = compact_observation);
        Alcotest.(check string) "historical evidence cannot clear the current blocker"
          "Alert" (trust |> member "disposition" |> to_string);
        trust_observation
      in
      Alcotest.(check bool) "no stored receipt is not an observed empty walk"
        true (project () = `Null);
      let module Evidence = Keeper_runtime_walk_evidence in
      let failure = Evidence.observe_failure ~runtime_id:"previous.runtime" ~attempt:0
        ~dispatch:Runtime_attempt_dispatch.Dispatched
        (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
           { message="Prompt exceeds max length"; reason=Agent_core.Retry.Unknown_invalid_request })) in
      let evidence = Evidence.to_yojson
        { Evidence.failures=[failure]; terminal=Evidence.Terminal_not_observed } in
      let identity =
        [ "trace_id", `String "previous-trace"; "turn_count", `Int 2
        ; "ended_at", `String "2026-06-01T00:00:00Z" ] in
      let row identity runtime = `Assoc
        (identity @ [ "terminal_reason_code", `String "success"
                    ; "operator_disposition", `String "pass"
                    ; "operator_disposition_reason", `String "healthy" ] @ runtime) in
      let cases =
        [ "explicit no capture", identity, ["runtime", `Assoc ["lane_evidence", `Null]], "not_observed", true
        ; "observed empty", identity,
          ["runtime", `Assoc ["lane_evidence", Evidence.to_yojson Evidence.empty]], "observed", true
        ; "previous failure", identity, ["runtime", `Assoc ["lane_evidence", evidence]], "observed", true
        ; "missing runtime", identity, [], "unreadable", true
        ; "corrupt runtime", identity, ["runtime", `Bool false], "unreadable", true
        ; "missing evidence", identity, ["runtime", `Assoc []], "unreadable", true
        ; "corrupt evidence", identity, ["runtime", `Assoc ["lane_evidence", `List []]], "unreadable", true
        ; "duplicate evidence", identity,
          ["runtime", `Assoc ["lane_evidence", evidence; "lane_evidence", evidence]], "unreadable", true
        ; "duplicate runtime", identity,
          ["runtime", `Assoc ["lane_evidence", evidence]; "runtime", `Null], "unreadable", true
        ; "missing identity", List.remove_assoc "trace_id" identity,
          ["runtime", `Assoc ["lane_evidence", evidence]], "unreadable", false
        ; "duplicate identity", ("trace_id", `String "another-trace")::identity,
          ["runtime", `Assoc ["lane_evidence", evidence]], "unreadable", false
        ; "missing turn", List.remove_assoc "turn_count" identity,
          ["runtime", `Assoc ["lane_evidence", evidence]], "unreadable", false
        ; "explicit unknown turn", ("turn_count", `Null)::List.remove_assoc "turn_count" identity,
          ["runtime", `Assoc ["lane_evidence", evidence]], "observed", true ] in
      List.iter (fun (label, identity, runtime, state, has_turn) ->
        Dated_jsonl.append store (row identity runtime);
        let observation = project () in
        let open Yojson.Safe.Util in
        Alcotest.(check string) (label ^ " state") state
          (observation |> member "state" |> to_string);
        let turn = member "turn" observation in
        if has_turn then (
          Alcotest.(check string) (label ^ " binds the source trace, not current meta")
            "previous-trace" (turn |> member "trace_id" |> to_string);
          Alcotest.(check bool) (label ^ " preserves the source turn, including explicit null")
            true (member "turn_count" turn = List.assoc "turn_count" identity))
        else Alcotest.(check bool) (label ^ " does not invent turn identity") true (turn = `Null);
        if String.equal label "previous failure" then
          Alcotest.(check bool) "earlier unclassified refusal survives both projections"
            true (member "evidence" observation = Evidence.to_observation_yojson
              { Evidence.failures=[failure]; terminal=Evidence.Terminal_not_observed })) cases)
;;

let drop_value reason =
  P.metric_value_or_zero
    P.metric_persistence_read_drops
    ~labels:[ "surface", "keeper_runtime_trust_decision_log"; "reason", reason ]
    ()
;;

let test_snapshot_counts_malformed_decision_rows () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-decision-drop" in
       let meta = make_meta keeper_name in
       let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper_name in
       let entry_error = Read_drop_reason.to_wire Read_drop_reason.Entry_load_error in
       let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
       let before_entry_error = drop_value entry_error in
       let before_invalid_payload = drop_value invalid_payload in
       write_file
         path
         (String.concat
            "\n"
            [ Yojson.Safe.to_string
                (`Assoc
                    [ "turn_id", `Int 11
                    ; "event", `String "turn"
                    ; "telemetry", `Assoc [ "selected_model", `String "test-model" ]
                    ])
            ; Yojson.Safe.to_string (`List [])
            ; "{not-json"
            ]
          ^ "\n");
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check int)
         "falls back to older valid decision"
         11
         (snapshot |> member "latest_decision" |> member "turn_id" |> to_int);
       Alcotest.(check string)
         "selected model survives fallback"
         "test-model"
         (snapshot |> member "active_model" |> to_string);
       Alcotest.(check (float 0.001))
         "malformed json increments entry error"
         1.0
       (drop_value entry_error -. before_entry_error);
       Alcotest.(check (float 0.001))
         "non-object row increments invalid payload"
         1.0
         (drop_value invalid_payload -. before_invalid_payload))
;;

(* Same shape as the test above with one byte of difference: no trailing
   newline. That is what an append caught in flight looks like on disk, and it
   is the only thing separating it from the malformed-row case, which ends
   with "\n" and must keep counting as entry_load_error. Classifying by line
   position alone cannot tell them apart; an earlier attempt that did was
   caught by the test above. *)
let test_snapshot_counts_unterminated_tail_separately () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-decision-tail" in
       let meta = make_meta keeper_name in
       let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper_name in
       let entry_error = Read_drop_reason.to_wire Read_drop_reason.Entry_load_error in
       let tail_partial = Read_drop_reason.to_wire Read_drop_reason.Tail_partial_write in
       let before_entry_error = drop_value entry_error in
       let before_tail_partial = drop_value tail_partial in
       write_file
         path
         (String.concat
            "\n"
            [ Yojson.Safe.to_string
                (`Assoc
                    [ "turn_id", `Int 21
                    ; "event", `String "turn"
                    ; "telemetry", `Assoc [ "selected_model", `String "tail-model" ]
                    ])
            ; {|{"turn_id": 22, "event": "tu|}
            ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check int)
         "falls back past the in-flight append"
         21
         (snapshot |> member "latest_decision" |> member "turn_id" |> to_int);
       Alcotest.(check (float 0.001))
         "unterminated tail counts as tail_partial_write"
         1.0
         (drop_value tail_partial -. before_tail_partial);
       Alcotest.(check (float 0.001))
         "and stays off the data-integrity reason"
         0.0
         (drop_value entry_error -. before_entry_error))
;;

(* This executable never says [Fact_cell.keep_in_this_process]: it stands for
   a process that does not write the decision record. Each read is of the
   file, so a row that reached the file without this process's append is the
   next answer. *)
let test_a_process_that_does_not_write_the_record_reads_it_every_time () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-decision-unkept" in
       let path = Masc.Keeper_types_support.keeper_decision_log_path config keeper_name in
       let turn () =
         K.latest_decision_json ~config ~keeper_name
         |> Option.map (fun row -> Yojson.Safe.Util.(row |> member "turn_id" |> to_int))
       in
       let row turn = Yojson.Safe.to_string (`Assoc [ "turn_id", `Int turn ]) ^ "\n" in
       write_file path (row 1);
       Alcotest.(check (option int)) "the row in the file" (Some 1) (turn ());
       write_file path (row 1 ^ row 2);
       Alcotest.(check (option int))
         "a row another hand wrote is the next answer"
         (Some 2)
         (turn ()))
;;

let test_snapshot_uses_receipt_runtime_model_when_decision_absent () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-receipt-model" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "turn_count", `Int 7
             ; "ended_at", `String "2026-06-01T00:00:00Z"
             ; ( "runtime"
               , `Assoc
                   [ "name", `String "runtime-test"
                   ; "selected_model", `String "receipt-model"
                   ; "attempt_count", `Int 1
                   ; "fallback_applied", `Bool false
                   ; "outcome", `String "completed"
                   ] )
             ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "active model falls back to receipt"
         "receipt-model"
         (snapshot |> member "active_model" |> to_string);
       Alcotest.(check string)
         "execution provider selected model follows receipt"
         "receipt-model"
         (snapshot |> member "execution" |> member "provider_selected_model" |> to_string))
;;

let test_observation_not_dispatched_receipt_remains_non_blocking () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-observation-not-dispatched" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
               (* Typed execution-limit observations project to receipt
                  success. They do not create a Keeper blocker or terminal
                  lifecycle decision. *)
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String "not_dispatched"
             ]);
       let snapshot = snapshot_with_running_keeper ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "display disposition"
         "Pass"
         (snapshot |> member "disposition" |> to_string);
       Alcotest.(check string)
         "display reason"
         "healthy"
         (snapshot |> member "disposition_reason" |> to_string);
       Alcotest.(check bool)
         "needs attention"
         false
         (snapshot |> member "needs_attention" |> to_bool);
       Alcotest.(check string)
         "operator disposition remains receipt truth"
         "pass"
         (snapshot |> member "operator_disposition" |> to_string);
       Alcotest.(check string)
         "operator disposition reason remains receipt truth"
         "healthy"
         (snapshot |> member "operator_disposition_reason" |> to_string))
;;

let test_summary_and_snapshot_share_trust_projection () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-shared-projection" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ]);
       let snapshot = detail_trust ~config ~meta in
       let summary = K.summary_json ~words:true ~config ~meta in
       let open Yojson.Safe.Util in
       List.iter
         (fun field ->
            Alcotest.(check bool)
              (field ^ " uses the shared trust projection")
              true
              (snapshot |> member field = (summary |> member field)))
         [ "disposition"
         ; "disposition_reason"
         ; "operator_disposition"
         ; "operator_disposition_reason"
         ; "needs_attention"
         ; "attention_reason"
         ; "next_human_action"
         ])
;;

let test_unknown_completion_contract_result_stays_visible () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-unknown-contract" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "completion_contract_result", `String "future_state"
             ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "raw completion contract result remains on execution summary"
         "future_state"
         (snapshot |> member "execution" |> member "completion_contract_result"
          |> to_string);
       Alcotest.(check string)
         "unknown result is visible instead of collapsed to not observed"
         "unknown_completion_contract_result:future_state"
         (snapshot |> member "execution" |> member "completion_observation_summary"
         |> to_string))
;;

let test_completion_observation_rejects_drifted_label_before_parser () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-typed-contract-label" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String " Future_State "
             ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "raw drifted result remains visible"
         " Future_State "
         (snapshot |> member "execution" |> member "completion_contract_result"
          |> to_string);
       Alcotest.(check string)
         "does not normalize drifted label before the exact parser"
         "unknown_completion_contract_result: Future_State "
         (snapshot
          |> member "execution"
          |> member "completion_observation_summary"
          |> to_string))
;;

let test_unknown_completion_observation_label_is_explicit () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-legacy-satisfied-contract-label" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String "future_state_v2"
             ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "unknown observation label stays explicit"
         "unknown_completion_contract_result:future_state_v2"
         (snapshot
          |> member "execution"
          |> member "completion_observation_summary"
          |> to_string))
;;

let test_no_visible_output_no_work_receipt_does_not_mark_attention () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       init_runtime_default_for_tests ();
       let keeper_name = "runtime-trust-no-visible-output-no-work" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String "no_visible_output"
             ; "current_task_id", `Null
             ; "goal_ids", `List []
             ]);
       let snapshot = snapshot_with_running_keeper ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "display disposition"
         "Pass"
         (snapshot |> member "disposition" |> to_string);
       Alcotest.(check string)
         "display reason"
         "healthy"
         (snapshot |> member "disposition_reason" |> to_string);
       Alcotest.(check bool)
         "needs attention"
         false
         (snapshot |> member "needs_attention" |> to_bool);
       Alcotest.(check bool)
         "attention reason omitted"
         true
         (match snapshot |> member "attention_reason" with
          | `Null -> true
          | _ -> false))
;;

let test_no_visible_output_active_receipt_does_not_mark_attention () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       init_runtime_default_for_tests ();
       let keeper_name = "runtime-trust-no-visible-output-active-task" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String "no_visible_output"
             ; "current_task_id", `String "task-1844"
             ; "goal_ids", `List [ `String "goal-pm-flow" ]
             ]);
       let snapshot = snapshot_with_running_keeper ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "display disposition"
         "Pass"
         (snapshot |> member "disposition" |> to_string);
       Alcotest.(check string)
         "display reason"
         "healthy"
         (snapshot |> member "disposition_reason" |> to_string);
       Alcotest.(check bool)
         "needs attention"
         false
         (snapshot |> member "needs_attention" |> to_bool);
       Alcotest.(check bool)
         "attention reason omitted"
         true
         (match snapshot |> member "attention_reason" with
          | `Null -> true
          | _ -> false))
;;

let test_unknown_completion_observation_is_explicit () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-unknown-contract-label" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
             [ "ended_at", `String "2026-06-01T00:00:00Z"
             ; "operator_disposition", `String "pass"
             ; "operator_disposition_reason", `String "healthy"
             ; "terminal_reason_code", `String "success"
             ; "completion_contract_result", `String "future-state"
             ]);
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "raw result remains visible"
         "future-state"
         (snapshot |> member "execution" |> member "completion_contract_result" |> to_string);
       Alcotest.(check string)
         "unknown result uses explicit sentinel"
         "unknown_completion_contract_result:future-state"
         (snapshot
          |> member "execution"
          |> member "completion_observation_summary"
          |> to_string))
;;

(* The receipt writer puts a kind and its reason on every row together, so a
   row whose kind the parser does not know, or a kind with no reason, is
   damaged. The snapshot relays neither and shows its own verdict. A row
   written the way the writer writes it is relayed. *)
let test_a_damaged_receipt_disposition_relays_nothing () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-damaged-receipt-disposition" in
       let meta = make_meta keeper_name in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name
       in
       let append ~ended_at disposition_fields =
         Dated_jsonl.append
           receipt_store
           (`Assoc
               ([ "ended_at", `String ended_at
                ; "terminal_reason_code", `String "success"
                ; "completion_contract_result", `String "not_dispatched"
                ]
                @ disposition_fields))
       in
       let relayed () =
         let snapshot = snapshot_with_running_keeper ~config ~meta in
         let open Yojson.Safe.Util in
         snapshot |> member "operator_disposition", snapshot |> member "disposition_reason"
       in
       append
         ~ended_at:"2026-06-01T00:00:00Z"
         [ "operator_disposition", `String "blocked_runtime"
         ; "operator_disposition_reason", `String "runtime_blocked"
         ];
       let disposition, reason = relayed () in
       Alcotest.(check bool) "an unknown kind is not relayed" true (disposition = `Null);
       Alcotest.(check string)
         "the unreadable pair is not evidence of health"
         "invalid_receipt_disposition"
         (Yojson.Safe.Util.to_string reason);
       append
         ~ended_at:"2026-06-01T00:01:00Z"
         [ "operator_disposition", `String "effect_review_required" ];
       let disposition, _ = relayed () in
       Alcotest.(check bool)
         "a kind without its reason is not relayed"
         true
         (disposition = `Null);
       append
         ~ended_at:"2026-06-01T00:02:00Z"
         [ "operator_disposition", `String "effect_review_required"
         ; "operator_disposition_reason", `String "manual_review"
         ];
       let disposition, _ = relayed () in
       Alcotest.(check bool)
         "a reason the writer never writes is not relayed"
         true
         (disposition = `Null);
       append
         ~ended_at:"2026-06-01T00:03:00Z"
         [ "operator_disposition", `String "effect_review_required"
         ; "operator_disposition_reason", `String "provider_attempt_effect_fenced"
         ];
       let disposition, reason = relayed () in
       Alcotest.(check string)
         "a whole pair is relayed"
         "effect_review_required"
         (Yojson.Safe.Util.to_string disposition);
       Alcotest.(check string)
         "its reason is the display reason"
         "provider_attempt_effect_fenced"
         (Yojson.Safe.Util.to_string reason))
;;

let test_model_observability_uses_runtime_trust_selected_model () =
  let runtime_trust =
    `Assoc
      [ "active_model", `String "receipt-model"
      ; ( "execution"
        , `Assoc [ "provider_selected_model", `String "execution-model" ] )
      ]
  in
  let json =
    O.model_observability_json
      ~current_runtime_id:(Some "runtime-test")
      ~runtime_blocker_class:None
      ~runtime_trust
      (Ok None)
  in
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "runtime-trust model alone is not a scoped runtime observation"
    false
    (json |> member "recent_turn_observation" |> to_bool);
  Alcotest.(check string)
    "selected model falls through to model_observability"
    "receipt-model"
    (json |> member "selected_model" |> to_string);
  Alcotest.(check bool)
    "runtime contract does not verify weak selected-model hint"
    false
    (json |> member "runtime_contract" |> member "verified" |> to_bool);
  Alcotest.(check string)
    "runtime contract source records trust field"
    "runtime_trust.active_model"
    (json |> member "runtime_contract" |> member "source" |> to_string);
  Alcotest.(check bool)
    "runtime contract does not expose selected model as actual model"
    true
    (json |> member "runtime_contract" |> member "actual_model_id" = `Null)
;;

let test_model_observability_uses_runtime_trust_execution_selected_model () =
  let runtime_trust =
    `Assoc
      [ ( "execution"
        , `Assoc [ "provider_selected_model", `String "execution-model" ] )
      ]
  in
  let json =
    O.model_observability_json
      ~current_runtime_id:(Some "runtime-test")
      ~runtime_blocker_class:None
      ~runtime_trust
      (Ok None)
  in
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "runtime-trust execution model alone is not a scoped runtime observation"
    false
    (json |> member "recent_turn_observation" |> to_bool);
  Alcotest.(check string)
    "execution selected model falls through to model_observability"
    "execution-model"
    (json |> member "selected_model" |> to_string);
  Alcotest.(check bool)
    "runtime contract does not verify weak execution selected-model hint"
    false
    (json |> member "runtime_contract" |> member "verified" |> to_bool);
  Alcotest.(check string)
    "runtime contract source records execution trust field"
    "runtime_trust.execution.provider_selected_model"
    (json |> member "runtime_contract" |> member "source" |> to_string);
  Alcotest.(check bool)
    "runtime contract does not expose execution hint as actual model"
    true
    (json |> member "runtime_contract" |> member "actual_model_id" = `Null)
;;

let test_model_observability_missing_runtime_id_is_unscoped () =
  let sample : O.runtime_sample =
    { runtime_id = None; turn_id = Some 1; observed_at = None; attempts_observed = Some 1 }
  in
  let json =
    O.model_observability_json
      ~current_runtime_id:(Some "runtime-test")
      ~runtime_blocker_class:None
      ~runtime_trust:(`Assoc [])
      (Ok (Some sample))
  in
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "missing runtime_id is not current-runtime observation"
    false
    (json |> member "recent_turn_observation" |> to_bool);
  Alcotest.(check string)
    "runtime observation scope is explicit"
    "missing_runtime_id"
    (json |> member "runtime_observation_scope" |> to_string);
  Alcotest.(check bool)
    "missing runtime_id does not verify runtime contract"
    false
    (json |> member "runtime_contract" |> member "verified" |> to_bool)
;;

let test_model_observability_follows_recorded_turn () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) @@ fun () ->
  let root = Dated_jsonl.Store.root_of_base_path ~base_path:base_dir in
  let store = Dated_jsonl.open_store (Dated_jsonl.Store.keeper root ~keeper:"status-observation" Metrics) in
  let runtime_trust = `Assoc [ "selected_model", `String "receipt-model" ] in
  let status reading =
    O.model_observability_json
      ~current_runtime_id:(Some "runtime-test") ~runtime_blocker_class:None ~runtime_trust reading
  in
  let read () = status (O.latest_runtime_sample ~metrics_store:store) in
  let append turn_id runtime_id details attempts =
    Dated_jsonl.append store
      (`Assoc (Masc.Keeper_metrics_record.fields Turn @
        [ "ts", `String "2026-12-03T04:08:55Z"; "keeper_turn_id", `Int turn_id
        ; "runtime", `Assoc ["runtime_id", `String runtime_id;
            "attempt_details_available", `Bool details; "attempts", `List attempts] ]))
  in
  append 1 "runtime-test" true [`Assoc []];
  let before = read () in
  for _ = 1 to 28 do
    Dated_jsonl.append store (`Assoc (Masc.Keeper_metrics_record.fields Heartbeat))
  done;
  let json = read () in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "heartbeats preserve the recorded turn" true (before = json);
  Alcotest.(check int) "the turn behind the observation" 1 (json |> member "runtime_observation_turn_id" |> to_int);
  Alcotest.(check string) "time of the turn, not the heartbeat" "2026-12-03T04:08:55Z"
    (json |> member "runtime_observation_at" |> to_string);
  let count json = json |> member "attempt_summary" |> member "attempts_observed" in
  Alcotest.(check int) "one captured attempt" 1 (json |> count |> to_int);
  Alcotest.(check bool)
    "matched runtime row is a scoped runtime observation"
    true
    (json |> member "recent_turn_observation" |> to_bool);
  Alcotest.(check string)
    "runtime observation scope is matched"
    "matched"
    (json |> member "runtime_observation_scope" |> to_string);
  Alcotest.(check bool)
    "runtime contract scope is verified"
    true
    (json |> member "runtime_contract" |> member "verified" |> to_bool);
  Alcotest.(check bool)
    "weak selected-model hint is not promoted to actual model"
    true
    (json |> member "runtime_contract" |> member "actual_model_id" = `Null);
  append 2 "runtime-test" false [];
  Alcotest.(check bool) "uncaptured attempts are unknown" true (count (read ()) = `Null);
  append 3 "runtime-test" true [];
  Alcotest.(check int) "an observed empty attempt list is zero" 0 (count (read ()) |> to_int);
  append 4 "other-runtime" true [];
  Alcotest.(check string) "a newer runtime supersedes the previous sample" "mismatched_runtime_id"
    (read () |> member "runtime_observation_scope" |> to_string);
  let unavailable = status (Error (Dated_jsonl.Not_a_directory { path = base_dir })) in
  Alcotest.(check string) "read failure stays visible" "unreadable"
    (unavailable |> member "runtime_observation_scope" |> to_string)
;;

let test_pending_approval_overrides_previous_success_until_resolved () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let config = Masc.Workspace.default_config base_dir in
    let meta = make_meta "runtime-trust-pending-approval" in
    let store =
      Masc.Keeper_types_support.keeper_execution_receipt_store config meta.name
    in
    Dated_jsonl.append store
      (`Assoc
        [ "ended_at", `String "2026-06-01T00:00:00Z"
        ; "operator_disposition", `String "pass"
        ; "operator_disposition_reason", `String "healthy"
        ; "terminal_reason_code", `String "success"
        ]);
    let snapshot entries =
      K.For_testing.snapshot_json_inner_with_pending_reader
        ~read_pending:(fun ~base_path:_ -> Ok entries) ~config ~meta
    in
    let open Yojson.Safe.Util in
    let pending = snapshot
      [ `Assoc
          [ "keeper_name", `String meta.name
          ; "requested_at", `Float 1.0
          ; "id", `String "pending-approval"
          ] ]
    in
    Alcotest.(check string) "prior success receipt is actually loaded" "pass"
      (pending |> member "latest_receipt" |> member "operator_disposition" |> to_string);
    Alcotest.(check int) "pending request remains visible" 1
      (pending |> member "pending_approval_count" |> to_int);
    Alcotest.(check string) "previous success cannot hide pending approval" "Alert"
      (pending |> member "disposition" |> to_string);
    Alcotest.(check string) "current reason explains pending decision"
      "pending_operator_decision"
      (pending |> member "disposition_reason" |> to_string);
    Alcotest.(check string) "current action resolves approval" "resolve_approval"
      (pending |> member "next_human_action" |> to_string);
    let resolved = snapshot [] in
    Alcotest.(check string) "cleared queue restores receipt disposition" "Pass"
      (resolved |> member "disposition" |> to_string))
;;

let test_fleet_pending_uses_one_workspace_observation () =
  let module Queue = Masc.Keeper_approval_queue in
  let module Entry = Keeper_approval_queue_rules_types in
  let module Names = Set_util.StringMap in
  let module Read = Masc.Dashboard_projection_read in
  let module Status = Masc.Keeper_status_bridge in
  let meta = make_meta "pending-fleet" in
  let install base_path rows =
    let pending_map = List.fold_left (fun entries (id, sequence, requested_at) ->
      let input = `Assoc ["argument", `String id] in
      let entry : Entry.pending_approval =
        { id; keeper_name = meta.name; tool_name = "tool-" ^ id; input
        ; input_hash = Masc.Keeper_approval_request_fingerprint.request_fingerprint input
        ; sequence; requested_at; task_id = Some ("task-" ^ id); turn_id = None; goal_id = None
        ; origin = Keeper_approval_origin.unavailable; request_context = None; observation = None
        ; cable_handover = None
        ; continuation_channel = Keeper_continuation_channel.unrouted id; audit_base_path = base_path
        ; summary_status = Summary_not_requested; exact_attempt = Exact_unbound
        ; summary_attempt_disposition = Summary_attempt_ready }
      in Names.add id entry entries) Names.empty rows in
    let json = Masc.Keeper_approval_queue_codec.snapshot_to_yojson ~base_path ~next_sequence:5
        ~generation:1 ~pending_map ~delivery_map:Names.empty in
    write_file (Queue.For_testing.pending_store_path ~base_path) (Yojson.Safe.to_string json);
    match Queue.install_persistence ~base_path with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
  in
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let previous_context = Eio_context.snapshot_state () in
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state previous_context;
    Queue.For_testing.reset_runtime_state ();
    Fs_compat.remove_tree dir) (fun () ->
    let other = Filename.concat dir "other" in
    let config = { (Masc.Workspace.default_config dir) with base_path = dir } in
    let profiles = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path:dir in
    let readers () = K.fleet_readers ~keeper_names:[meta.name] ~profile_snapshot:profiles ~config in
    let open Yojson.Safe.Util in
    let count n = function
      | Status.Approval_queue_ready actual -> Alcotest.(check int) "workspace count" n actual
      | Approval_queue_unavailable _ -> Alcotest.fail "expected a readable queue" in
    install dir ["older", 1, 1.; "z-first", 2, 5.; "a-tied", 3, 5.];
    install other ["other-workspace", 1, 90.];
    let trust, attention = readers () in
    count 3 (attention ~keeper_name:meta.name);
    count 0 (attention ~keeper_name:"missing");
    let full = K.For_testing.snapshot_json_inner_with_pending_reader
        ~read_pending:Queue.list_pending_dashboard_json_for_workspace ~config ~meta in
    let detail = full |> member "pending_approvals" |> to_list |> List.hd in
    Alcotest.(check bool) "detail keeps the full input" true
      (detail |> member "input" = `Assoc ["argument", `String "z-first"]);
    Alcotest.(check bool) "detail keeps the preview" true (detail |> member "input_preview" <> `Null);
    let approval json = json |> member "approval" in
    let first = approval full |> member "pending_first" in
    Alcotest.(check bool) "first request retains every compact field" true
      (first = `Assoc ["id", `String "z-first"; "tool_name", `String "tool-z-first";
                       "task_id", `String "task-z-first"; "blocker_class", `Null]);
    let failed_read = Queue.For_testing.with_unavailable_workspace ~base_path:dir (fun () ->
      let same = trust ~words:true ~meta in
      Alcotest.(check bool) "trust uses the attention capture after a change" true
        (same.completeness = Read.Complete && approval same.json = approval full);
      let failed, unavailable = readers () in
      (match unavailable ~keeper_name:meta.name with
       | Status.Approval_queue_unavailable _ -> ()
       | Approval_queue_ready _ -> Alcotest.fail "new fleet missed the storage failure");
      failed) in
    let failed = failed_read ~words:true ~meta in
    (match failed.completeness with
     | Read.Partial _ -> () | Complete -> Alcotest.fail "failed read settled as complete");
    (* The store's error names a path of this computer. *)
    let names_the_store (read : Read.observation) =
      String_util.contains_substring (Yojson.Safe.to_string read.json) dir
      || (match read.completeness with
          | Read.Partial detail -> String_util.contains_substring detail dir
          | Read.Complete -> false)
    in
    let outside = failed_read ~words:false ~meta in
    Alcotest.(check bool) "the Keeper's reader learns which store failed" true
      (names_the_store failed);
    Alcotest.(check bool) "another reader learns that one did, without its path" true
      (approval outside.json |> member "state" = `String "unavailable"
       && not (names_the_store outside));
    Alcotest.(check bool) "failure retains null count and first" true
      (approval failed.json |> member "pending_count" = `Null &&
       approval failed.json |> member "pending_first" = `Null);
    let recovered, current_attention = readers () in
    count 3 (current_attention ~keeper_name:meta.name);
    Alcotest.(check bool) "a new fleet observes recovery" true
      ((recovered ~words:true ~meta).completeness = Read.Complete))
;;

let test_approval_queue_failure_remains_typed_unavailable () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let meta = make_meta "runtime-trust-approval-unavailable" in
       let receipt_store =
         Masc.Keeper_types_support.keeper_execution_receipt_store
           config
           meta.name
       in
       Dated_jsonl.append
         receipt_store
         (`Assoc
            [ "ended_at", `String "2026-06-01T00:00:00Z"
            ; "operator_disposition", `String "pass"
            ; "operator_disposition_reason", `String "healthy"
            ; "terminal_reason_code", `String "success"
            ]);
       let read_pending ~base_path =
         let error : Masc.Keeper_approval_queue_result.storage_error =
           {
             path =
               Filename.concat base_path
                 ".masc/keeper_approval_queue.json";
             reason = "injected queue read failure";
           }
         in
         Error error
       in
       let snapshot =
         K.For_testing.snapshot_json_inner_with_pending_reader
           ~read_pending ~config ~meta
       in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "queue state remains unavailable"
         "unavailable"
         (snapshot
          |> member "approval_queue_state"
          |> member "state"
          |> to_string);
       Alcotest.(check string)
         "queue state uses backend severity"
         "bad"
         (snapshot
          |> member "approval_queue_state"
          |> member "severity"
          |> to_string);
       Alcotest.(check bool)
         "pending count is not synthesized"
         true
         (snapshot |> member "pending_approval_count" = `Null);
       Alcotest.(check bool)
         "pending entries are not synthesized"
         true
         (snapshot |> member "pending_approvals" = `Null);
       Alcotest.(check string)
         "unavailable queue blocks healthy disposition"
         "Alert"
         (snapshot |> member "disposition" |> to_string);
       Alcotest.(check string)
         "unavailable queue keeps typed reason"
         "approval_queue_unavailable"
         (snapshot |> member "disposition_reason" |> to_string);
       Alcotest.(check bool)
         "unavailable queue overrides stale receipt disposition"
         true
         (snapshot |> member "operator_disposition" = `Null);
       Alcotest.(check bool)
         "unavailable queue relays no stale receipt reason"
         true
         (snapshot |> member "operator_disposition_reason" = `Null);
       Alcotest.(check bool)
         "unavailable queue needs attention"
         true
         (snapshot |> member "needs_attention" |> to_bool);
       Alcotest.(check string)
         "approval substate is unavailable"
         "unavailable"
         (snapshot |> member "approval" |> member "state" |> to_string);
       Alcotest.(check string)
         "causal event records queue unavailability"
         "approval_queue_unavailable"
         (snapshot
          |> member "latest_causal_event"
          |> member "kind"
          |> to_string))
;;

let test_trust_snapshot_overlays_toml_sandbox_and_network_without_receipt () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  init_runtime_default_for_tests ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       Masc_test_deps.with_workspace base_dir
       @@ fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let keeper_name = "runtime-trust-toml-overlay" in
       let toml_path =
         Config_dir_resolver.keeper_toml_path_for_base_path
           ~base_path:base_dir
           keeper_name
       in
       write_file toml_path
         {|[keeper]
instructions = "Trust snapshot TOML overlay"
sandbox_profile = "microvm"
microvm_backend = "microsandbox"
sandbox_image = "base"
network_mode = "none"
|};
       let meta = make_meta keeper_name in
       let summary = K.summary_json ~words:true ~config ~meta in
       let snapshot = detail_trust ~config ~meta in
       let open Yojson.Safe.Util in
       Alcotest.(check string) "summary execution.sandbox_summary uses TOML"
         "microvm / none"
         (summary |> member "execution" |> member "sandbox_summary" |> to_string);
       Alcotest.(check string) "snapshot execution.sandbox_summary uses TOML"
         "microvm / none"
         (snapshot |> member "execution" |> member "sandbox_summary" |> to_string);
       Alcotest.(check string) "snapshot runtime_contract.sandbox_profile uses TOML"
         "microvm"
         (snapshot |> member "runtime_contract" |> member "sandbox_profile" |> to_string);
       Alcotest.(check string) "snapshot runtime_contract.network_mode uses TOML"
         "none"
         (snapshot |> member "runtime_contract" |> member "network_mode" |> to_string))
;;

let () =
  Alcotest.run
    "keeper_runtime_trust_snapshot"
    [ ( "toml_overlay"
      , [ Alcotest.test_case
            "summary and snapshot overlay TOML sandbox and network without receipt"
            `Quick
            test_trust_snapshot_overlays_toml_sandbox_and_network_without_receipt
        ] )
    ; ( "status_runtime_provenance"
      , [ Alcotest.test_case "active blocker survives historical success" `Quick
            test_active_blocker_overrides_success_until_cleared
        ; Alcotest.test_case "effect review survives an absent decision row" `Quick
            test_effect_review_survives_a_missing_decision
        ; Alcotest.test_case "a receipt arriving during the pending read" `Quick
            (test_receipt_wins ~decision_turn:6 ~same_trace:true ~during_pending:true)
        ; Alcotest.test_case "same turn with an explicit effect review" `Quick
            (test_receipt_wins ~decision_turn:7 ~same_trace:true ~during_pending:false)
        ; Alcotest.test_case "a turn id reused across traces" `Quick
            (test_receipt_wins ~decision_turn:7 ~same_trace:false ~during_pending:false)
        ; Alcotest.test_case "new decision retains old receipt as history" `Quick
            (test_new_decision_wins ~during_pending:false)
        ; Alcotest.test_case "a decision arriving during the pending read" `Quick
            (test_new_decision_wins ~during_pending:true)
        ; Alcotest.test_case "a receipt without its terminal code" `Quick test_missing_review_code
        ; Alcotest.test_case "legacy rows use recorded time" `Quick test_older_legacy_decision
        ; Alcotest.test_case "side events do not close a turn" `Quick test_side_events_do_not_close_turns
        ; Alcotest.test_case "conflicting setup and effect evidence" `Quick test_conflicting_review
        ; Alcotest.test_case "retired receipt is a local issue" `Quick test_retired_receipt_is_local
        ; Alcotest.test_case "legacy review has one matching diagnostic" `Quick test_legacy_review_diagnostic
        ; Alcotest.test_case "legacy review meets matching receipt" `Quick
            (test_legacy_review ~same_code:true ~same_turn:true ~duplicate:`None)
        ; Alcotest.test_case "legacy review and another code" `Quick
            (test_legacy_review ~same_code:false ~same_turn:true ~duplicate:`None)
        ; Alcotest.test_case "legacy review and an earlier turn" `Quick
            (test_legacy_review ~same_code:true ~same_turn:false ~duplicate:`None)
        ; Alcotest.test_case "duplicate legacy action is ambiguous" `Quick
            (test_legacy_review ~same_code:true ~same_turn:true ~duplicate:`Repeat)
        ; Alcotest.test_case "no first-wins diagnostic on a receipt" `Quick
            (test_ambiguous_receipt_code ~first:"one" ~second:"two")
        ; Alcotest.test_case "no last-wins diagnostic on a receipt" `Quick
            (test_ambiguous_receipt_code ~first:"two" ~second:"one")
        ; Alcotest.test_case "a leading null cannot hide a duplicate review action" `Quick
            (test_legacy_review ~same_code:true ~same_turn:false ~duplicate:`Null_first)
        ; Alcotest.test_case "a trailing null cannot hide a duplicate review action" `Quick
            (test_legacy_review ~same_code:true ~same_turn:false ~duplicate:`Null_last)
        ; Alcotest.test_case "Decision store failure on Summary" `Quick
            (test_turn_store_failure ~source:`Decision ~surface:`Summary)
        ; Alcotest.test_case "Decision store failure on Full" `Quick
            (test_turn_store_failure ~source:`Decision ~surface:`Full)
        ; Alcotest.test_case "Decision store failure on Compact" `Quick
            (test_turn_store_failure ~source:`Decision ~surface:`Compact)
        ; Alcotest.test_case "Receipt store failure on Summary" `Quick
            (test_turn_store_failure ~source:`Receipt ~surface:`Summary)
        ; Alcotest.test_case "Receipt store failure on Full" `Quick
            (test_turn_store_failure ~source:`Receipt ~surface:`Full)
        ; Alcotest.test_case "Receipt store failure on Compact" `Quick
            (test_turn_store_failure ~source:`Receipt ~surface:`Compact)
        ; Alcotest.test_case "Both store failure on Summary" `Quick
            (test_turn_store_failure ~source:`Both ~surface:`Summary)
        ; Alcotest.test_case "Both store failure on Full" `Quick
            (test_turn_store_failure ~source:`Both ~surface:`Full)
        ; Alcotest.test_case "Both store failure on Compact" `Quick
            (test_turn_store_failure ~source:`Both ~surface:`Compact)
        ; Alcotest.test_case "a lenient receipt is history until verified" `Quick
            test_strict_receipt_history
        ; Alcotest.test_case "unreadable receipts block recovery on live" `Quick
            (test_recovery_needs_readable_evidence ~receipt:true ~crashed:false)
        ; Alcotest.test_case "unreadable receipts block recovery on crash" `Quick
            (test_recovery_needs_readable_evidence ~receipt:true ~crashed:true)
        ; Alcotest.test_case "unreadable decisions block recovery on live" `Quick
            (test_recovery_needs_readable_evidence ~receipt:false ~crashed:false)
        ; Alcotest.test_case "unreadable decisions block recovery on crash" `Quick
            (test_recovery_needs_readable_evidence ~receipt:false ~crashed:true)
        ; Alcotest.test_case "an unreadable decision blocks an all clear" `Quick
            (test_unconfirmed_roster ~has_review:false)
        ; Alcotest.test_case "a confirmed effect survives an unreadable decision" `Quick
            (test_unconfirmed_roster ~has_review:true)
        ; Alcotest.test_case "a blocker cannot invent a superseding code" `Quick
            (test_superseding_code ~duplicate_code:true)
        ; Alcotest.test_case "a repeated outcome cannot mask a unique code" `Quick
            (test_superseding_code ~duplicate_code:false)
        ; Alcotest.test_case "the words are for the Keeper's readers" `Quick
            test_the_words_are_for_the_keepers_readers
        ; Alcotest.test_case "operator projections keep a partial read" `Quick
            (test_partial_turn_attention ~cancelled:false)
        ; Alcotest.test_case "history cannot restore a rerun on a partial read" `Quick
            (test_partial_turn_attention ~cancelled:true)
        ; Alcotest.test_case "a damaged decision blocks recovery after a crash" `Quick
            (test_damaged_turn_intervention ~crashed:true)
        ; Alcotest.test_case "a damaged decision blocks an all-clear" `Quick
            (test_damaged_turn_intervention ~crashed:false)
        ; Alcotest.test_case "a failure count cannot override an effect" `Quick
            (test_review_attention ~streak:true ~unreadable:false)
        ; Alcotest.test_case "effect review in the roster" `Quick
            (test_review_attention ~unreadable:false)
        ; Alcotest.test_case "effect review despite a decision read failure" `Quick
            (test_review_attention ~unreadable:true)
        ; Alcotest.test_case "runtime ambiguity differs from absence" `Quick test_runtime_summary
        ; Alcotest.test_case "the receipt itself can report success" `Quick
            (test_receipt_severity ~outcomes:[`Ok] ~expected:"ok")
        ; Alcotest.test_case "the receipt itself can report failure" `Quick
            (test_receipt_severity ~outcomes:[`Error] ~expected:"bad")
        ; Alcotest.test_case "a repeated outcome cannot claim success" `Quick
            (test_receipt_severity ~outcomes:[`Ok; `Error] ~expected:"warn")
        ; Alcotest.test_case "a repeated outcome cannot claim failure" `Quick
            (test_receipt_severity ~outcomes:[`Error; `Ok] ~expected:"warn")
        ; Alcotest.test_case "invalid fields stay visible on a complete read" `Quick test_current_unreadable_turn
        ; Alcotest.test_case "the decision alone carries the review" `Quick test_decision_review_without_receipt
        ; Alcotest.test_case "clock precision on legacy rows" `Quick test_precision_of_legacy_clock
        ; Alcotest.test_case "older receipt stays in history" `Quick (test_prior_turn_is_history `Receipt)
        ; Alcotest.test_case "older decision stays in history" `Quick (test_prior_turn_is_history `Decision)
        ; Alcotest.test_case "duplicate turn stays in history" `Quick (test_prior_turn_is_history `Duplicate)
        ; Alcotest.test_case "older tool cannot label a live turn" `Quick (test_prior_turn_is_history `Tool)
        ; Alcotest.test_case "no decision from duplicate identity" `Quick test_ambiguous_receipt_turn
        ; Alcotest.test_case "a previous trace is history" `Quick test_old_trace_is_history
        ; Alcotest.test_case "ambiguous trace is not legacy" `Quick test_ambiguous_trace_does_not_replace_review
        ; Alcotest.test_case "tool fallback respects trace" `Quick test_tool_trace_fallback
        ; Alcotest.test_case "a replaced registry is not an absent registry" `Quick test_status_after_trace_change
        ; Alcotest.test_case "time fallback requires a unique clock" `Quick test_duplicate_clocks
        ; Alcotest.test_case "same registration can change trace" `Quick test_trace_change_in_place
        ; Alcotest.test_case "one runtime observation per fleet row" `Quick test_fleet_observes_once
        ; Alcotest.test_case "replacement during a row read" `Quick
            (test_replace_during_compact ~replace_again:false)
        ; Alcotest.test_case "replacement during both reads" `Quick
            (test_replace_during_compact ~replace_again:true)
        ; Alcotest.test_case "same-lane reads follow current actions" `Quick
            test_current_actions_in_same_lane
        ; Alcotest.test_case "detail registration lifetime" `Quick (test_registration_authority ~compact:false)
        ; Alcotest.test_case "compact registration lifetime" `Quick (test_registration_authority ~compact:true)
        ; Alcotest.test_case "detail isolates traces" `Quick (test_trust_follows_the_trace ~compact:false)
        ; Alcotest.test_case "a compact row isolates traces" `Quick (test_trust_follows_the_trace ~compact:true)
        ; Alcotest.test_case "turn events require unambiguous writer fields" `Quick
            test_decision_event_requires_writer_evidence
        ; Alcotest.test_case "current decision events" `Quick test_current_decision_events
        ; Alcotest.test_case "composite rejects malformed claims" `Quick test_composite_refuses_malformed
        ; Alcotest.test_case "quiet lifecycle needs no recovery" `Quick test_normal_wait
        ; Alcotest.test_case "recover only a confirmed crash" `Quick test_recovery_evidence
        ; Alcotest.test_case "verified transient retry" `Quick test_retry_action
        ; Alcotest.test_case "configuration errors need an inspection" `Quick test_setup_probe
        ; Alcotest.test_case "recovery respects human blockers" `Quick test_recovery_blocker
        ; Alcotest.test_case "observe the age of pending work" `Quick test_pending_age
        ; Alcotest.test_case "composite follows the stop request" `Quick test_composite_stop
        ; Alcotest.test_case "composite accepts matching turn" `Quick (test_composite_identity ~current:true)
        ; Alcotest.test_case "composite ignores delayed receipt" `Quick (test_composite_identity ~current:false)
        ; Alcotest.test_case "composite rejects retired trace" `Quick test_composite_retired
        ; Alcotest.test_case "failure order follows turn starts and reassertion" `Quick test_failure_order
        ; Alcotest.test_case "old finish cannot restore a failure" `Quick test_failure_order_at_finish
        ; Alcotest.test_case "effect review follows an earlier streak" `Quick test_effect_after_failure_streak
        ; Alcotest.test_case "all current setup decisions retain a blocker" `Quick test_receipt_setup_attention
        ; Alcotest.test_case "new decision invalidates warm detail" `Quick
            (test_decision_moves_the_next_read ~compact:false)
        ; Alcotest.test_case "a new decision moves the fleet row" `Quick
            (test_decision_moves_the_next_read ~compact:true)
        ; Alcotest.test_case "same disposition changes the diagnostic" `Quick
            test_receipt_body_moves_a_warm_read
        ; Alcotest.test_case "a decision alone follows an older streak" `Quick
            (test_decision_after_report ~failure:(Turn_consecutive_failures 1))
        ; Alcotest.test_case "a decision alone follows an earlier setup failure" `Quick
            (test_decision_after_report ~failure:(Turn_configuration_error
               { code = "setup"; field = None; detail = "fixture" }))
        ; Alcotest.test_case "setup receipt conflicts with the decision after an earlier report" `Quick
            test_decision_conflicts_with_setup_after_failure
        ; Alcotest.test_case "one observation for detail and runtime" `Quick test_detail_keeps_one_observation
        ; Alcotest.test_case "a later receipt preserves independent heartbeat failure" `Quick test_receipt_keeps_heartbeat
        ; Alcotest.test_case "rest cannot clear a provider failure" `Quick
            test_rested_turn_preserves_a_provider_failure
        ; Alcotest.test_case "rest does not acknowledge an earlier effect" `Quick
            (test_rested_turn_preserves_effect_review ~failure_code:"terminal_effect_failed"
               ~receipt_code:"api_error_rate_limited")
        ; Alcotest.test_case "retry receipt retains effect review" `Quick
            (test_rested_turn_preserves_effect_review ~failure_code:"opaque" ~receipt_code:"quota")
        ; Alcotest.test_case "a turn acknowledges the older failure" `Quick test_current_receipt_supersedes_prior_report
        ; Alcotest.test_case "receipt identity after turn completion" `Quick test_composite_after_finish
        ; Alcotest.test_case "composite reads the live intervention" `Quick test_composite_live_intervention
        ; Alcotest.test_case "composite rejects corrupted turn IDs" `Quick test_composite_invalid_turn
        ; Alcotest.test_case "composite requires effect inspection" `Quick test_composite_effect
        ; Alcotest.test_case "action on equal timestamps" `Quick test_terminal_event_wins_equal_times
        ; Alcotest.test_case "same-second approval requests" `Quick test_parallel_approval_events
        ; Alcotest.test_case "approvals with impossible clocks stay visible" `Quick
            test_impossible_approval_clocks_stay_visible
        ; Alcotest.test_case "turns with impossible clocks stay visible" `Quick
            test_impossible_turn_clocks_stay_visible
        ; Alcotest.test_case "dated rows come before observations" `Quick
            test_dated_rows_come_before_observations
        ; Alcotest.test_case "direct turn completion and fractional tool times" `Quick test_tool_then_receipt
        ; Alcotest.test_case "turn boundary at equal timestamps" `Quick (test_calls_tie_across_turns 0.)
        ; Alcotest.test_case "turn boundary at equal subsecond timestamps" `Quick (test_calls_tie_across_turns 0.125)
        ; Alcotest.test_case "same-second tool calls" `Quick test_tools_in_one_second
        ; Alcotest.test_case "command receipts in detailed status and public trust"
            `Quick test_command_results_in_trust
        ; Alcotest.test_case "use only Keeper ids for timeline calls" `Quick test_only_keeper_turn_ids
        ; Alcotest.test_case "an out of range timestamp affects one Keeper" `Quick test_tool_time_isolation
        ; Alcotest.test_case "projector failure leaves the index alone" `Quick test_projector_does_not_rebuild
        ; Alcotest.test_case "one ledger observation per fleet" `Quick test_tool_projection_capture
        ; Alcotest.test_case "tool calls stay within the observed workspace" `Quick test_tool_projection_workspace
        ; Alcotest.test_case "unavailable tool-call index" `Quick test_tool_projection_index_error
        ; Alcotest.test_case "a quiet Keeper outside the shared tail" `Quick test_latest_outside_global_tail
        ; Alcotest.test_case "historical candidate evidence survives trust and compact projections"
            `Quick test_historical_runtime_observation_projections
        ; Alcotest.test_case "trust follows structured blocker state" `Quick
            test_trust_blocker_uses_structured_state
        ; Alcotest.test_case "trust relays only a shown receipt's operator disposition"
            `Quick
            test_trust_relays_only_a_shown_receipt_operator_disposition
        ; Alcotest.test_case "a damaged receipt disposition relays nothing" `Quick
            test_a_damaged_receipt_disposition_relays_nothing
        ] )
    ; ( "decision_log_read_drops"
      , [ Alcotest.test_case
            "malformed decision rows increment drop metrics"
            `Quick
            test_snapshot_counts_malformed_decision_rows
        ; Alcotest.test_case
            "unterminated tail is not a data-integrity drop"
            `Quick
            test_snapshot_counts_unterminated_tail_separately
        ] )
    ; ( "receipt_runtime_model"
      , [ Alcotest.test_case
            "receipt runtime model feeds trust snapshot when decision is absent"
            `Quick
            test_snapshot_uses_receipt_runtime_model_when_decision_absent
        ; Alcotest.test_case
            "status model observability reuses runtime-trust selected model"
            `Quick
            test_model_observability_uses_runtime_trust_selected_model
        ; Alcotest.test_case
            "not-dispatched observation remains non-blocking"
            `Quick
            test_observation_not_dispatched_receipt_remains_non_blocking
        ; Alcotest.test_case
            "summary and snapshot share one trust projection"
            `Quick
            test_summary_and_snapshot_share_trust_projection
        ; Alcotest.test_case
            "unknown completion-contract result remains visible"
            `Quick
            test_unknown_completion_contract_result_stays_visible
        ; Alcotest.test_case
            "a process that does not write the record reads it every time"
            `Quick
            test_a_process_that_does_not_write_the_record_reads_it_every_time
        ; Alcotest.test_case
            "no-visible-output no-work receipt does not mark attention"
            `Quick
            test_no_visible_output_no_work_receipt_does_not_mark_attention
        ; Alcotest.test_case
            "no-visible-output active receipt does not mark attention"
            `Quick
            test_no_visible_output_active_receipt_does_not_mark_attention
        ; Alcotest.test_case
            "completion-observation labels reject drift before typed parser"
            `Quick
            test_completion_observation_rejects_drifted_label_before_parser
        ; Alcotest.test_case
            "unknown completion-observation label is explicit"
            `Quick
            test_unknown_completion_observation_label_is_explicit
        ; Alcotest.test_case
            "unknown completion-contract label uses explicit sentinel"
            `Quick
            test_unknown_completion_observation_is_explicit
        ; Alcotest.test_case
            "status model observability reuses runtime-trust execution selected model"
            `Quick
            test_model_observability_uses_runtime_trust_execution_selected_model
        ; Alcotest.test_case
            "status model observability treats missing runtime_id as unscoped"
            `Quick
            test_model_observability_missing_runtime_id_is_unscoped
        ; Alcotest.test_case
            "status keeps the last recorded runtime observation across heartbeats"
            `Quick
            test_model_observability_follows_recorded_turn
        ] )
    ; ( "approval_queue_projection"
      , [ Alcotest.test_case
            "pending approval overrides success until resolved"
            `Quick
            test_pending_approval_overrides_previous_success_until_resolved
        ; Alcotest.test_case "fleet trust and attention share scoped pending state" `Quick
            test_fleet_pending_uses_one_workspace_observation
        ; Alcotest.test_case
            "queue failure remains typed unavailable"
            `Quick
            test_approval_queue_failure_remains_typed_unavailable
        ] )
    ]
;;
