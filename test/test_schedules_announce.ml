(** A workspace's schedules announce each change, and a reader that answers
    the announcement sees it: a schedule written to the store is on the fleet
    schedule list read when its write is heard. A runner tick that leaves the
    list as it was is not announced. *)

open Alcotest

let actor : Schedule_domain.actor =
  { id = "test"; kind = Schedule_domain.Human_operator; display_name = None }

let with_workspace f =
  let base_path = Masc_test_deps.setup_test_workspace () in
  let previous_fs = Fs_compat.get_fs_opt () in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () ->
    Schedule_store.install_change_observer (fun ~base_path:_ -> ());
    Server_auth.For_testing.restore_server_state previous_state;
    (match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ());
    Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
          ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
          (fun () ->
            let state = Masc.Mcp_server.For_testing.create_state ~base_path in
            Server_auth.For_testing.restore_server_state (Some state);
            let config = Masc.Mcp_server.workspace_config state in
            ignore (Workspace_core.init config ~agent_name:(Some "test"));
            Server_schedule_invalidation.start ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
            f (Eio.Stdenv.clock env) config))))

let is_change (delivery : Masc.Sse.delivery) =
  Yojson.Safe.equal delivery.Masc.Sse.payload Masc.Schedule_invalidation_event.json

(* Calls [f] with the stream of an observer session of the workspace, as a
   terminal reader holds one. The invalidation reaches observer sessions, not
   external subscribers. Only changes made after the call are delivered. *)
let observing ~(config : Masc.Workspace.config) f =
  let session_id = Printf.sprintf "schedules-announce-%d" (Unix.getpid ()) in
  let auth = Masc_test_deps.gate_principal "schedules-announce" in
  ignore (Masc.Session.McpSessionStore.get_or_create ~id:session_id ());
  match
    Masc.Sse.register ~may_read:(fun _ -> true) ~kind:Observer ~on_disconnect:ignore ~principal:auth session_id ~last_event_id:(Masc.Sse.current_id ())
  with
  | Error error -> fail (Masc.Sse.registration_error_to_string error)
  | Ok (_, stream) ->
    Fun.protect ~finally:(fun () -> Masc.Sse.unregister session_id) (fun () -> f stream)

(* A reader answers each delivered change by reading: [heard] gains
   [read ()] for every change already delivered. *)
let hear stream ~read heard =
  let rec drain () =
    match Masc.Sse.take_delivery_nonblocking stream with
    | None -> ()
    | Some delivery ->
      if is_change delivery then heard := read () :: !heard;
      drain ()
  in
  drain ()

(* As [hear], waiting for the first change: the announcement of a store
   write leaves the writer. *)
let await_heard clock stream ~read heard ~what =
  match
    Eio.Time.with_timeout clock 5.0 (fun () ->
      while !heard = [] do
        let delivery = Masc.Sse.take_delivery stream in
        if is_change delivery then heard := read () :: !heard
      done;
      Ok ())
  with
  | Ok () -> hear stream ~read heard
  | Error `Timeout -> fail what

(* The fleet schedule page, asked as an operator. *)
let schedule_page config =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~query:
        {|{ scheduledAutomation {
              ... on ScheduledAutomationPage { requests { scheduleId } }
            } }|}
      ()
  in
  Yojson.Safe.Util.(
    Yojson.Safe.from_string response.body |> member "data" |> member "scheduledAutomation")

let listed_ids config =
  Yojson.Safe.Util.(
    schedule_page config |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "scheduleId" |> to_string))
  |> List.sort String.compare

let insert config schedule_id =
  let request =
    match Schedule_domain.create_request ~schedule_id ~requested_by:actor ~scheduled_by:actor
            ~requested_at:100.0 ~due_at:4_000_000_000.0
            ~payload:(`Assoc [ "kind", `String "consumer.note"; "body", `Assoc [] ])
            ~source:Schedule_domain.Operator_request () with
    | Ok request -> request
    | Error err -> fail err
  in
  match Schedule_store.insert_request config ~runner_tick_sec:1.0 request with
  | Ok _ -> ()
  | Error err -> fail (Schedule_store.store_error_to_string err)

let test_each_write_is_announced_and_read () =
  with_workspace (fun clock config ->
    check (list string) "the list starts empty" [] (listed_ids config);
    observing ~config (fun stream ->
      let read () = listed_ids config in
      let heard = ref [] in
      insert config "announced-first";
      await_heard clock stream ~read heard ~what:"the first write was not announced";
      check (list (list string)) "the first write is on the list read when heard"
        [ [ "announced-first" ] ] (List.rev !heard);
      heard := [];
      insert config "announced-second";
      await_heard clock stream ~read heard ~what:"the second write was not announced";
      check (list (list string)) "the second write is on the list read when heard"
        [ [ "announced-first"; "announced-second" ] ] (List.rev !heard)))

let test_a_tick_that_changes_nothing_is_not_announced () =
  with_workspace (fun clock config ->
    Schedule_runner_status.reset_for_test ();
    Fun.protect ~finally:Schedule_runner_status.reset_for_test (fun () ->
      let tick state =
        Server_bootstrap_maintenance.run_schedule_runner_tick ~clock:Unix.gettimeofday
          config ~state
      in
      let first = tick Server_bootstrap_maintenance.initial_schedule_runner_state in
      (* Lets a store write of the first tick be announced before listening. *)
      Eio.Time.sleep clock 0.05;
      observing ~config (fun stream ->
        let heard = ref [] in
        ignore (tick first : Server_bootstrap_maintenance.schedule_runner_state);
        (* Lets a store write of this tick be announced too. *)
        Eio.Time.sleep clock 0.05;
        hear stream ~read:(fun () -> listed_ids config) heard;
        check int "an idle tick leaves the list as it was, unannounced" 0
          (List.length !heard))))

let () =
  run
    "schedules_announce"
    [ ( "schedule store"
      , [ test_case "each write is announced and read" `Quick
            test_each_write_is_announced_and_read
        ] )
    ; ( "schedule runner"
      , [ test_case "a tick that changes nothing is not announced" `Quick
            test_a_tick_that_changes_nothing_is_not_announced
        ] )
    ]
