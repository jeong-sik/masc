open Alcotest
open Masc
open Test_keeper_connector_attention_batch_fixture

module Q = Keeper_event_queue
module A = Keeper_external_attention

let test_scheduled_work_without_delivery_shares_the_ready_batch () =
  with_ctx "all-ready-batch" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let board =
      List.init 5 (fun index ->
        board_attention_stimulus
          ~label:(Printf.sprintf "board-%d" (index + 1))
          ~arrived_at:(Float.of_int (index + 10)))
    in
    let schedules =
      List.init 3 (fun index ->
        scheduled_wake_stimulus
          ~occurrence:(index + 1)
          ~arrived_at:(Float.of_int (index + 1)))
    in
    let bootstrap : Q.stimulus =
      { post_id = "bootstrap-batch"
      ; urgency = Q.Low
      ; arrived_at = 30.0
      ; payload = Q.Bootstrap
      }
    in
    let sources = schedules @ board @ [ bootstrap ] in
    List.iter (enqueue_exn ~base_path keeper_name) sources;
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "ready schedules and general sources share one turn" 9
      (Keeper_heartbeat_source_batch.count intake.source_batch);
    check
      (list string)
      "every exact scheduled occurrence and general source is admitted"
      (List.map (fun (source : Q.stimulus) -> source.post_id) sources)
      (List.map (fun (source : Q.stimulus) -> source.post_id) (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
    check int "every scheduled request and Board event reaches the turn" 8
      (List.length intake.pending_board_events);
    check int "intake alone never ACKs actionable sources" 9
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
       |> Result.map Q.length
       |> Result.value ~default:(-1)))
;;

let test_scheduled_batches_preserve_result_delivery () =
  with_ctx "schedule-delivery-batches" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let require = function Ok value -> value | Error detail -> fail detail in
    let route thread_id = Keeper_continuation_channel.slack ~sender_team_id:None
      ~team_id:(Some "schedule-team") ~channel_id:"same-slack-channel"
      ~thread_ts:(Some thread_id) ~user_id:"schedule-user" |> require in
    let a = route "schedule-origin-a" and b = route "schedule-origin-b" in
    let scheduled id arrived_at result_delivery : Q.stimulus =
      { post_id = id; urgency = Q.Immediate; arrived_at
      ; payload = Q.Schedule_due
          { occurrence_id = id; schedule_instance_id = "instance-" ^ id
          ; schedule_id = "schedule-" ^ id; due_at = arrived_at
          ; payload_digest = "digest-" ^ id; title = None
          ; message = "independent request " ^ id; result_delivery } } in
    let first = scheduled "no-delivery-1" 1. None in
    let a1 = scheduled "origin-a-1" 2. (Some a) in
    let b1 = scheduled "origin-b-1" 3. (Some b) in
    let a2 = scheduled "origin-a-2" 4. (Some a) in
    let last = scheduled "no-delivery-2" 5. None in
    let board = board_attention_stimulus ~label:"board-between-schedules" ~arrived_at:6. in
    List.iter (enqueue_exn ~base_path keeper_name) [first; a1; b1; a2; last; board];
    let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let ids batch = Batch.stimuli batch |> List.map (fun (s : Q.stimulus) -> s.post_id) in
    let complete batch = List.iter (fun selection ->
      Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:100. ~selection |> require |> ignore)
      (Batch.selections batch) in
    let general = (intake ()).source_batch in
    check (list string) "unrouted one-shots and Board work share a completed turn"
      [first.post_id; last.post_id; board.post_id] (ids general);
    check bool "general batch has no captured reply route" true
      (Option.is_none (Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
        (Batch.for_turn ~channel:Keeper_world_observation.Reactive general |> Batch.wake)));
    complete general;
    let routed_a = (intake ()).source_batch in
    check (list string) "distinct requests to the same exact reply route share a turn"
      [a1.post_id; a2.post_id] (ids routed_a);
    let channel = Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
      (Batch.for_turn ~channel:Keeper_world_observation.Reactive routed_a |> Batch.wake) in
    check bool "the origin reply route survives batching" true
      (Option.exists (Keeper_continuation_channel.same_route a) channel);
    (* A checkpoint retains both original requests; it cannot certify their
       completion just because the model reached a tool boundary. *)
    Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
      ~base_path ~keeper_name (Batch.selections routed_a) |> require;
    check int "a checkpoint leaves every uncompleted routed request pending" 3
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
       |> require |> Q.length);
    let routed_b = (intake ()).source_batch in
    check (list string) "the other origin is not blocked by a retained batch"
      [b1.post_id] (ids routed_b);
    check bool "another thread in the same Slack channel keeps its own route" true
      (Option.exists (Keeper_continuation_channel.same_route b)
        (Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
          (Batch.for_turn ~channel:Keeper_world_observation.Reactive routed_b |> Batch.wake)));
    complete routed_b;
    let resumed_a = (intake ()).source_batch in
    check (list string) "the original requests resume together"
      [a1.post_id; a2.post_id] (ids resumed_a);
    complete resumed_a;
    check int "successful batches drain every exact occurrence" 0
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
       |> require |> Q.length))
;;

let of_fork_store = function
  | Ok value -> value
  | Error error -> fail (Keeper_fork_store.describe error)
;;

(* A supervisor that computes nothing: the test moves each fork itself. *)
let idle_fork_hooks : Keeper_fork_runner.hooks =
  { now = Unix.gettimeofday
  ; io = { run = (fun f -> f ()) }
  ; active_owner = (fun ~keeper:_ -> None)
  ; capture = (fun _ -> fail "unexpected capture")
  ; panel = (fun ~owner:_ ~same_station:_ _ -> fail "unexpected question")
  ; prepare = (fun ~owner:_ _ -> fail "no running forks expected")
  ; deliver = (fun _ ~receipt:_ -> fail "manual delivery only")
  ; observe = (fun _ -> None)
  ; error = (fun ~keeper:_ detail -> fail detail)
  }
;;

(* A fork that [turn] started, with its draft written and handed over: the row
   that tells its Keeper. *)
let finished_fork store ~keeper ~trace ~turn call channel =
  let module Store = Keeper_fork_store in
  let turn = Ids.Turn_ref.to_string turn in
  let request : Keeper_fork.input =
    { keeper; trace; parent = turn; task = None; basis = None; persona = "private persona"
    ; route = "lane"; subject = "review"; context = "private context"
    ; source =
        Thought
          { turn; call; resource = None
          ; channel = Option.map Keeper_continuation_channel.to_yojson channel
          }
    }
  in
  ignore (of_fork_store (Store.submit store ~now:1. request));
  let row = of_fork_store (Store.claim store ~keeper ~trace ~now:2.) |> Option.get in
  let drafted =
    of_fork_store
      (Store.change store ~now:3. row
         (Propose { text = call; runtime = "writer"; input_tokens = None; output_tokens = None }))
  in
  let receipt = Option.get (Store.receipt drafted) in
  match Keeper_fork_join.stimulus drafted ~receipt with
  | Error detail -> fail detail
  | Ok stimulus ->
    ignore (of_fork_store (Store.change store ~now:4. drafted (Acknowledge receipt)));
    stimulus
;;

let test_fork_delivery_protects_one_source () =
  let module Batch = Keeper_heartbeat_source_batch in
  let module Store = Keeper_fork_store in
  let require = function Ok value -> value | Error detail -> fail detail in
  let route thread_id = Keeper_continuation_channel.dashboard ~thread_id |> require in
  List.iter (fun board_first ->
    with_ctx ~mode:Keeper_activation_mode.On_demand "fork-returns" (fun ~base_path ~keeper_name ~meta ~ctx ->
      let directory = Common.masc_dir_from_base_path ~base_path in
      let store = of_fork_store (Store.open_store ~directory) in
      let keeper = keeper_name and trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let start prepare =
        Keeper_fork_workspace.start ~sw:ctx.sw ~base_path ~prepare idle_fork_hooks in
      let loser () = fail "second start reached destructive recovery" in
      check bool "failed preparation releases reservation" true
        (Result.is_error (start (fun () -> Error "startup failed")));
      ignore (require (start (fun () ->
        check bool "reserved before recovery" true (Result.is_error (start loser));
        Ok store)));
      check bool "one supervisor per workspace" true (Result.is_error (start loser));
      let turn = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:3 in
      let fork = finished_fork store ~keeper ~trace ~turn in
      let personal = fork "additional" None in
      let carried =
        let event : Q.patchbay_event =
          { pe_event_id = "webhook:" ^ String.make 64 'd'; pe_sentence = "queued for the next tick"
          ; pe_operator_summary=None; pe_outcome=None; pe_receiver_admitted=false; pe_cue=None } in
        Q.{post_id=patchbay_event_post_id event; urgency=Low; arrived_at=5.;
           payload=Patchbay_event event} in
      (match Keeper_registry_event_queue.enqueue_stimulus_once_durable_result
               ~base_path keeper_name personal with
       | Stimulus_enqueued -> () | _ -> fail "additional completion not accepted");
      let take ?(active = meta) ?(wake = Keeper_world_observation.Periodic_tick) expected =
        let batch =
          (Keeper_heartbeat_stimulus_intake.intake_for_wake
             ~wake ~ctx ~meta_after_triage:active).source_batch in
        check (list string) "the other input stays queued" [expected.Q.post_id]
          (List.map (fun (s:Q.stimulus) -> s.post_id) (Batch.stimuli batch));
        List.iter (fun selection ->
          Keeper_registry_event_queue.terminalize_pending_turn_completed_result
            ~base_path keeper_name ~applied_at:(Unix.gettimeofday ()) ~selection |> require |> ignore)
          (Batch.selections batch) in
      let flag = Env_config.KeeperReactive.enabled_env in
      Config_boot_overrides.reset_for_tests ();
      Config_boot_overrides.declare_file_owned [flag];
      Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
        Config_boot_overrides.set flag "false";
        let status expected =
          check bool "the queue reflects actual turn authority" true
            (Patchbay_group_rosters.keeper_status ~base_path keeper = expected) in
        let entry = Keeper_registry.get ~base_path keeper |> Option.get in
        Keeper_wake_flag.set entry.fiber_wakeup false;
        status Patchbay_engine.Member_idle;
        Keeper_wake_flag.set entry.fiber_wakeup true;
        status Patchbay_engine.Member_idle;
        Keeper_wake_flag.set entry.fiber_wakeup false;
        enqueue_exn ~base_path keeper_name carried;
        check (list string) "a fresh queue offers the fork before carry"
          [personal.post_id; carried.post_id]
          (Keeper_registry_event_queue.intake_selections_result ~base_path keeper |> require
           |> List.map (fun (s:Keeper_event_queue_state.pending_selection) -> s.source.post_id));
        status Patchbay_engine.Member_idle;
        take carried;
        status Patchbay_engine.Member_idle;
        let schedule = { (scheduled_wake_stimulus ~occurrence:1 ~arrived_at:6.)
                         with urgency=Q.Normal } in
        enqueue_exn ~base_path keeper_name schedule;
        status Patchbay_engine.Member_busy;
        take ~wake:Attention_wake
          ~active:{meta with activation_mode = Keeper_activation_mode.Autonomous} schedule;
        Config_boot_overrides.set flag "true";
        status Patchbay_engine.Member_busy;
        take personal);
      let a = route "first" and b = route "second" in
      let a1 = fork "a1" (Some a) and b1 = fork "b1" (Some b) in
      let a2 = fork "a2" (Some a) and private_result = fork "personal" None in
      let board = { (board_attention_stimulus ~label:"interleaved" ~arrived_at:2.) with urgency=Q.Normal } in
      let unavailable =
        let c = Option.get (Q.fork_completion a1) in
        let other = {c with fk_id = String.make 64 'b'} in
        {a1 with post_id = Q.fork_completion_post_id other; payload = Fork_completed other} in
      let eligible current =
        Keeper_fork_workspace.may_wake ~base_path ~keeper ~enabled:true ~trace:current in
      check bool "unmatched reference is retained but cannot make a group busy" false
        (eligible trace unavailable);
      check bool "another lifetime cannot take the completion" false
        (eligible "recreated" a1);
      check bool "current receipt can wake the member" true (eligible trace a1);
      let sources = if board_first then [board; a1; b1; a2; private_result]
        else [a1; board; b1; a2; private_result] in
      List.iter (fun source ->
        match Q.fork_completion source with
        | None -> enqueue_exn ~base_path keeper_name source
        | Some _ ->
          match Keeper_registry_event_queue.enqueue_stimulus_once_durable_result
                  ~base_path keeper_name source with
          | Stimulus_enqueued -> ()
          | _ -> fail "expected fresh fork completion") (unavailable :: sources);
      List.iter (fun (expected : Q.stimulus) ->
        let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
            ~ctx ~meta_after_triage:meta in
        let batch = intake.source_batch in
        check (list string) "one readable source in this turn" [expected.post_id]
          (Batch.stimuli batch |> List.map (fun (s : Q.stimulus) -> s.post_id));
        let actual = Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
          (Batch.for_turn ~channel:Keeper_world_observation.Reactive batch |> Batch.wake) in
        let original = match Q.continuation_channel_of_payload expected.payload with
          | Some c when Keeper_continuation_channel.is_routable c -> Some c
          | Some _ | None -> None in
        check bool "only the addressed thread" true
          (Option.equal Keeper_continuation_channel.same_route original actual);
        if Option.is_some (Q.fork_completion expected) then (
          let resolutions = Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
              ~base_path ~keeper_name
              ~turn_input:(Batch.for_turn ~channel:Keeper_world_observation.Reactive batch)
              ~peek:(fun () -> fail "a fork cannot take another turn's approval")
            |> Result.map_error Keeper_hitl_resolution_batch.join_error_to_string |> require in
          check bool "no approval attached" true (Keeper_hitl_resolution_batch.resolutions resolutions = []);
          match intake.pending_board_events with
          | [ { preview = Some pocket
              ; event_kind = Keeper_world_observation.Fork_completed { made_in; completion = _ }
              ; _
              } ] ->
            check bool "the turn that started the fork" true
              (List.equal (Option.equal Ids.Turn_ref.equal) [ Some turn ] made_in);
            check bool "no private input" false (contains ~needle:"private" pocket);
            check bool "one result" true (contains ~needle:"historical" pocket);
            let open Yojson.Safe.Util in
            let previous = Yojson.Safe.from_string pocket |> member "previous_proposal" in
            if expected.post_id = a2.post_id then (
              let prior = Option.get (Q.fork_completion a1) in
              check string "the consumed proposal is available in its original thread"
                prior.fk_id (previous |> member "fork_id" |> to_string);
              check bool "a missing live basis keeps only an explicit history link"
                true (member "result" previous = `Null && member "basis" previous = `String "historical"))
            else if expected.post_id = b1.post_id || expected.post_id = a1.post_id then
              check bool "no previous proposal from a different route" true (previous = `Null)
          | _ -> fail "expected one pocket");
        List.iter (fun selection ->
          Keeper_registry_event_queue.terminalize_pending_turn_completed_result
            ~base_path keeper_name ~applied_at:(Unix.gettimeofday ()) ~selection |> require |> ignore)
          (Batch.selections batch)) sources;
      check int "unavailable evidence stays pending" 1
        (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name |> require |> Q.length)))
    [false;true]
;;

(* The turn that started a fork wrote what the fork answers, after it read its
   conversation. When a clear has ended that conversation, a read of the draft
   names its writers again, and a read of the fork's state alone names nobody. *)
let test_a_draft_names_the_writers_its_turn_had_read () =
  let require = function Ok value -> value | Error detail -> fail detail in
  with_ctx "fork-draft" (fun ~base_path ~keeper_name ~meta ~ctx ->
    start_owner ~ctx ~base_path ~meta ~operation_runner:None;
    let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let turn number = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:number in
    let store =
      of_fork_store
        (Keeper_fork_store.open_store ~directory:(Common.masc_dir_from_base_path ~base_path))
    in
    ignore
      (require
         (Keeper_fork_workspace.start ~sw:ctx.sw ~base_path ~prepare:(fun () -> Ok store)
            idle_fork_hooks));
    let place = Keeper_session_record.place ~base_path ~keeper_name in
    let guest = Outside_text_laws.Discord_account "300000000000000003" in
    Masc_test_deps.start_session_record place;
    require (Keeper_session_record.enter place [ guest ]);
    let told = finished_fork store ~keeper:keeper_name ~trace ~turn:(turn 3) "draft" None in
    let fork_id = (Option.get (Q.fork_completion told)).fk_id in
    Masc_test_deps.clear_session_record place ~next_turn:(turn 4) ~chat_end:0;
    let read label ~include_proposal ~names_the_guest =
      let result =
        Keeper_fork_tool.handle ~config:ctx.config ~meta ~source_context:None
          ~continuation_channel:None ~tool_use_id:None ~turn_ref:(Some (turn 4)) ~trace_id:None
          ~name:"keeper_fork_status"
          ~args:
            (`Assoc [ "fork_id", `String fork_id; "include_proposal", `Bool include_proposal ])
      in
      check bool (label ^ " was read") true (result.disposition = Tool_result.Completed ());
      match Keeper_session_record.record place with
      | Outside_text_laws.Recorded writers ->
        check bool (label ^ " names the guest") names_the_guest (List.mem guest writers)
      | Outside_text_laws.Unrecorded -> fail "the record did not read"
    in
    read "the fork's state" ~include_proposal:false ~names_the_guest:false;
    read "its draft" ~include_proposal:true ~names_the_guest:true)
;;

let test_panel_claim_survives_ordinary_redelivery () =
  with_ctx "panel-redelivery" (fun ~base_path ~keeper_name ~meta ~ctx:_ ->
    let module R = Keeper_registry_event_queue in
    let module Store = Keeper_fork_store in
    let directory = Common.masc_dir_from_base_path ~base_path in
    let store = Store.open_store ~directory |> Result.get_ok in
    let panel event : Q.stimulus =
      {post_id="webhook:" ^ event; urgency=Immediate; arrived_at=1.;
       payload=Patchbay_event {pe_event_id=event; pe_sentence="one invitation"; pe_operator_summary=None; pe_cue=None;
                              pe_receiver_admitted=false; pe_outcome=None}} in
    let event = "webhook:" ^ String.make 64 'a' in
    let source = panel event and regular = panel ("webhook:" ^ String.make 64 'b') in
    let claim () =
      let request : Keeper_fork.input =
        {keeper=keeper_name; trace=Keeper_id.Trace_id.to_string meta.runtime.trace_id; parent="one";
         task=None; basis=None; persona="host"; route="lane"; subject="guest"; context="prompt";
         source=Panel {installation="station"; output="panel"; event; channel_id="fm";
                       thread="topic"; ask="ask"; revision="revision"}} in
      Store.submit store ~now:2. request |> Result.map Option.some |> Result.map_error Store.describe in
    let deliver claim = R.enqueue_or_claim_once_durable_result
        ~base_path ~not_before:0. keeper_name ~claim in
    (match deliver claim source with
     | Claimed (Store.Created _) -> () | _ -> fail "no durable ownership");
    let ordinary = R.enqueue_stimulus_once_durable_result ~base_path keeper_name in
    check bool "retry with route disabled and no supervisor" true
      (ordinary source = Stimulus_already_present);
    check bool "ordinary path won second event" true (ordinary regular = Stimulus_enqueued);
    let must_not_run () = fail "existing event was claimed twice" in
    List.iter (fun s ->
      check bool "no route change on replay" true
        (deliver must_not_run s = Ordinary Stimulus_already_present)) [source;regular];
    Unix.rename (Filename.concat directory "keeper-forks.sqlite3")
      (Filename.concat directory "keeper-forks.retired");
    let damaged = Filename.concat directory "keeper-forks.sqlite3" in
    Unix.close (Unix.openfile damaged [O_CREAT; O_EXCL; O_WRONLY] 0o600);
    check bool "unrelated non-webhook still delivers" true
      (ordinary (panel "goal:one") = Stimulus_enqueued);
    match ordinary source with
    | Stimulus_storage_error _ -> ()
    | _ -> fail "unreadable ownership must not create another panel turn")
;;

let test_unrouted_schedule_does_not_take_a_connector_reply_route () =
  List.iter (fun schedule_first ->
    with_ctx "schedule-connector-routes" (fun ~base_path ~keeper_name ~meta ~ctx ->
      let module Batch = Keeper_heartbeat_source_batch in
      let require = function Ok value -> value | Error detail -> fail detail in
      let schedule = { (scheduled_wake_stimulus ~occurrence:1
        ~arrived_at:(if schedule_first then 1. else 2.)) with urgency = Q.Low } in
      let connector = connector_attention_stimulus ~base_path ~keeper_name
        ~channel_id:"connector-schedule-origin" ~message_id:"connector-schedule-message"
        ~arrived_at:(if schedule_first then 2. else 1.) ~content:"reply to this message" in
      List.iter (enqueue_exn ~base_path keeper_name) [schedule; connector];
      let intake () = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
      let inspect batch =
        let sources = Batch.stimuli batch in
        let expected = match sources with
          | [source] -> Q.continuation_channel_of_payload source.payload
          | [] | _ :: _ :: _ -> fail "a no-delivery schedule swallowed routed input" in
        let actual = Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
          (Batch.for_turn ~channel:Keeper_world_observation.Reactive batch |> Batch.wake) in
        check bool "each batch preserves its original reply route" true
          (Option.equal Keeper_continuation_channel.same_route expected actual);
        List.iter (fun selection ->
          Keeper_registry_event_queue.terminalize_pending_turn_completed_result
            ~base_path keeper_name ~applied_at:100. ~selection |> require |> ignore)
          (Batch.selections batch) in
      inspect (intake ()).source_batch;
      inspect (intake ()).source_batch;
      check int "both sources complete without stealing the other's destination" 0
        (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name |> require |> Q.length)))
    [false; true]
;;

let test_slack_replies_keep_their_thread () =
  with_ctx "slack-answers" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let require = function Ok value -> value | Error detail -> fail detail in
    let route root user_id = Keeper_continuation_channel.slack ~sender_team_id:None
      ~team_id:(Some "team") ~channel_id:"channel" ~thread_ts:(Some root) ~user_id
      |> require in
    let add ask_id continuation arrived_at =
      let question = Keeper_ask.question ~question_id:"notes" ~header:"notes"
          ~prompt:"What should happen?" ~choices:[] ~mode:Keeper_ask.Single
          ~free_text:(Keeper_ask.Free_text_allowed {hint = None})
        |> Result.map_error Keeper_ask.invalid_question_to_string |> require in
      let ask = Keeper_ask.ask ~ask_id ~keeper_name ~questions:[question]
          ~context:"routed reply" ~continuation ~asked_at:1. ()
        |> Result.map_error Keeper_ask.invalid_ask_to_string |> require in
      Keeper_ask_store.record_ask ~base_path ask |> require;
      let responder : Keeper_ask.responder =
        {surface = Surface_ref.Dashboard {session_id=None};
         actor_id=Some "operator"; display_name=None} in
      Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id
        ~submissions:["notes", Keeper_ask.Wrote ask_id] ~responder ~now:arrived_at
      |> Result.map_error Keeper_ask_store.answer_failure_to_string |> require |> ignore;
      let answer : Q.ask_answered = {ask_id;channel=continuation} in
      let post_id = Q.ask_answered_post_id answer in
      enqueue_exn ~base_path keeper_name
        Q.{post_id; urgency=Normal; arrived_at; payload=Ask_answered answer};
      post_id in
    let first = route "111.000001" "a" and second = route "222.000002" "b" in
    let also_first = route "111.000001" "c" in
    let a = add "first" first 2. in
    let b = add "other" second 3. in
    let c = add "third" also_first 4. in
    let general = Q.{post_id="outside";urgency=Normal;arrived_at=5.;payload=Bootstrap} in
    enqueue_exn ~base_path keeper_name general;
    let take expected channel =
      let batch = (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta).source_batch in
      let stimuli = Batch.stimuli batch in
      check (list string) "only the selected thread enters this turn" expected
        (List.map (fun (s : Q.stimulus) -> s.post_id) stimuli);
      let turn_input = Batch.for_turn ~channel:Keeper_world_observation.Reactive batch in
      let actual = Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
        (Batch.wake turn_input) in
      check bool "exact destination" true
        (Option.equal Keeper_continuation_channel.same_route channel actual);
      let peek () = Some Q.{approval_id="foreign";decision=Hitl_approved;channel=second} in
      let grants = Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
          ~base_path ~keeper_name ~turn_input ~peek
        |> Result.map_error Keeper_hitl_resolution_batch.join_error_to_string |> require in
      check bool "a Slack approval waits for its own cohort" true
        (List.is_empty (Keeper_hitl_resolution_batch.resolutions grants));
      List.iter (fun selection ->
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path keeper_name ~applied_at:10. ~selection |> require |> ignore)
        (Batch.selections batch) in
    take [a;c] (Some also_first);
    take [b] (Some second);
    take [general.post_id] None;
    take [] None;
    check int "all three turns independently acknowledged" 0
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name |> require |> Q.length))
;;

(* An answered question asked in a Discord conversation, queued as the answer's
   row. *)
let answered_discord_ask ~base_path ~keeper_name ~ask_id ~continuation ~arrived_at =
  let require = function Ok value -> value | Error detail -> fail detail in
  let question = Keeper_ask.question ~question_id:"notes" ~header:"notes"
      ~prompt:"What should happen?" ~choices:[] ~mode:Keeper_ask.Single
      ~free_text:(Keeper_ask.Free_text_allowed {hint = None})
    |> Result.map_error Keeper_ask.invalid_question_to_string |> require in
  let ask = Keeper_ask.ask ~ask_id ~keeper_name ~questions:[question]
      ~context:"routed reply" ~continuation ~discord_origin:Discord_ask_origin.Not_triggered
      ~asked_at:1. ()
    |> Result.map_error Keeper_ask.invalid_ask_to_string |> require in
  Keeper_ask_store.record_ask ~base_path ask |> require;
  let responder : Keeper_ask.responder =
    {surface = Surface_ref.Dashboard {session_id=None};
     actor_id=Some "operator"; display_name=None} in
  Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id
    ~submissions:["notes", Keeper_ask.Wrote ask_id] ~responder ~now:arrived_at
  |> Result.map_error Keeper_ask_store.answer_failure_to_string |> require |> ignore;
  let answer : Q.ask_answered = {ask_id;channel=continuation} in
  let post_id = Q.ask_answered_post_id answer in
  enqueue_exn ~base_path keeper_name
    Q.{post_id; urgency=Normal; arrived_at; payload=Ask_answered answer};
  post_id
;;

let discord_route ?(channel_id = "discord-channel-1") user_id =
  Keeper_continuation_channel.discord ~guild_id:(Some "guild") ~channel_id
    ~parent_channel_id:None ~thread_id:None ~user_id ()
  |> function Ok route -> route | Error detail -> fail detail
;;

(* A Discord conversation gets a turn of its own, as a Slack thread does
   (RFC a-keeper-asks-in-discord-and-edits-its-own-post D1): rows of one
   channel share a turn whoever wrote them, another channel and a row with no
   channel wait for their own, and no approval joins by the fallback lookup. *)
let test_discord_answers_keep_their_channel () =
  with_ctx "discord-answers" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let require = function Ok value -> value | Error detail -> fail detail in
    let first = discord_route "100001" in
    let second = discord_route ~channel_id:"discord-channel-2" "100002" in
    let also_first = discord_route "100003" in
    let add ask_id continuation arrived_at =
      answered_discord_ask ~base_path ~keeper_name ~ask_id ~continuation ~arrived_at in
    let a = add "first" first 2. in
    let b = add "other" second 3. in
    let c = add "third" also_first 4. in
    let general = Q.{post_id="outside";urgency=Normal;arrived_at=5.;payload=Bootstrap} in
    enqueue_exn ~base_path keeper_name general;
    let take expected channel =
      let batch = (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta).source_batch in
      let stimuli = Batch.stimuli batch in
      check (list string) "only the selected channel enters this turn" expected
        (List.map (fun (s : Q.stimulus) -> s.post_id) stimuli);
      let turn_input = Batch.for_turn ~channel:Keeper_world_observation.Reactive batch in
      let actual = Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
        (Batch.wake turn_input) in
      check bool "exact destination" true
        (Option.equal Keeper_continuation_channel.same_route channel actual);
      let peek () = Some Q.{approval_id="foreign";decision=Hitl_approved;channel=second} in
      let grants = Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
          ~base_path ~keeper_name ~turn_input ~peek
        |> Result.map_error Keeper_hitl_resolution_batch.join_error_to_string |> require in
      check bool "a Discord approval waits for its own cohort" true
        (List.is_empty (Keeper_hitl_resolution_batch.resolutions grants));
      List.iter (fun selection ->
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path keeper_name ~applied_at:10. ~selection |> require |> ignore)
        (Batch.selections batch) in
    take [a;c] (Some also_first);
    take [b] (Some second);
    take [general.post_id] None;
    take [] None;
    check int "all three turns independently acknowledged" 0
      (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name |> require |> Q.length))
;;

(* With reactions off, a Discord conversation row cannot open a turn alone, so
   a ready schedule opens it, as it does before a fork. *)
let test_reactive_off_takes_a_schedule_before_a_discord_row () =
  with_ctx "discord-reactive-off" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let discord =
      answered_discord_ask ~base_path ~keeper_name ~ask_id:"discord-first"
        ~continuation:(discord_route "100001") ~arrived_at:2. in
    let schedule = { (scheduled_wake_stimulus ~occurrence:1 ~arrived_at:6.)
                     with urgency=Q.Normal } in
    enqueue_exn ~base_path keeper_name schedule;
    let flag = Env_config.KeeperReactive.enabled_env in
    Config_boot_overrides.reset_for_tests ();
    Config_boot_overrides.declare_file_owned [flag];
    Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
      Config_boot_overrides.set flag "false";
      let batch =
        (Keeper_heartbeat_stimulus_intake.intake_for_wake
           ~wake:Keeper_world_observation.Attention_wake ~ctx
           ~meta_after_triage:{meta with activation_mode = Keeper_activation_mode.Autonomous}).source_batch in
      check (list string) "the schedule opens the turn, the Discord row waits"
        [schedule.post_id] (List.map (fun (s : Q.stimulus) -> s.post_id) (Batch.stimuli batch));
      let queued =
        match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
        | Ok queue -> Q.to_list queue
        | Error detail -> fail detail
      in
      check bool "the Discord row is still queued" true
        (List.exists (fun (s : Q.stimulus) -> String.equal s.post_id discord) queued)))
;;

(* Two approvals in one Discord channel, from two people, continue in two
   turns: an approval's turn is its exact route, the person included. *)
let test_discord_approvals_keep_their_sender () =
  with_hitl_ctx "hitl-discord-senders" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let first_id, _, _ =
      approve_host_replay ~base_path ~keeper_name ~channel:(discord_route "100001") "first request" in
    let second_id, _, _ =
      approve_host_replay ~base_path ~keeper_name ~channel:(discord_route "100002") "second request" in
    let take expected =
      let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
      check (list string) "one person's approval per turn" expected
        (List.map hitl_id (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
      List.iter (fun selection ->
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path keeper_name ~applied_at:1000.0 ~selection |> hitl_ok |> ignore)
        (Keeper_heartbeat_source_batch.selections intake.source_batch) in
    take [ first_id ];
    take [ second_id ])
;;

let with_verifying_slack keeper_name f =
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Slack_apps.Starting { bot_token = "fixture" } ];
  let team_id = "TQUEUE" and channel_id = "CQUEUE" in
  let route root =
    Keeper_continuation_channel.slack ~sender_team_id:(Some team_id)
      ~team_id:(Some team_id) ~channel_id ~thread_ts:(Some root) ~user_id:"UQUEUE"
    |> hitl_ok
  in
  let original = route "100.000001" in
  let registration = Agent_core_sha256.hex "original invitation" in
  let registered =
    Keeper_continuation_channel.with_slack_registration original registration |> hitl_ok
  in
  let hello () =
    let bot : Slack_app.bot_identity =
      { bot_user_id = "UBOT"; team_id; bot_app_id = "AQUEUE"; bot_name = None; team_name = None }
    in
    Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok
  in
  f ~registered ~original ~other:(route "200.000001") ~hello
;;

let test_verifying_slack_does_not_own_the_next_turn () =
  with_ctx "slack-verifying-board" @@ fun ~base_path ~keeper_name ~meta ~ctx ->
  with_verifying_slack keeper_name @@ fun ~registered ~original ~other ~hello ->
  let module Batch = Keeper_heartbeat_source_batch in
  let take ?(waiting = false) label expected =
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check bool (label ^ ": waiting") waiting intake.waiting_for_slack;
    let stimuli = Batch.stimuli intake.source_batch in
    check (list string) label expected (List.map (fun (s : Q.stimulus) -> s.post_id) stimuli);
    complete_batch ~base_path ~keeper_name ~meta intake.source_batch;
    stimuli
  in
  let board label arrived_at =
    let source = board_attention_stimulus ~label ~arrived_at in
    enqueue_exn ~base_path keeper_name source;
    source.post_id
  in
  let queue channel event_id arrived_at =
    let surface, conversation_id, actor_id =
      match channel with
      | Keeper_continuation_channel.Slack { team_id; channel_id; thread_ts; user_id; _ } ->
        Surface_ref.Slack { team_id; channel_id; thread_ts; channel_name = None },
        "slack:channel:" ^ channel_id, Some user_id
      | _ -> fail "expected a Slack route"
    in
    let item : A.item =
      { event_id; dedupe_key = event_id; keeper_name
      ; conversation = { conversation_id; surface }
      ; external_message = None; source_label = "slack"
      ; actor = { actor_id; display_name = None
                ; authority = Keeper_chat_store.External; account = None }
      ; urgency = A.Ambient; content_preview = event_id; content_ref = None
      ; received_at = arrived_at; metadata = []; attachments = None }
    in
    (match A.record_original ~base_path item with
     | Ok (`Recorded _) -> ()
     | Ok (`Duplicate _) -> fail "unexpected duplicate Slack attention"
     | Error detail -> fail detail);
    enqueue_exn ~base_path keeper_name
      Q.{ post_id = event_id; urgency = Low; arrived_at; payload = Connector_attention { event_id; channel } }
  in
  (* The previous Normal ACK gives Low first pick. Skipping the same
     registered conversation must not keep taking that pick from Board. *)
  ignore (take "serve Normal" [board "first" 1.]);
  queue registered "slack-1" 2.;
  queue registered "slack-2" 3.;
  ignore (take ~waiting:true "Board progresses while Slack is verifying" [board "next" 4.]);
  queue original "same-thread" 5.;
  queue other "other-thread" 6.;
  ignore (take ~waiting:true "only the unrelated thread may pass" ["other-thread"]);
  let revision () =
    Keeper_registry_event_queue.durable_state_result ~base_path keeper_name
    |> hitl_ok |> Keeper_event_queue_state.revision
  in
  let before = revision () in
  ignore (take ~waiting:true "the unregistered follow-up cannot overtake its own thread" []);
  check int64 "a blocked turn did not rewrite the queue" before (revision ());
  hello ();
  let resumed = take "original FIFO" ["slack-1"; "slack-2"] in
  List.iter (fun (s : Q.stimulus) ->
    check bool "original registration" true
      (Option.equal Keeper_continuation_channel.same_route (Some registered)
         (Q.connector_attention_channel s.payload))) resumed;
  ignore (take "the later row still has its own turn" ["same-thread"]);
  check int "no lost or repeated work" 0 (List.length (hitl_queue ~base_path ~keeper_name))
;;

let test_verifying_slack_does_not_fence_other_approvals () =
  with_hitl_ctx "slack-verifying-approval" @@ fun ~base_path ~keeper_name ~meta ~ctx ->
  with_verifying_slack keeper_name @@ fun ~registered ~original:_ ~other:_ ~hello ->
  let approve channel request =
    let id, _, _ = approve_host_replay ~base_path ~keeper_name ~channel request in id
  in
  let first = approve registered "Slack request" in
  let second = approve (discord_route "100002") "Discord request" in
  let take ?(waiting = false) label expected =
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check bool (label ^ ": waiting") waiting intake.waiting_for_slack;
    let stimuli = Keeper_heartbeat_source_batch.stimuli intake.source_batch in
    check (list string) label [expected] (List.map hitl_id stimuli);
    complete_batch ~base_path ~keeper_name ~meta intake.source_batch
  in
  let ready_approval () =
    Keeper_heartbeat_stimulus_intake.ready_hitl_resolution_peek ~base_path ~keeper_name
    |> Option.map (fun (r : Q.hitl_resolution) -> r.approval_id)
  in
  let check_wake ~waiting_for_slack expected =
    let module Loop = Keeper_heartbeat_loop.For_testing in
    check bool "immediate follow-up" expected
      (Loop.pending_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack);
    check bool "tick" expected
      (Loop.pending_at_tick_stimulus_remains ~ctx ~keeper_name ~waiting_for_slack)
  in
  check (option string) "peek skips the same held approval" (Some second) (ready_approval ());
  take ~waiting:true "another Immediate approval is eligible" second;
  check (option string) "no fallback to the held approval" None (ready_approval ());
  check_wake ~waiting_for_slack:true false;
  (* A cycle that did not observe this hold has no dedicated verification
     wake. It must still see the existing queue clock. *)
  check_wake ~waiting_for_slack:false true;
  hello ();
  check_wake ~waiting_for_slack:true true;
  check (option string) "original approval reappears" (Some first) (ready_approval ());
  take "the first approval still has its original id" first
;;

let test_exact_batch_reaches_dispatch_and_settlement () =
  with_ctx "exact-batch-transport" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let module Persistence = Keeper_event_queue_persistence in
    let require label = function
      | Ok value -> value
      | Error detail -> failf "%s: %s" label detail
    in
    let sources = List.init 3 (fun index ->
      { Q.post_id = "mixed-" ^ string_of_int index
      ; urgency = Q.Normal
      ; arrived_at = Float.of_int index
      ; payload = Q.Bootstrap }) in
    List.iter (enqueue_exn ~base_path keeper_name) sources;
    let expected = Persistence.pending_selections_result ~base_path ~keeper_name
      |> require "pending selections" in
    check int "fixture enqueued three sources" 3 (List.length expected);
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check bool "successful intake has no diagnostic authority" true
      (Option.is_none intake.diagnostic_selection);
    let input = Batch.for_turn ~channel:Keeper_world_observation.Scheduled_autonomous intake.source_batch in
    let batch = Batch.sources input in
    check bool "all exact identities reach turn input" true
      (Batch.selections batch = expected);
    (match Batch.wake input with
     | Keeper_registry.Woken payloads ->
       check int "cadence-discovered batch retains reactive payload view" 3 (List.length payloads)
     | _ -> fail "selected sources became a source-free cadence tick");
    let checked = ref [] in
    Keeper_turn_dispatch_authority.run (fun token ->
      Keeper_turn_dispatch_authority.install token (fun () ->
        Batch.validate ~diagnostic:intake.diagnostic_selection
          ~standing:(fun selection ->
            checked := selection :: !checked;
            Keeper_registry_event_queue.admitted_selection_standing_result
              ~base_path keeper_name ~selection)
          batch
        |> Result.map (fun (admitted, withdrawn) ->
          check bool "dispatch keeps the whole batch when nothing was withdrawn" true
            (Batch.selections admitted = expected && withdrawn = [])))
      |> require "install dispatch authority";
      Keeper_turn_dispatch_authority.validate token |> require "dispatch validation");
    check bool "dispatch validates the same complete exact batch" true
      (List.rev !checked = expected);
    List.iter (fun selection ->
      let (_ : Keeper_registry_event_queue.turn_ack_result) =
        Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path keeper_name ~applied_at:1000. ~selection
        |> require "settle exact source" in
      ()) (Batch.selections batch);
    let remaining = Persistence.pending_selections_result ~base_path ~keeper_name
      |> require "settled queue" in
    check int "every transported selection was durably settled" 0 (List.length remaining))
;;

let suites =
  [ ( "which rows share a turn"
    , [ test_case "exact batch reaches dispatch and settlement" `Quick
            test_exact_batch_reaches_dispatch_and_settlement
      ; test_case
            "scheduled work without result delivery shares the ready batch"
            `Quick
            test_scheduled_work_without_delivery_shares_the_ready_batch
      ; test_case "Slack verification leaves other work eligible" `Quick
            test_verifying_slack_does_not_own_the_next_turn
      ; test_case "Slack verification leaves other approvals eligible" `Quick
            test_verifying_slack_does_not_fence_other_approvals
      ; test_case "Slack answers share only their own thread" `Quick
            test_slack_replies_keep_their_thread
      ; test_case "Discord answers share only their own channel" `Quick
            test_discord_answers_keep_their_channel
      ; test_case "with reactions off a schedule comes before a Discord row" `Quick
            test_reactive_off_takes_a_schedule_before_a_discord_row
      ; test_case "Discord approvals from two people take two turns" `Quick
            test_discord_approvals_keep_their_sender
      ; test_case "a fork's draft names the writers its turn had read" `Quick
            test_a_draft_names_the_writers_its_turn_had_read
      ; test_case "panel ownership survives ordinary redelivery" `Quick
            test_panel_claim_survives_ordinary_redelivery
      ; test_case "scheduled batches keep reply routes and resume uncompleted requests" `Quick
            test_scheduled_batches_preserve_result_delivery
      ; test_case "no-delivery schedules preserve connector reply routes in either queue order" `Quick
            test_unrouted_schedule_does_not_take_a_connector_reply_route
      ] )
  ; ( "forks"
    , [ test_case "forks keep separate turns and do not borrow approvals" `Quick
            test_fork_delivery_protects_one_source
      ] )
  ]
