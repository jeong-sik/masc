(** The global lifecycle kill-switches actually
    suppress their turns, resolved through the single SSOT
    [Keeper_lifecycle_gate_env.enabled].

    Before this, [key_to_env] had no reactive/proactive/autonomous
    [.enabled] mapping and each site gated only on the per-keeper meta flag;
    an operator's global "off" intent was silently dropped. These tests drive
    the real registry flag (via a boot override — the same precedence a
    runtime.toml value takes) and pin:

    1. MASC_KEEPER_AUTONOMOUS_ENABLED=false suppresses the scheduled-autonomous
       turn even though (Masc.Keeper_activation_mode.spontaneous meta.activation_mode) is true.
    2. MASC_KEEPER_REACTIVE_ENABLED=false suppresses a reactive (mention) turn
       (Skip Reactive_disabled).
    3. MASC_KEEPER_AUTONOMOUS_ENABLED=false blocks autonomous activation
       readiness even though (Masc.Keeper_activation_mode.restore_owner meta.activation_mode) is true.
    4. With no override (default all-true) the same keeper runs / is ready —
       so the gate is the cause of the suppression. *)

open Alcotest
module WO = Masc.Keeper_world_observation
module Readiness = Masc.Keeper_activation_readiness
module Admission = Masc.Keeper_lifecycle_admission
module State_machine = Keeper_state_machine
module Shutdown_types = Masc.Keeper_shutdown_types

let contains haystack needle =
  let hl = String.length haystack
  and nl = String.length needle in
  let rec at i = i + nl <= hl && (String.sub haystack i nl = needle || at (i + 1)) in
  nl = 0 || at 0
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
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "keeper_gate_runtime_" ".toml" in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc runtime_toml);
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e
;;

let make_meta name =
  let json =
    `Assoc
      [ ("name", `String name)
      ; ("trace_id", `String ("trace-gate-" ^ name))
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("make_meta failed: " ^ err)
;;

(* Warm keeper whose scheduled-automation cooldown has elapsed, with both
   per-keeper flags on, so it WOULD open a scheduled-autonomous turn / be
   autonomously ready. Isolates the global gate as the cause of suppression. *)
let ready_meta () =
  let meta = make_meta "gate" in
  let now = Time_compat.now () in
  { meta with
    activation_mode = Masc.Keeper_activation_mode.Autonomous
  ; runtime =
      { meta.runtime with
        proactive_rt =
          { meta.runtime.proactive_rt with
            last_ts = now -. 120.0
          }
      }
  }
;;

let base_obs : WO.world_observation =
  { pending_messages = []
  ; pending_board_events = []
  ; idle_seconds = 0
  ; active_goals = Ok []
  ; unclaimed_task_count = 0
  ; claimable_tasks = []
  ; failed_task_count = 0
  ; scheduled_automation = WO.empty_scheduled_automation_observation
  ; approval_authority =
      { revision = 1; state = WO.Approval_authority_complete; pending = [] }
  ; backlog_revision = Some 1
  ; running_keeper_fiber_count = 1
  ; connected_surfaces = []
  ; connected_surface_failures = []
  ; own_recent_board_posts = []
  ; fleet_messages = []
  ; own_recent_actions = Ok []
  }
;;

let schedule_attention_obs =
  { base_obs with
    scheduled_automation =
      { WO.empty_scheduled_automation_observation with
        active_count = 1
      ; due_ready_count = 1
      }
  }
;;

let mention_obs =
  { base_obs with
    pending_messages =
      [ { Masc.Keeper_world_observation_message_scope.message_id = "mention-1"
        ; writer = Outside_text_laws.Unknown_writer; sent_by = None
        ; speaker = "peer"
        ; content = "ping"
        ; kind = Mention; skipped_before = 0
        }
      ]
  }

(* Drive a real registry flag through a boot override, cleaned up afterwards. *)
let without_overrides f =
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.declare_file_owned
    [ Env_config.KeeperReactive.enabled_env; Env_config.KeeperBootstrap.enabled_env ];
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f
;;

let with_flag name value f =
  without_overrides @@ fun () ->
  Config_boot_overrides.set name value;
  f ()
;;

let test_startup_observes_late_toml_override () =
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" (fun () ->
    check bool "startup sees resolved TOML off" false (Env_config.KeeperBootstrap.enabled ()));
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "true" (fun () ->
    check bool "startup sees resolved TOML on" true (Env_config.KeeperBootstrap.enabled ()))

let decide ~meta obs =
  WO.keeper_cycle_decision
    ~meta
    obs
;;

let skip_reasons d =
  match d.WO.verdict with
  | WO.Skip { reasons = first, rest } -> first :: rest
  | WO.Run _ -> []
;;

(* Control: defaults on → scheduled turn runs. *)
let test_default_proactive_runs () =
  without_overrides @@ fun () ->
  let d = decide ~meta:(ready_meta ()) schedule_attention_obs in
  check bool "default: scheduled automation attention runs" true d.should_run

let test_requested_schedules_preserve_activation_modes () =
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" @@ fun () ->
  List.iter (fun mode ->
    let meta = { (ready_meta ()) with activation_mode = mode } in
    check bool "no spontaneous turn" false (decide ~meta base_obs).should_run;
    check bool "due schedule still runs" true (decide ~meta schedule_attention_obs).should_run;
    check bool "pause still blocks due schedule" false
      (decide ~meta:{ meta with paused = true } schedule_attention_obs).should_run;
    let queued = WO.keeper_cycle_decision ~meta
      ~event_queue_triggers:[WO.Scheduled_automation_stimulus] base_obs in
    check bool "queued schedule still runs" true queued.should_run)
    [Masc.Keeper_activation_mode.Manual; On_demand; Autonomous]
;;

let test_approved_task_rides_the_next_eligible_turn () =
  without_overrides @@ fun () ->
  let meta = { (ready_meta ()) with activation_mode = Masc.Keeper_activation_mode.On_demand } in
  let approval : Keeper_event_queue.task_outcome =
    { to_task_id = "task-approved"; to_verification_id = "vrf-approved";
      to_producer = meta.name; to_authority = Masc_domain.System_llm_agent { agent_run_id = "judge" } }
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.task_outcome_post_id approval; urgency = Low;
      arrived_at = 1.; payload = Task_outcome approval }
  in
  let event =
    match WO.pending_board_event_of_stimulus ~base_path:(Filename.get_temp_dir_name ()) ~meta stimulus with
    | Ok (Some event) -> event
    | Ok None | Error _ -> fail "approval did not reach intake"
  in
  let with_approval obs = { obs with WO.pending_board_events = [event] } in
  let decision wake obs = WO.keeper_cycle_decision ~wake ~meta (with_approval obs) in
  check bool "a late wake hint does not start a turn for an approval" false
    (decision WO.Attention_wake base_obs).should_run;
  check bool "an empty periodic cycle leaves the on-demand keeper idle" false
    (WO.keeper_cycle_decision ~wake:WO.Periodic_tick ~meta base_obs).should_run;
  let due = decision WO.Periodic_tick base_obs in
  check bool "a due boundary serves the queued approval on the scheduled channel" true
    (due.should_run && due.channel = WO.Scheduled_autonomous);
  (match due.verdict with
   | WO.Run { reasons = first, rest } ->
     check bool "the queued approval is visible on that turn" true
       (List.mem WO.Task_outcome_pending (first :: rest))
   | WO.Skip _ -> fail "a due periodic boundary skipped a waiting approval");
  let mention = decision WO.Attention_wake mention_obs in
  check bool "a mention can open the turn that carries the approval" true
    (mention.should_run && mention.channel = WO.Reactive)
;;

(* A patchbay cable chose its event's wake, and the queued row's urgency
   records it. A [now] or [at_tick] row is reactive input. A [carry] row opens
   no turn of its own: a due periodic boundary serves it, and so does a turn
   another input opens. *)
let test_patchbay_event_opens_a_turn_by_its_cable_wake () =
  let on_demand =
    { (ready_meta ()) with activation_mode = Masc.Keeper_activation_mode.On_demand }
  in
  let row ~meta urgency =
    let event : Keeper_event_queue.patchbay_event =
      { pe_event_id = "ev-1"
      ; pe_sentence = "Task task-1 was submitted for verification by ana."
      ; pe_operator_summary = None
      ; pe_outcome = None
      ; pe_receiver_admitted = false
      ; pe_cue = None
      }
    in
    let stimulus : Keeper_event_queue.stimulus =
      { post_id = Keeper_event_queue.patchbay_event_post_id event; urgency;
        arrived_at = 1.; payload = Patchbay_event event }
    in
    match WO.pending_board_event_of_stimulus ~base_path:(Filename.get_temp_dir_name ()) ~meta stimulus with
    | Ok (Some event) -> event
    | Ok None | Error _ -> fail "the patchbay event did not reach intake"
  in
  let decision ?(obs = base_obs) ~meta wake urgency =
    WO.keeper_cycle_decision ~wake ~meta
      { obs with WO.pending_board_events = [ row ~meta urgency ] }
  in
  let names_the_event (d : WO.keeper_cycle_decision) =
    match d.verdict with
    | WO.Run { reasons = first, rest } -> List.mem WO.Work_event_pending (first :: rest)
    | WO.Skip _ -> false
  in
  (without_overrides @@ fun () ->
   let meta = on_demand in
   List.iter
     (fun (label, urgency) ->
        let woken = decision ~meta WO.Attention_wake urgency in
        check bool (label ^ " row opens a reactive turn") true
          (woken.should_run && woken.channel = WO.Reactive);
        check bool (label ^ " row is that turn's reason") true (names_the_event woken))
     [ "a now", Keeper_event_queue.Immediate; "an at_tick", Keeper_event_queue.Normal ];
   check bool "a wake hint does not start a turn for a carry row" false
     (decision ~meta WO.Attention_wake Keeper_event_queue.Low).should_run;
   let due = decision ~meta WO.Periodic_tick Keeper_event_queue.Low in
   check bool "a due boundary serves the carry row on the scheduled channel" true
     (due.should_run && due.channel = WO.Scheduled_autonomous);
   check bool "the carry row is named on that turn" true (names_the_event due);
   let mention = decision ~obs:mention_obs ~meta WO.Attention_wake Keeper_event_queue.Low in
   check bool "a mention opens the turn that carries the row" true
     (mention.should_run && mention.channel = WO.Reactive);
   check bool "the carry row is named beside the mention" true (names_the_event mention));
  with_flag "MASC_KEEPER_REACTIVE_ENABLED" "false" @@ fun () ->
  let held = decision ~meta:on_demand WO.Attention_wake Keeper_event_queue.Immediate in
  check bool "with reactions off a now row opens no turn" false held.should_run;
  check bool "the skip names the switch" true
    (List.exists (( = ) WO.Reactive_disabled) (skip_reasons held));
  let periodic =
    decision ~meta:(ready_meta ()) WO.Periodic_tick Keeper_event_queue.Immediate
  in
  check bool "a spontaneous Keeper's periodic turn runs with the row pending" true
    (periodic.should_run && periodic.channel = WO.Scheduled_autonomous)
;;

let test_periodic_reactions_surface_due_work () =
  without_overrides @@ fun () ->
  let meta = ready_meta () in
  let observation = { mention_obs with failed_task_count = 1 } in
  let reasons ~meta ~wake observation =
    let decision = WO.keeper_cycle_decision ~meta ~wake observation in
    check bool "the mention still owns the reactive channel" true (decision.channel = WO.Reactive);
    match decision.verdict with
    | WO.Run { reasons = first, rest } -> first :: rest
    | WO.Skip _ -> fail "the mention did not open a turn"
  in
  let backlog = WO.Task_backlog { unclaimed = 0; failed = 1 } in
  let due = reasons ~meta ~wake:WO.Periodic_tick observation in
  check bool "a reaction serving the boundary carries both duties" true
    (List.mem WO.Mention_pending due && List.mem backlog due);
  check bool "an early mention has no periodic work duty" false
    (List.mem backlog (reasons ~meta ~wake:WO.Attention_wake observation));
  let on_demand = { meta with activation_mode = Masc.Keeper_activation_mode.On_demand } in
  check bool "an on-demand owner has no spontaneous backlog duty" false
    (List.mem backlog (reasons ~meta:on_demand ~wake:WO.Periodic_tick observation));
  let scheduled = { observation with scheduled_automation = schedule_attention_obs.scheduled_automation } in
  check bool "a requested due schedule also reaches the reactive prompt" true
    (List.mem WO.Scheduled_automation_due (reasons ~meta ~wake:WO.Attention_wake scheduled))
;;

(* Exercise the real gate readers, queue partition, approvals, cycle
   selection, ordered reasons and turn counter on the same observation. *)
let test_cycle_matrix () =
  without_overrides @@ fun () ->
  let module Pulse = Masc.Keeper_turn_pulse in
  let meta = ready_meta () in
  let approval : Keeper_event_queue.task_outcome =
    { to_task_id = "carry"; to_verification_id = "approval"; to_producer = meta.name;
      to_authority = Masc_domain.System_llm_agent {agent_run_id = "judge"} } in
  let row : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.task_outcome_post_id approval; urgency = Low;
      arrived_at = 1.; payload = Task_outcome approval } in
  let event = WO.pending_board_event_of_stimulus ~base_path:(Filename.get_temp_dir_name ())
      ~meta row |> Result.get_ok |> Option.get in
  let examined = ref 0 in
  let include_if yes reason = if yes then [reason] else [] in
  let backlog = WO.Task_backlog {unclaimed=0; failed=1} in
  let run wake idx =
    incr examined;
    let bit n = idx land (1 lsl n) <> 0 in
    let paused = bit 0 and reaction = bit 1 and proactive = bit 2 and mention = bit 3 in
    let queued = bit 4 and observed = bit 5 and approval = bit 6 in
    Config_boot_overrides.set Env_config.KeeperReactive.enabled_env (string_of_bool reaction);
    Config_boot_overrides.set Env_config.KeeperBootstrap.enabled_env (string_of_bool proactive);
    let obs = { base_obs with
      pending_messages = (if mention then mention_obs.pending_messages else []);
      pending_board_events = include_if approval event;
      failed_task_count = 1;
      scheduled_automation = (if observed then schedule_attention_obs else base_obs).scheduled_automation } in
    let event_queue_triggers = include_if queued WO.Scheduled_automation_stimulus in
    let decision = WO.keeper_cycle_decision ~wake ~meta:{meta with paused} ~event_queue_triggers obs in
    let periodic, deferred, name = match wake with
      | WO.Periodic_tick -> true, false, "periodic"
      | Attention_wake -> false, false, "attention"
      | Deferred_runtime_lane {periodic_due} -> periodic_due, true,
          (if periodic_due then "deferred and periodic" else "deferred") in
    let due = queued || observed in
    let duties = include_if due WO.Scheduled_automation_due @ include_if approval WO.Task_outcome_pending in
    let stop (channel : WO.keeper_cycle_channel) reason = channel, WO.Skip {reasons = reason, []}, None in
    let channel, verdict, cause =
      if paused then stop (if mention then Reactive else Scheduled_autonomous) Keeper_paused
      else if mention && reaction then
        WO.Reactive, WO.Run {reasons = Mention_pending,
          include_if (periodic && proactive) backlog @ duties @
          include_if deferred WO.Deferred_runtime_lane_pending}, Some Pulse.Reacted
      else if due || deferred || (periodic && (proactive || approval)) then
        let first, tail = if deferred
          then WO.Deferred_runtime_lane_pending, [WO.Scheduled_autonomous_turn]
          else WO.Scheduled_autonomous_turn, [] in
        WO.Scheduled_autonomous, WO.Run {reasons = first, tail @ (backlog :: duties)},
        Some (if due then Pulse.Scheduled else Pulse.Own)
      else if mention then stop Reactive Reactive_disabled
      else stop Scheduled_autonomous
          (if proactive then No_periodic_or_scheduled_stimulus else Scheduled_autonomous_disabled) in
    let age_expected = not paused && not (mention && reaction) in
    if decision.channel <> channel || decision.verdict <> verdict ||
       decision.should_run <> Option.is_some cause || Pulse.cause_of_decision decision <> cause ||
       Option.is_some decision.since_last_scheduled_autonomous <> age_expected then
      failf "%s case %d expected %s [%s], observed %s [%s]" name idx
        (WO.channel_to_string channel) (String.concat "," (WO.verdict_reasons_to_strings verdict))
        (WO.channel_to_string decision.channel)
        (String.concat "," (WO.verdict_reasons_to_strings decision.verdict))
  in
  List.iter (fun wake -> for i = 0 to 127 do run wake i done)
    [WO.Periodic_tick; Attention_wake; Deferred_runtime_lane {periodic_due=false};
     Deferred_runtime_lane {periodic_due=true}];
  check int "all clock, gate and work combinations" 512 !examined
;;

(* A message and a due schedule are read from their own stores, whatever the
   batch holds. On a person's Runtime they start no cycle
   ([Keeper_person_wake]). With an empty batch the cycle would pass for the
   Keeper's own cadence, and what somebody else wrote would spend the owner's
   subscription. *)
let test_a_message_starts_no_cycle_on_a_persons_runtime () =
  without_overrides @@ fun () ->
  let autonomous = ready_meta () in
  let on_demand =
    { autonomous with activation_mode = Masc.Keeper_activation_mode.On_demand }
  in
  let line kind =
    { base_obs with
      pending_messages =
        List.map
          (fun (message : Masc.Keeper_world_observation_message_scope.pending_message) ->
             { message with kind })
          mention_obs.pending_messages
    }
  in
  let asked =
    [ "a mention", line Mention
    ; "a direct line", line Scope
    ; "a due schedule", schedule_attention_obs
    ]
  in
  (* The channel of the cycle each input gets when the lane wakes for it, and
     when its periodic boundary falls due. *)
  let cycles ~meta =
    List.map
      (fun (input, observation) ->
         let channel wake =
           let decision = WO.keeper_cycle_decision ~wake ~meta observation in
           if decision.should_run
           then Some (WO.channel_to_string decision.channel)
           else None
         in
         input, (channel WO.Attention_wake, channel WO.Periodic_tick))
      asked
  in
  let each answer = List.map (fun (input, _) -> input, answer) asked in
  let outcome = list (pair string (pair (option string) (option string))) in
  let turn = Some (WO.channel_to_string WO.Reactive) in
  let own = Some (WO.channel_to_string WO.Scheduled_autonomous) in
  check outcome "an operator's on-demand Keeper takes each up, waking or due"
    [ "a mention", (turn, turn); "a direct line", (turn, turn); "a due schedule", (own, own) ]
    (cycles ~meta:on_demand);
  Masc_test_rbac_fixture.with_fixture_eio (fun people ->
    Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
      ~keeper_id:"reviewer" ~engine_name:autonomous.name;
    check outcome "a person's on-demand Keeper runs for none of them" (each (None, None))
      (cycles ~meta:on_demand);
    check outcome "an autonomous one runs at its own cadence alone" (each (None, own))
      (cycles ~meta:autonomous))
;;

let test_global_proactive_off_suppresses () =
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" @@ fun () ->
  let meta = ready_meta () in
  check bool "precondition: per-keeper proactive still enabled" true
    (Masc.Keeper_activation_mode.spontaneous meta.activation_mode);
  let d = decide ~meta base_obs in
  check bool "global proactive off suppresses the turn" false d.should_run;
  check bool "suppressed on scheduled-autonomous channel" true
    (match d.channel with WO.Scheduled_autonomous -> true | WO.Reactive -> false);
  check bool "skip reason scheduled_autonomous_disabled" true
    (List.exists (( = ) WO.Scheduled_autonomous_disabled) (skip_reasons d));
  let diagnostic =
    Masc.Keeper_status_runtime.keeper_diagnostic_json ~meta
      ~lifecycle:
        (Some
           { Masc.Keeper_registry.Lifecycle_reading.phase = Keeper_state_machine.Running
           ; failure = Masc.Keeper_registry.No_failure_observed
           })
      ~history_items:[] ~now_ts:(Time_compat.now ())
  in
  let open Yojson.Safe.Util in
  check string "the status gives the same reason" "disabled"
    (member "quiet_reason" diagnostic |> to_string);
  check bool "a running keeper is not offered a restart for it" false
    (member "recoverable" diagnostic |> to_bool)

(* Control: defaults on → mention runs a reactive turn. *)
let test_default_reactive_runs () =
  without_overrides @@ fun () ->
  let d = decide ~meta:(ready_meta ()) mention_obs in
  check bool "default: mention runs" true d.should_run;
  check bool "on reactive channel" true
    (match d.channel with WO.Reactive -> true | WO.Scheduled_autonomous -> false)

let test_global_reactive_off_does_not_suppress_typed_mention () =
  with_flag "MASC_KEEPER_REACTIVE_ENABLED" "false" @@ fun () ->
  let d = decide ~meta:(ready_meta ()) mention_obs in
  check bool "typed mention remains runnable" true d.should_run;
  check (list string) "typed mention has no skip reasons" []
    (match d.verdict with
     | WO.Skip _ -> WO.verdict_reasons_to_strings d.verdict
     | WO.Run _ -> [])

(* Review-flagged: a pending reactive trigger must not, on its own, starve
   the scheduled-autonomous decision when the reactive gate is off -- a
   persistent trigger (e.g. a stuck mention) would otherwise permanently
   block proactive turns even though MASC_KEEPER_AUTONOMOUS_ENABLED=true and
   the keeper is due for scheduled work. *)
let test_global_reactive_off_does_not_starve_scheduled_autonomous () =
  with_flag "MASC_KEEPER_REACTIVE_ENABLED" "false" @@ fun () ->
  let obs = { schedule_attention_obs with pending_messages = mention_obs.pending_messages } in
  let d = decide ~meta:(ready_meta ()) obs in
  check bool "scheduled-autonomous still runs despite the suppressed reactive trigger"
    true d.should_run;
  check bool "runs on the scheduled-autonomous channel, not reactive" true
    (match d.channel with WO.Scheduled_autonomous -> true | WO.Reactive -> false)

(* Autonomous gate flows through the same SSOT resolver in activation
   readiness. *)
let test_default_autonomous_ready () =
  without_overrides @@ fun () ->
  let r = Readiness.of_meta (ready_meta ()) in
  check bool "default: autonomous activation ready" true
    r.autonomous_activation.ok

let test_global_autonomous_off_blocks_readiness () =
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" @@ fun () ->
  let meta = ready_meta () in
  check bool "precondition: per-keeper autoboot still enabled" true
    (Masc.Keeper_activation_mode.restore_owner meta.activation_mode);
  let r = Readiness.of_meta meta in
  check bool "global autonomous off blocks activation" false
    r.autonomous_activation.ok;
  check bool "blocker is typed autoboot_disabled" true
    (match r.autonomous_activation.blocker with
     | Some Readiness.Autoboot_disabled -> true
     | Some (Readiness.Lifecycle_denied _ | Readiness.Proactive_disabled) | None ->
       false);
  (* Review-flagged: the hint must not tell the operator to set
     autoboot_enabled=true when the per-keeper flag is already true and the
     *global* kill-switch is the actual cause -- that would send them
     editing the wrong knob. *)
  check bool "hint names the global env var, not the already-true meta flag"
    true
    (match r.autonomous_activation.hint with
     | Some hint -> contains hint "MASC_KEEPER_AUTONOMOUS_ENABLED"
     | None -> false)

let owner_runtime ~phase ~live_fiber =
  Readiness.Owner_registered
    { phase; live_fiber; lane_exited = false }
;;

let test_owner_execution_requires_live_fiber () =
  without_overrides @@ fun () ->
  check bool "policy permission without a registered owner is recoverable" true
    (match
       Readiness.classify_owner_execution
         ~shutdown_operation_id:None
         ~runtime:Readiness.Owner_unregistered
         (Ok (ready_meta ()))
     with
     | Readiness.Recoverable -> true
     | Readiness.Executable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false);
  check bool "registered but non-running owner remains recoverable" true
    (match
       Readiness.classify_owner_execution
         ~shutdown_operation_id:None
         ~runtime:(owner_runtime ~phase:State_machine.Offline ~live_fiber:false)
         (Ok (ready_meta ()))
     with
     | Readiness.Recoverable -> true
     | Readiness.Executable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false);
  check bool "only an observed live fiber is executable" true
    (match
       Readiness.classify_owner_execution
         ~shutdown_operation_id:None
         ~runtime:(owner_runtime ~phase:State_machine.Running ~live_fiber:true)
         (Ok (ready_meta ()))
     with
     | Readiness.Executable -> true
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false)
;;

let test_durable_demand_does_not_require_proactive () =
  without_overrides @@ fun () ->
  let ready = ready_meta () in
  let proactive_disabled =
    { ready with activation_mode = Masc.Keeper_activation_mode.On_demand }
  in
  check bool "on-demand owner remains executable" true
    (match Readiness.classify_owner_execution
       ~shutdown_operation_id:None
       ~runtime:(owner_runtime ~phase:State_machine.Running ~live_fiber:true)
       (Ok proactive_disabled) with
     | Readiness.Executable -> true | _ -> false);
  check bool "persisted reactive demand can wake the live owner" true
    (match
       Readiness.classify_durable_demand_execution
         ~shutdown_operation_id:None
         ~runtime:(owner_runtime ~phase:State_machine.Running ~live_fiber:true)
         (Ok proactive_disabled)
     with
     | Readiness.Executable -> true
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false);
  check bool "persisted demand can recover an absent owner" true
    (match
       Readiness.classify_durable_demand_execution
         ~shutdown_operation_id:None
         ~runtime:Readiness.Owner_unregistered
         (Ok proactive_disabled)
     with
     | Readiness.Recoverable -> true
     | Readiness.Executable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false);
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" @@ fun () ->
  check bool "requested work recovers despite spontaneous global switch" true
    (match Readiness.classify_durable_demand_execution
       ~shutdown_operation_id:None ~runtime:Readiness.Owner_unregistered
       (Ok proactive_disabled) with
     | Readiness.Recoverable -> true | _ -> false)
;;

let test_durable_demand_bypasses_autoboot_only_for_live_running_owner () =
  without_overrides @@ fun () ->
  let autoboot_disabled = { (ready_meta ()) with activation_mode = Masc.Keeper_activation_mode.Manual } in
  let classify ?(shutdown_operation_id = None) runtime =
    Readiness.classify_durable_demand_execution
      ~shutdown_operation_id
      ~runtime
      (Ok autoboot_disabled)
  in
  check bool "live running owner accepts persisted demand" true
    (match
       classify (owner_runtime ~phase:State_machine.Running ~live_fiber:true)
     with
     | Readiness.Executable -> true
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false);
  check bool "explicit request can recover an absent manual owner" true
    (match classify Readiness.Owner_unregistered with Readiness.Recoverable -> true | _ -> false);
  check bool "explicit request can recover a dead manual owner" true
    (match classify (owner_runtime ~phase:State_machine.Running ~live_fiber:false) with
     | Readiness.Recoverable -> true | _ -> false);
  check bool "terminal owner remains ineligible" true
    (match classify (owner_runtime ~phase:State_machine.Stopped ~live_fiber:true) with
     | Readiness.Paused_dead _ -> true | _ -> false);
  let operation_id = Shutdown_types.Operation_id.generate () in
  check bool "shutdown fence still dominates the live-owner exception" true
    (match
       classify
         ~shutdown_operation_id:(Some operation_id)
         (owner_runtime ~phase:State_machine.Running ~live_fiber:true)
     with
     | Readiness.Shutdown_fenced actual ->
       Shutdown_types.Operation_id.equal operation_id actual
     | Readiness.Executable
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Unknown _ -> false);
  with_flag "MASC_KEEPER_AUTONOMOUS_ENABLED" "false" @@ fun () ->
  check bool "global initiative switch does not block explicit work" true
    (match classify (owner_runtime ~phase:State_machine.Running ~live_fiber:true) with
     | Readiness.Executable -> true | _ -> false)
;;

let test_owner_execution_shutdown_fence_blocks_boot () =
  without_overrides @@ fun () ->
  let operation_id = Shutdown_types.Operation_id.generate () in
  check bool "shutdown fence is a closed activation blocker" true
    (match
       Readiness.classify_owner_execution
         ~shutdown_operation_id:(Some operation_id)
         ~runtime:Readiness.Owner_unregistered
         (Ok (ready_meta ()))
     with
     | Readiness.Shutdown_fenced actual ->
       Shutdown_types.Operation_id.equal operation_id actual
     | Readiness.Executable
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Unknown _ -> false)

let test_owner_execution_unknown_fails_closed () =
  check bool "unreadable owner truth cannot authorize activation" true
    (match
       Readiness.classify_owner_execution
         ~shutdown_operation_id:None
         ~runtime:Readiness.Owner_unregistered
         (Error "meta unavailable")
     with
     | Readiness.Unknown "meta unavailable" -> true
     | Readiness.Executable
     | Readiness.Recoverable
     | Readiness.Retained_disabled _
     | Readiness.Paused_dead _
     | Readiness.Shutdown_fenced _
     | Readiness.Unknown _ -> false)

let operator_pause =
  Keeper_latched_reason.Operator_paused
    { operator_actor = Keeper_latched_reason.operator_actor_keeper_down }
;;

let lifecycle_state ~paused ~latched_reason =
  Admission.state ~paused ~latched_reason
;;

let test_active_admission () =
  let state = lifecycle_state ~paused:false ~latched_reason:None in
  check bool "state is active" true
    (match state with
     | Admission.Active -> true
     | Admission.Paused _ -> false);
  check bool "autonomous admitted" true
    (match Admission.admit_autonomous state with
     | Admission.Autonomous_admitted -> true
     | Admission.Autonomous_denied _ -> false)
;;

let test_classified_pause_admission () =
  let state =
    lifecycle_state ~paused:true ~latched_reason:(Some operator_pause)
  in
  check bool "state is a classified pause" true
    (match state with
     | Admission.Paused (Admission.Classified reason) ->
       Keeper_latched_reason.equal reason operator_pause
     | Admission.Active | Admission.Paused Admission.Unclassified -> false);
  check bool "autonomous execution is denied" true
    (match Admission.admit_autonomous state with
     | Admission.Autonomous_denied
         (Admission.Autonomous_paused (Admission.Classified reason)) ->
       Keeper_latched_reason.equal reason operator_pause
     | Admission.Autonomous_admitted
     | Admission.Autonomous_denied
         (Admission.Autonomous_paused Admission.Unclassified) -> false)
;;

let test_unclassified_pause_fails_closed () =
  let state = lifecycle_state ~paused:true ~latched_reason:None in
  check bool "missing latch remains paused" true
    (match state with
     | Admission.Paused Admission.Unclassified -> true
     | Admission.Active | Admission.Paused (Admission.Classified _) -> false);
  check bool "unclassified pause blocks autonomous execution" true
    (match Admission.admit_autonomous state with
     | Admission.Autonomous_denied
         (Admission.Autonomous_paused Admission.Unclassified) -> true
     | Admission.Autonomous_admitted
     | Admission.Autonomous_denied
         (Admission.Autonomous_paused (Admission.Classified _)) -> false)
;;



let () = init_runtime_default_for_tests ()

let () =
  run "keeper_lifecycle_global_gate"
    [ ( "proactive"
      , [ test_case "requested schedules preserve modes" `Quick test_requested_schedules_preserve_activation_modes
        ; test_case "default runs" `Quick test_default_proactive_runs
        ; test_case "global off suppresses" `Quick
            test_global_proactive_off_suppresses
        ] )
    ; ( "reactive"
      , [ test_case "a task approval rides an eligible turn" `Quick test_approved_task_rides_the_next_eligible_turn
        ; test_case "a patchbay event opens a turn by its cable's wake" `Quick
            test_patchbay_event_opens_a_turn_by_its_cable_wake
        ; test_case "a message starts no cycle on a person's Runtime" `Quick
            test_a_message_starts_no_cycle_on_a_persons_runtime
        ; test_case "turn admission and duties across all cycle inputs" `Quick test_cycle_matrix
        ; test_case "periodic reactions surface due work" `Quick test_periodic_reactions_surface_due_work
        ; test_case "default runs" `Quick test_default_reactive_runs
        ; test_case "global off does not suppress typed mention" `Quick
            test_global_reactive_off_does_not_suppress_typed_mention
        ; test_case "global off does not starve scheduled-autonomous" `Quick
            test_global_reactive_off_does_not_starve_scheduled_autonomous
        ] )
    ; ( "autonomous"
      , [ test_case "startup sees late override" `Quick test_startup_observes_late_toml_override
        ; test_case "default ready" `Quick test_default_autonomous_ready
        ; test_case "global off blocks readiness" `Quick
            test_global_autonomous_off_blocks_readiness
        ; test_case "execution requires live fiber" `Quick
            test_owner_execution_requires_live_fiber
        ; test_case "durable demand bypasses proactive policy" `Quick
            test_durable_demand_does_not_require_proactive
        ; test_case "durable demand bypasses autoboot only for live owner" `Quick
            test_durable_demand_bypasses_autoboot_only_for_live_running_owner
        ; test_case "shutdown fence blocks boot" `Quick
            test_owner_execution_shutdown_fence_blocks_boot
        ; test_case "unknown owner truth fails closed" `Quick
            test_owner_execution_unknown_fails_closed
        ] )
    ; ( "typed lifecycle admission"
      , [ test_case "active" `Quick test_active_admission
        ; test_case "classified pause" `Quick test_classified_pause_admission
        ; test_case "unclassified pause fails closed" `Quick
            test_unclassified_pause_fails_closed

        ] )
    ]
;;
