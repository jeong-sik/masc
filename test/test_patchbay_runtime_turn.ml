(* Follow one add-on output through the four cables, the read used while a
   turn runs, and a later autonomous turn. A preview is not an ACK. *)
open Masc
open Test_patchbay_runtime_fixture

module Arrived = Keeper_arrived_stimuli
module Batch = Keeper_heartbeat_source_batch
module Queue = Keeper_registry_event_queue

let heartbeat_context ~config ~sw ~env : _ Keeper_types_profile.context =
  { config; agent_name = "patchbay-turn"; sw; clock = Eio.Stdenv.clock env
  ; proc_mgr = None; net = None
  ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider }
;;

let acknowledge ~base_path ~keeper_name ~selection =
  (match Queue.terminalize_pending_turn_completed_result ~base_path keeper_name
           ~selection ~applied_at:(Time_compat.now ()) with
   | Ok (Queue.Turn_source_acked (Queue.Acked _)) -> ()
   | Ok (Queue.Turn_source_acked (Queue.Ack_committed_followup_failed { detail; _ }))
   | Error detail -> Alcotest.fail detail
   | Ok (Queue.Turn_selection_withdrawn | Queue.Turn_source_acked (Queue.Already_acked _)) ->
       Alcotest.fail "input disappeared before completion")
;;

let check_delivery ~ctx ~meta ~keeper_name ~base_path ~mode ~urgency =
  let read () = Queue.pending_selections_result ~base_path keeper_name in
  let pending () =
    match read () with
    | Ok rows -> rows
    | Error detail -> Alcotest.failf "%s: %s" keeper_name detail
  in
  let original =
    match pending () with
    | [ selection ] -> selection
    | rows -> Alcotest.failf "%s holds %d inputs" keeper_name (List.length rows)
  in
  let check label = Alcotest.check Alcotest.bool (keeper_name ^ ": " ^ label) in
  check "urgency persisted" true (original.source.urgency = urgency);
  check "follows up at once"
    (mode = Arrived.Steer || mode = Arrived.FollowUp)
    (Arrived.follows_up_at_once original.source);
  check "can end the wait at a tick"
    (urgency <> Keeper_event_queue.Low) (Arrived.wakes_at_tick original.source);
  let claim tracker =
    Arrived.claim tracker ~now:(Time_compat.now ()) ~read
      ~on_unavailable:(fun detail -> Alcotest.fail detail)
  in
  (* This pass began before the row was actually committed. Only a steering
     cue uses the later admission time for a turn begun between the two. *)
  let admitted =
    match original.first_admitted_at with
    | None -> Alcotest.fail "the routed event has no admission time"
    | Some time -> time
  in
  let between = Float.succ t0 in
  check "the pass precedes admission" true (between < admitted);
  check "a late cue can still steer" (mode = Arrived.Steer)
    (Option.is_some (claim (Arrived.create_tracker ~run_started_at:between)));
  check "an older input has no preview" false
    (Option.is_some (claim (Arrived.create_tracker ~run_started_at:admitted)));
  let running = Arrived.create_tracker ~run_started_at:(Float.pred t0) in
  let preview () =
    match claim running with
    | Some ({ round = { listed = [ row ]; later = 0 }; _ } as block) ->
        check "preview keeps the arrival" true (Int64.equal row.arrival original.arrival);
        check "preview mode" true (row.mode = mode);
        block
    | Some _ | None -> Alcotest.failf "%s expected one preview" keeper_name
  in
  ignore (preview () : Arrived.claim);
  let retry = preview () in
  retry.confirm ();
  check "not repeated after a written response" true (Option.is_none (claim running));
  check "still held after preview" true (pending () = [ original ]);
  let intake =
    Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta
  in
  check "no intake failure" true (Option.is_none intake.event_queue_intake_error);
  let input = Batch.for_turn ~channel:Keeper_world_observation.Scheduled_autonomous
      intake.source_batch in
  let selection =
    match Batch.selections (Batch.sources input) with
    | [ selection ] -> selection
    | rows -> Alcotest.failf "%s admitted %d inputs" keeper_name (List.length rows)
  in
  check "the autonomous turn took the exact input" true (selection = original);
  check "retained until completion" true (pending () = [ original ]);
  acknowledge ~base_path ~keeper_name ~selection;
  check "released after completion" true (pending () = [])
;;

let test_turn_delivery () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config_root ~config ->
  let base_path = config.base_path in
  let routes =
    [ "alpha", "steer", Arrived.Steer, Keeper_event_queue.Immediate
    ; "beta", "now", Arrived.FollowUp, Keeper_event_queue.Immediate
    ; "gamma", "at_tick", Arrived.Coalesce, Keeper_event_queue.Normal
    ; "watcher", "carry", Arrived.Coalesce, Keeper_event_queue.Low ]
  in
  let cable keeper wake =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = \"addon:show/live.out.return\"\n\
       to = \"keeper:%s.in.inbox\"\nwake = %S\n"
      keeper keeper wake
  in
  write_carry_patch ~config_root ~name:"live"
    (List.map (fun (keeper, wake, _, _) -> cable keeper wake) routes);
  Fun.protect ~finally:(fun () ->
    List.iter (fun (keeper_name, _, _, _) ->
      Keeper_keepalive_signal.clear_at_tick_pending ~base_path ~keeper_name) routes;
    Keeper_registry.For_testing.clear ()) @@ fun () ->
  List.iter (fun (name, _, _, _) -> register_running ~config name) routes;
  emit ~config ~now:t0
    (Patchbay_producer.envelope
       (Patchbay_producer.Addon_output_committed
          {
            event_id = "cue-1";
            run_id = "show";
            installation_id = "live";
            output_id = "return";
            output_ref =
              {
                Patchbay_first_class.kind = Patchbay_first_class.Addon_output_ref;
                id = "show/live:return";
                revision_digest = "break-1";
              };
          }));
  Eio.Switch.run @@ fun sw ->
  let ctx = heartbeat_context ~config ~sw ~env in
  List.iter (fun (keeper_name, _, mode, urgency) ->
    match Keeper_registry.get ~base_path keeper_name with
    | None -> Alcotest.failf "missing Keeper %s" keeper_name
    | Some entry ->
        Alcotest.(check bool) (keeper_name ^ " wake flag")
          (urgency = Keeper_event_queue.Immediate)
          (Keeper_wake_flag.get entry.fiber_wakeup);
        check_delivery ~ctx ~meta:entry.meta ~keeper_name ~base_path ~mode ~urgency)
    routes
;;
