(* The end of a Keeper chat run on the wire (RFC-agui-1-0-conformance D2,
   「run 의 끝」). #28811 started this file: a cancelled turn's projection
   fiber dies inside the child switch before it can end the stream.

   The operation record, committed before the Owner's settle hook runs,
   holds how the run ended. The hook sends a failure it wrote to the journal
   as the frames replay gives that seq (the ends of the items the turn left
   open and masc.KEEPER_TURN_FAILED), then the run's end the record builds,
   with no position, to every live sink of that Keeper and operation. These
   tests cover that order, the Keeper and runtime-root isolation of the
   sinks, the journal and projection failures that must not hide the end,
   the journals a reconnect replays after a restart or a continuation, and
   the production glue the runner wires. *)

open Alcotest
open Masc
module Journal = Keeper_chat_event_log
module Events = Keeper_chat_events

let keeper_name = "wire-test"

let with_workspace f =
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> f base_path)

(* A bus records through a switch, so a test that opens one runs in one. *)
let with_bus_env f =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw -> f ~env ~sw ~base_path

let with_bus_workspace f = with_bus_env (fun ~env:_ ~sw ~base_path -> f ~sw ~base_path)

let journal_pool_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"create_operation_event_bus.journal_batch"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let with_bus_workspace_and_worker f =
  with_bus_env @@ fun ~env ~sw ~base_path ->
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable @@ fun () ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let before = journal_pool_jobs () in
  f ~sw ~base_path;
  check bool "the worker wrote the journal" true (journal_pool_jobs () > before)

let append_event journal ~seq ~ts event = Journal.append_batch journal [ { Journal.seq; ts; event } ]

let read_journal ~base_path ~keeper_name ~operation_id =
  match Journal.read_journal_path_result
    (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id) with
  | Ok entries -> entries
  | Error Journal.Journal_missing -> fail "settled operation has no journal"
  | Error (Journal_unreadable detail | Journal_corrupt detail) -> fail detail
  | Error (Journal_unsupported_version version) -> fail (Journal.version_mismatch_to_string version)

let error_entries entries = List.filter (fun (entry : Journal.journaled_event) ->
  match entry.event with Events.Event_error _ -> true | _ -> false) entries

(* The RUN_ERROR record of a frame, or None for every other kind. *)
let run_error_of (event : Ag_ui.event) : Keeper_chat_wire.Keeper_chat_wire_t.run_error option =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Run_error error -> Some error
  | Run_started _ | Run_finished _ | Text_message_start _ | Text_message_content _
  | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _ | Custom _ ->
    None

(* What a client dispatches on: the frame's type, or a CUSTOM's name. *)
let kind_of_json json =
  let open Yojson.Safe.Util in
  match json |> member "type" |> to_string, json |> member "name" with
  | "CUSTOM", `String name -> name
  | kind, _ -> kind

let kind event = kind_of_json (Ag_ui.event_to_json event)

let turn_failed = "masc.KEEPER_TURN_FAILED"

let failed_execution detail =
  Keeper_operation_runner.Operation_failed
    { kind = Keeper_chat_operation.Turn_cancelled
    ; detail
    ; issue = None; outcome_ref = None
    }

let operation_source keeper_name =
  Keeper_chat_operation_payload.source_to_json
    ~submitted_by:"masc-tui" ~thread_id:("keeper:" ^ keeper_name)
    ~continuation_channel:(Keeper_continuation_channel.dashboard
      ~thread_id:("keeper:" ^ keeper_name) |> Result.get_ok)
    ~surface:(Surface_ref.Dashboard {session_id=None})
    ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None
    ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
  |> Result.get_ok

let operation_record keeper_name operation_id state : Keeper_chat_operation.t =
  let source=operation_source keeper_name in
  let input=`Assoc ["message",`String "unanswered request"] in
  {operation_id; batch_membership=None;
   admission_digest=Keeper_chat_operation.admission_digest ~source ~input |> Result.get_ok;
   execution_digest=Keeper_chat_operation.execution_digest input |> Result.get_ok
     |> Agent_core_sha256.to_hex;
   sequence=0L; source; input=None; created_at=1.; state}

let failed_operation ?(kind = Keeper_chat_operation.Turn_cancelled) ?(completed_at = 42.)
    keeper_name operation_id =
  operation_record keeper_name operation_id
    (Failed {completed_at; failure={kind;detail="cancelled";issue=None;outcome_ref=None}})

let op_id value = Keeper_chat_operation.Operation_id.of_string value |> Result.get_ok

(* The Owner's settle hook for one claimed, committed operation. *)
let settle ?(execution = failed_execution "settled") ~base_path ~keeper_name
    (operation : Keeper_chat_operation.t) =
  Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path ~keeper_name
    ~claimed_operation_id:(Some operation.operation_id) ~operations:[ operation ] ~execution

let frame_positions frames =
  List.map (fun (position, _) -> Chat_frame_position.to_sse_id position) frames

(* A live sink that keeps each frame with its position, newest first. *)
let collect_sink () =
  let received = ref [] in
  let sink ~position event = received := (position, event) :: !received in
  (received, sink)

(* What a sink received, oldest first: each frame's position ("-" for none)
   and kind. *)
let received_frames received =
  List.rev_map
    (fun (position, event) ->
       Option.fold ~none:"-" ~some:Chat_frame_position.to_sse_id position, kind event)
    !received

(* A failed record the settle hook journals: the turn's failure at seq 0 of a
   fresh journal, then the record's RUN_ERROR. *)
let settled_failure = [ "0:0", turn_failed; "-", "RUN_ERROR" ]

let test_the_record_builds_the_run_end_once_settled () =
  let id = op_id "op-run-end" in
  let run_end state =
    Server_routes_http_keeper_stream.For_testing.operation_run_end ~keeper_name (operation_record keeper_name id state)
    |> Option.map Ag_ui.event_to_json
  in
  check bool "queued has no end" true (Option.is_none (run_end Queued));
  check bool "running has no end" true (Option.is_none (run_end (Running { started_at = 2. })));
  let open Yojson.Safe.Util in
  let field name json = json |> member name in
  let finished label state expected_outcome completed_at =
    match run_end state with
    | None -> failf "%s has no end" label
    | Some json ->
      check string (label ^ " is RUN_FINISHED") "RUN_FINISHED" (json |> field "type" |> to_string);
      check string (label ^ " outcome") expected_outcome
        (json |> field "outcome" |> field "type" |> to_string);
      check string (label ^ " names the Keeper's thread") ("keeper:" ^ keeper_name)
        (json |> field "threadId" |> to_string);
      check string (label ^ " names the operation's run") "keeper-operation-run-op-run-end"
        (json |> field "runId" |> to_string);
      check int (label ^ " is stamped at completion") (Ag_ui.timestamp_ms completed_at)
        (json |> field "timestamp" |> to_int)
  in
  finished "succeeded" (Succeeded { completed_at = 43.; outcome_ref = "ref" }) "success" 43.;
  finished "cancelled" (Cancelled { completed_at = 44. }) "cancelled" 44.;
  match run_end (Failed { completed_at = 45.
                        ; failure = { kind = Turn_exception; detail = "secret detail"; issue = None; outcome_ref = None } }) with
  | None -> fail "failed has no end"
  | Some json ->
    check string "failed is RUN_ERROR" "RUN_ERROR" (json |> field "type" |> to_string);
    check string "the public message" (Keeper_chat_operation.public_failure_message Turn_exception)
      (json |> field "message" |> to_string);
    check string "the failure kind as code" "Turn_exception" (json |> field "code" |> to_string);
    check bool "the private detail stays out" false
      (Astring.String.is_infix ~affix:"secret detail" (Yojson.Safe.to_string json))

let test_settle_sends_the_journaled_failure_then_the_record_end () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-wire-cancelled" in
  let received, collect = collect_sink () in
  let sink ~position event =
    let persisted = read_journal ~base_path ~keeper_name ~operation_id in
    check int "the failure is durable before live delivery" 1 (List.length (error_entries persisted));
    collect ~position event in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  let operation = failed_operation keeper_name (op_id operation_id) in
  settle ~base_path ~keeper_name operation;
  check (list (pair string string))
    "the turn's failure at its replay position, then the run's end without one"
    settled_failure (received_frames received);
  (match !received with
   | (_, run_end) :: _ ->
     check (option string) "the run's end is the one the record builds"
       (Option.map Ag_ui.event_to_sse (Server_routes_http_keeper_stream.For_testing.operation_run_end ~keeper_name operation))
       (Some (Ag_ui.event_to_sse run_end));
     check (option string) "RUN_ERROR carries the failure kind"
       (Some "Turn_cancelled")
       (Option.bind (run_error_of run_end) (fun (error : Keeper_chat_wire.Keeper_chat_wire_t.run_error) -> error.code))
   | [] -> fail "the sink heard nothing");
  (* The same record settled again finds its failure in the journal: the turn
     frames went out already, and only the run's end follows. *)
  settle ~base_path ~keeper_name operation;
  check (list (pair string string)) "a second settlement sends only the run's end"
    (settled_failure @ [ "-", "RUN_ERROR" ]) (received_frames received);
  check int "the journal keeps one failure" 1
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id)))

(* A succeeded run writes nothing to the journal at settlement. Its end goes
   out from the record alone. *)
let test_a_succeeded_settlement_sends_run_finished () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-wire-succeeded" in
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  settle ~execution:(Keeper_operation_runner.Operation_succeeded { outcome_ref = "ref" }) ~base_path ~keeper_name
    (operation_record keeper_name (op_id operation_id)
       (Succeeded { completed_at = 43.; outcome_ref = "ref" }));
  check (list (pair string string)) "only RUN_FINISHED, without a position"
    [ "-", "RUN_FINISHED" ] (received_frames received);
  check bool "no journal is written" false
    (Sys.file_exists (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id))

(* The decision of a handed-over request becomes a turn's only at this
   settlement, so the wake belongs here. The person sees the run end and no
   failure. A request that was answered has nothing to wake the Keeper for. *)
let test_a_handed_over_settlement_wakes_the_keeper () =
  with_workspace @@ fun base_path ->
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "trace_id", `String "trace-handed-over" ])
    |> Result.get_ok
  in
  let entry = Keeper_registry.For_testing.register ~base_path keeper_name meta in
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
  @@ fun () ->
  let operation_id = "op-wire-handed-over" in
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  let operation =
    operation_record keeper_name (op_id operation_id)
      (Succeeded { completed_at = 43.; outcome_ref = "ref" })
  in
  let woken () = Keeper_wake_flag.get entry.fiber_wakeup in
  settle ~execution:(Keeper_operation_runner.Operation_succeeded { outcome_ref = "ref" })
    ~base_path ~keeper_name operation;
  check bool "an answered request wakes nobody" false (woken ());
  received := [];
  settle ~execution:(Keeper_operation_runner.Operation_handed_over { outcome_ref = "ref" })
    ~base_path ~keeper_name operation;
  check bool "the Keeper is woken for the decision" true (woken ());
  check (list (pair string string)) "the run ends without a failure"
    [ "-", "RUN_FINISHED" ] (received_frames received);
  check int "the conversation holds no failure for it" 0
    (Keeper_chat_store.load ~base_dir:base_path ~keeper_name
     |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
       Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     |> List.length)

let test_same_request_id_keeps_keeper_wire_audiences_separate () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-shared-request" in
  let alpha, alpha_sink = collect_sink () in
  let beta, beta_sink = collect_sink () in
  let unregister_alpha = Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path
      ~keeper_name:"wire-alpha" ~operation_id alpha_sink in
  let unregister_beta = Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path
      ~keeper_name:"wire-beta" ~operation_id beta_sink in
  Fun.protect ~finally:(fun () -> unregister_alpha (); unregister_beta ()) @@ fun () ->
  let settle_keeper keeper_name =
    settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id)) in
  settle_keeper "wire-alpha";
  check (list (pair string string)) "alpha hears its settlement" settled_failure (received_frames alpha);
  check int "beta never hears alpha's settlement" 0 (List.length !beta);
  settle_keeper "wire-beta";
  check int "beta's settlement cannot write to alpha" 2 (List.length !alpha);
  check (list (pair string string)) "beta hears its own settlement" settled_failure (received_frames beta);
  List.iter (fun keeper_name ->
    match error_entries (read_journal ~base_path ~keeper_name ~operation_id) with
    | [{ Journal.seq = 0; event = Events.Event_error { message; _ }; _ }] ->
      check string "each Keeper journal carries the public failure"
        (Keeper_chat_operation.public_failure_message Turn_cancelled) message
    | _ -> fail "each Keeper must own one independent seq-zero failure")
    ["wire-alpha"; "wire-beta"]

let test_unregistering_one_keeper_keeps_the_others_sink () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-shared-unsubscribe" in
  let alpha, alpha_sink = collect_sink () in
  let beta, beta_sink = collect_sink () in
  let unregister_alpha = Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path
      ~keeper_name:"wire-alpha" ~operation_id alpha_sink in
  let unregister_beta = Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path
      ~keeper_name:"wire-beta" ~operation_id beta_sink in
  Fun.protect ~finally:(fun () -> unregister_alpha (); unregister_beta ()) @@ fun () ->
  unregister_alpha ();
  List.iter (fun keeper_name ->
    settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id)))
    ["wire-alpha"; "wire-beta"];
  check int "alpha's sink left and hears nothing" 0 (List.length !alpha);
  check (list (pair string string)) "beta's sink stays registered" settled_failure (received_frames beta)

let test_same_keeper_and_request_id_keep_runtime_roots_separate () =
  with_workspace @@ fun parent ->
  (* The shared fixture names its root from millisecond time. Allocate both
     simultaneously live runtime roots under one owned fixture directory. *)
  let root_alpha = Filename.concat parent "runtime-alpha" in
  let root_beta = Filename.concat parent "runtime-beta" in
  List.iter (fun root ->
    Unix.mkdir root 0o755;
    Unix.mkdir (Filename.concat root Common.masc_dirname) 0o755)
    [root_alpha; root_beta];
  let operation_id = "op-shared-across-roots" in
  let alpha, alpha_sink = collect_sink () in
  let beta, beta_sink = collect_sink () in
  (* The registry's canonical spelling also has to meet settlement's spelling. *)
  let unregister_alpha = Server_keeper_chat_live_sinks.register_operation_live_sink
      ~base_path:(Filename.concat root_alpha ".") ~keeper_name ~operation_id alpha_sink in
  let unregister_beta = Server_keeper_chat_live_sinks.register_operation_live_sink
      ~base_path:root_beta ~keeper_name ~operation_id beta_sink in
  Fun.protect ~finally:(fun () -> unregister_alpha (); unregister_beta ()) @@ fun () ->
  let settle_root base_path =
    settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id)) in
  settle_root root_alpha;
  check (list (pair string string)) "canonical root reaches its registered alias"
    settled_failure (received_frames alpha);
  check int "same Keeper and request in beta root stay isolated" 0 (List.length !beta);
  unregister_alpha ();
  settle_root root_beta;
  check (list (pair string string)) "alpha release cannot unregister beta's sink"
    settled_failure (received_frames beta);
  check int "beta's settlement cannot reach alpha's sink" 2 (List.length !alpha);
  List.iter (fun base_path ->
    match error_entries (read_journal ~base_path ~keeper_name ~operation_id) with
    | [{Journal.seq=0; event=Events.Event_error _; _}] -> ()
    | _ -> fail "runtime roots shared a journal or cursor")
    [root_alpha; root_beta]

(* Settle sends the frames replay gives the journaled failure's seq. A
   journal that cannot be read back gives none; the attached client then gets
   the run's end the record builds, with no position, as a reconnecting
   client does. *)
let test_settle_sends_the_record_end_when_the_journal_reads_no_frame () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-wire-unreadable-journal" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  append_event journal ~seq:0 ~ts:1.
    (Events.Run_started { run_id = "keeper-operation-run-" ^ operation_id;
      thread_id = "keeper:" ^ keeper_name });
  Out_channel.with_open_gen [ Open_append; Open_wronly ] 0o600
    (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id)
    (fun oc -> output_string oc "not a journal line\n");
  append_event journal ~seq:2 ~ts:2. (Events.event_error Events.public_error_message);
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  check (list string) "the journal does not replay"
    [] (frame_positions (Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name
      ~operation_id ~resume:Server_keeper_chat_replay.Whole_turn));
  settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id));
  check (list (pair string string)) "the record's RUN_ERROR alone, without a position"
    [ "-", "RUN_ERROR" ] (received_frames received)

let test_settle_persists_without_audience () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-wire-no-audience" in
  (* No sink was ever registered: settlement still creates durable failure
     evidence for the journal endpoint and a later reconnect. *)
  settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id));
  check int "failure persists without an audience" 1
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id)))

let test_a_sink_that_left_hears_nothing () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-wire-audience-left" in
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  unregister ();
  settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id));
  check int "nothing after the sink left" 0 (List.length !received);
  check int "disconnected failure persists" 1
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id)))

let test_production_glue_settles_claimed_operation () =
  with_workspace @@ fun base_path ->
  let keeper_name = "wire-glue" in
  (* Executes the exact function the operation_runner wires. Both identifiers
     are plain strings past this boundary, so a swapped argument would
     typecheck — the content assertions below are the guard (#28849 review). *)
  let operation_id_string = "op-wire-glue" in
  let operation_id =
    match
      Keeper_owner.Chat_operation.Operation_id.of_string operation_id_string
    with
    | Ok id -> id
    | Error detail -> fail detail
  in
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name
      ~operation_id:operation_id_string
      sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled
    ~base_path
    ~keeper_name:"wire-glue"
    ~claimed_operation_id:(Some operation_id)
    ~operations:[failed_operation "wire-glue" operation_id]
    ~execution:(failed_execution "glue path verdict");
  check (list (pair string string)) "the glue sends the failure and the run's end"
    settled_failure (received_frames received);
  (match !received with
   | (_, event) :: _ ->
     (* RUN_ERROR names no thread or run (AG-UI 1.0); the sink registered for
        this Keeper and operation is what got it. *)
     let sse = Ag_ui.event_to_sse event in
     check bool "RUN_ERROR has no threadId" false (Astring.String.is_infix ~affix:"threadId" sse);
     check bool "RUN_ERROR has no runId" false (Astring.String.is_infix ~affix:"runId" sse)
   | [] -> fail "the glue sent nothing");
  (* Unclaimed settle is a no-op through the same glue. *)
  Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled
    ~base_path
    ~keeper_name:"wire-glue"
    ~claimed_operation_id:None
    ~operations:[]
    ~execution:(failed_execution "never claimed");
  check int "unclaimed settle sends nothing" 2 (List.length !received)

let test_interrupted_owner_without_subscriber_replays_failure () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let keeper_name = "cancelled-owner" in
  let operation_id_string = "op-interrupted-no-subscriber" in
  let operation_id = match Keeper_chat_operation.Operation_id.of_string operation_id_string with
    | Ok id -> id | Error detail -> fail detail in
  let owner_ok = function Ok value -> value | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let meta = match Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String keeper_name; "trace_id", `String "trace-cancelled-owner";
      "activation_mode", `String "manual" ]) with
    | Ok meta -> meta | Error detail -> fail detail in
  let started, signal_started = Eio.Promise.create () in
  let parked, _release = Eio.Promise.create () in
  let settled, signal_settled = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    ignore (Option.get (owner_ok (claim ())));
    let journal = Journal.open_journal ~base_dir:base_path ~keeper_name
      ~operation_id:operation_id_string () in
    append_event journal ~seq:0 ~ts:42.
      (Events.Run_started { run_id = "keeper-operation-run-" ^ operation_id_string;
        thread_id = "keeper:" ^ keeper_name });
    append_event journal ~seq:1 ~ts:42.
      (Events.Text_message_start { message_id = "interrupted-message"; role = Events.Assistant });
    Eio.Promise.resolve signal_started ();
    Eio.Promise.await parked;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "unreachable-before-interrupt" } in
  let on_execution_settled ~keeper_name ~claimed_operation_id ~operations ~execution =
    Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled
      ~base_path ~keeper_name ~claimed_operation_id ~operations ~execution;
    Eio.Promise.resolve signal_settled execution in
  let owner = owner_ok (Keeper_owner.start ~base_path ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_store_path:(Filename.concat base_path "operations.sqlite3") ~session_root:(Filename.concat (Filename.dirname (Filename.concat base_path "operations.sqlite3")) "traces")
    ~now:(fun () -> 42.)
    ~operation_runner:(Some Keeper_operation_runner.{ ready = (fun ~keeper_name:_ -> true);
      execute; on_execution_settled
      ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path })
    ~keeper_name ~initial_meta:(Some meta)) in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id
    ~source:(operation_source keeper_name)
    ~input:(`Assoc [ "message", `String "answer me" ])));
  Eio.Promise.await started;
  (match fst (owner_ok (Keeper_owner.interrupt_turn owner (Keeper_turn_slot.Direct_operation operation_id))) with
   | Keeper_turn_slot.Interrupt_result Keeper_turn_slot.Operation_interrupt_signalled -> ()
   | _ -> fail "running operation did not accept the interrupt");
  (match Eio.Promise.await settled with
   | Keeper_operation_runner.Operation_failed { kind = Keeper_chat_operation.Turn_cancelled; _ } -> ()
   | _ -> fail "interrupt did not settle as cancellation");
  let entries = read_journal ~base_path ~keeper_name ~operation_id:operation_id_string in
  check int "cancelled run has one durable error" 1 (List.length (error_entries entries));
  let frames = Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name
    ~operation_id:operation_id_string ~resume:(Server_keeper_chat_replay.From_seq 0) in
  (* Seq 1, the route's per-turn message start, has no frame. *)
  check (list string) "the replay starts at the held seq, that event included"
    [ "0:0"; "2:0" ] (frame_positions frames);
  check (list string) "the turn starts, then the settlement fails it"
    [ "masc.KEEPER_TURN_STARTED"; turn_failed ] (List.map (fun (_, event) -> kind event) frames)

let test_failed_continuation_after_prior_finished_segment () =
  with_workspace @@ fun base_path ->
  let keeper_name = "continued-owner" and operation_id = "op-continuation-failed" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let run_id = "keeper-operation-run-" ^ operation_id in
  append_event journal ~seq:0 ~ts:42.
    (Events.Run_started { run_id; thread_id = "keeper:" ^ keeper_name });
  append_event journal ~seq:1 ~ts:42. (Events.Run_finished { run_id });
  (* The new segment failed before its Run_started reached the journal. *)
  settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id));
  let frames = Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name
    ~operation_id ~resume:(Server_keeper_chat_replay.From_seq 1) in
  check (list string) "the replay starts at the held seq, that event included"
    [ "1:0"; "2:0" ] (frame_positions frames);
  check (list string) "the old turn's finish does not hide the new failure"
    [ "masc.KEEPER_TURN_FINISHED"; turn_failed ] (List.map (fun (_, event) -> kind event) frames)

let test_registry_shutdown_projects_every_claimed_batch_member () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let module Registry = Keeper_owner_registry in
  let module Identity = Keeper_chat_delivery_identity in
  let keeper_name = "shutdown-batch" in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  let meta = Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String "trace-shutdown-batch";
             "activation_mode", `String "manual"])
    |> Result.get_ok in
  Keeper_meta_store.replace_snapshot config meta |> Result.get_ok;
  let owner_ok = function Ok value -> value | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let ids = List.map (fun id -> Keeper_chat_operation.Operation_id.of_string id |> Result.get_ok)
    ["op-shutdown-batch-primary"; "op-shutdown-batch-sibling"] in
  let before_claim, signal_before_claim = Eio.Promise.create () in
  let claim_ready, release_claim = Eio.Promise.create () in
  let started, signal_started = Eio.Promise.create () in
  let observed_settlement = ref None in
  let execute ~sw:_ ~keeper_name ~claim =
    Eio.Promise.resolve signal_before_claim ();
    Eio.Promise.await claim_ready;
    let claimed = Option.get (owner_ok (claim ())) in
    List.iter (fun id ->
      let operation_id = Keeper_chat_operation.Operation_id.to_string id in
      let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
      Journal.append_result journal ~seq:0 ~ts:1.
        (Events.Run_started {run_id="keeper-operation-run-" ^ operation_id;
          thread_id="keeper:" ^ keeper_name}) |> Result.get_ok) ids;
    Eio.Promise.resolve signal_started claimed;
    (* The stop cuts this run after it did something outside that nobody can
       check, so its request ends here instead of running again. *)
    (try Eio.Fiber.await_cancel () with Eio.Cancel.Cancelled _ -> ());
    Keeper_operation_runner.Operation_failed
      { kind = Keeper_chat_operation.Turn_exception; detail = "cut after an outside effect"
      ; issue = Some Connector_laws.Check_effect; outcome_ref = None } in
  let on_execution_settled ~keeper_name ~claimed_operation_id ~operations ~execution =
    (* This hook is inside Owner settlement. Its immutable arguments are the
       only Owner facts consumed here; it must not call the actor again. *)
    observed_settlement := Some (operations, execution);
    Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path ~keeper_name
      ~claimed_operation_id ~operations ~execution in
  Registry.install_from_store ~sw
    ~operation_runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true);
      execute; on_execution_settled
      ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path }) config
  |> Result.map_error Registry.install_error_to_string |> Result.get_ok |> ignore;
  let owner = Registry.get ~base_path ~keeper_name
    |> Result.map_error Registry.lookup_error_to_string |> Result.get_ok in
  let submit id message =
    let input = Keeper_chat_operation_payload.input_to_json ~message ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[] in
    Keeper_owner.submit_operation owner ~operation_id:id
      ~source:(operation_source keeper_name) ~input |> owner_ok |> ignore in
  let primary = List.hd ids and sibling = List.nth ids 1 in
  submit primary "first input";
  Eio.Promise.await before_claim;
  submit sibling "second input";
  Eio.Promise.resolve release_claim ();
  let claimed = Eio.Promise.await started in
  check bool "the queued inputs have one batch execution" true
    (Option.is_some claimed.Keeper_chat_operation.batch_membership);
  (match Registry.begin_stopping_all ~base_path with
   | Ok [Ok ()] -> ()
   | Ok _ -> fail "shutdown did not join the installed Owner successfully"
   | Error error -> fail (Registry.lookup_error_to_string error));
  (match Registry.get ~base_path ~keeper_name with
   | Error Registry.Inventory_stopping -> ()
   | _ -> fail "the shutdown admission fence was not active");
  let operations, execution = match !observed_settlement with
    | Some observed -> observed
    | None -> fail "shutdown returned without invoking the production settle hook" in
  check int "settle hook receives both immutable batch members" 2 (List.length operations);
  (match execution with
   | Keeper_operation_runner.Operation_failed {kind=Keeper_chat_operation.Interrupted_by_restart; _} -> ()
   | _ -> fail "shutdown did not settle the batch as interrupted by restart");
  let store_path = Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:store_path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
  List.iter (fun id ->
    let operation = Option.get (store_ok (Keeper_chat_operation_store.get store id)) in
    let completed_at = match operation.state with
      | Keeper_chat_operation.Failed {completed_at; failure={kind=Interrupted_by_restart; _}} -> completed_at
      | _ -> fail "a batch member was not durably interrupted by restart" in
    let delivered = List.find (fun (observed : Keeper_chat_operation.t) ->
      Keeper_chat_operation.Operation_id.equal observed.operation_id id) operations in
    let member = match operation.batch_membership with
      | Some member -> member
      | None -> fail "the committed operation lost its batch membership" in
    check bool "terminal member input is released" true (Option.is_none operation.input);
    (* The claimed owner's execution digest addresses the aggregate input.
       The callback carries the original member projection, whose digest is
       frozen separately in the same durable store. All other facts agree. *)
    let expected = {operation with execution_digest=member.input_digest} in
    check bool "the hook receives the committed member projection" true
      (Yojson.Safe.equal (Keeper_chat_operation.to_json expected)
         (Keeper_chat_operation.to_json delivered));
    let operation_id = Keeper_chat_operation.Operation_id.to_string id in
    let key = Identity.Operation (Identity.Request_id.of_string operation_id |> Result.get_ok) in
    let failure_rows = Keeper_chat_store.load ~base_dir:base_path ~keeper_name
      |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
        match row.delivery_provenance with
        | Some provenance -> Identity.delivery_key_equal provenance.delivery_key key
            && Identity.transcript_slot_equal provenance.transcript_slot Identity.Settled_failure
        | None -> false) in
    (match failure_rows with
     | [row] -> check bool "settled failure is a server-owned transcript row" true
         (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     | _ -> fail "a batch member lacks its exact settled-failure transcript row");
    let entries = read_journal ~base_path ~keeper_name ~operation_id in
    check int "each journal retains its start and one failure" 2 (List.length entries);
    check int "each journal has one terminal error" 1 (List.length (error_entries entries));
    let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
    (match Journal.find_operation_terminal journal ~settlement:{operation_id=id;completed_at} with
     | Ok (Some (Journal.Existing_terminal_error {ts; _})) ->
         check (float 0.) "journal terminal uses the durable settlement clock" completed_at ts
     | _ -> fail "a batch member journal lacks its exact durable settlement identity")) ids

(* Every Owner is told to stop while an answer is being written to the one who
   asked. The write ends, the drained child reads its operation behind the stop
   fence, and the operation is recorded as answered. *)
let test_registry_shutdown_keeps_an_answer_being_handed_over () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let module Registry = Keeper_owner_registry in
  let module Handover = Server_keeper_chat_handover in
  let keeper_name = "shutdown-answered" in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  let meta = Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String "trace-shutdown-answered";
             "activation_mode", `String "manual"])
    |> Result.get_ok in
  Keeper_meta_store.replace_snapshot config meta |> Result.get_ok;
  let owner_ok = function Ok value -> value | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let id = op_id "op-shutdown-answered" in
  let writing, signal_writing = Eio.Promise.create () in
  let stopped, signal_stopped = Eio.Promise.create () in
  let written = ref false in
  let fenced_read = ref None in
  let execute ~sw:child_sw ~keeper_name ~claim =
    ignore (Option.get (owner_ok (claim ())) : Keeper_chat_operation.t);
    let handover = Handover.create () in
    Eio.Fiber.fork ~sw:child_sw (fun () ->
      Handover.commit handover (fun () ->
        Eio.Promise.resolve signal_writing ();
        Eio.Promise.await stopped;
        written := true;
        Ok ()));
    (* The write above goes on only after the stop has cancelled this child. *)
    Eio.Fiber.fork ~sw:child_sw (fun () ->
      match Eio.Fiber.await_cancel () with
      | exception (Eio.Cancel.Cancelled _ as exn) ->
        Eio.Promise.resolve signal_stopped ();
        raise exn
      | _ -> ());
    let delivery = Handover.await handover in
    fenced_read := Some (Registry.exact_operation ~base_path ~keeper_name id);
    let operation_state () =
      match Registry.operation_of_draining_child ~base_path ~keeper_name id with
      | Ok (Some operation) -> Ok operation.Keeper_chat_operation.state
      | Ok None -> Error "the claimed operation disappeared"
      | Error error -> Error (Registry.command_error_to_string error)
    in
    Server_keeper_chat_operation_runner.operation_execution_of_outcome ~operation_state
      ~pending_continuation:(fun () -> Ok None)
      ~outcome:(Server_keeper_chat_turn.Delivered { outcome_ref = "trace-shutdown-answered#1" })
      ~delivery
  in
  Registry.install_from_store ~sw
    ~operation_runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true); execute
      ; on_execution_settled = Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path
      ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
      ; on_queued_operation_cancelled = Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path }) config
  |> Result.map_error Registry.install_error_to_string |> Result.get_ok |> ignore;
  let owner = Registry.get ~base_path ~keeper_name
    |> Result.map_error Registry.lookup_error_to_string |> Result.get_ok in
  let input = Keeper_chat_operation_payload.input_to_json ~message:"answer me" ~user_blocks:[]
    ~turn_instructions:None ~surface_context:None ~attachments:[] in
  Keeper_owner.submit_operation owner ~operation_id:id ~source:(operation_source keeper_name) ~input
  |> owner_ok |> ignore;
  Eio.Promise.await writing;
  (match Registry.begin_stopping_all ~base_path with
   | Ok [Ok ()] -> ()
   | Ok _ -> fail "shutdown did not join the installed Owner successfully"
   | Error error -> fail (Registry.lookup_error_to_string error));
  check bool "the answer was written to its end" true !written;
  (match !fenced_read with
   | Some (Error (Registry.Command_lookup_failed Registry.Inventory_stopping)) -> ()
   | _ -> fail "the child did not run behind the stop fence");
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:(Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name)) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
  (match (Option.get (store_ok (Keeper_chat_operation_store.get store id))).state with
   | Keeper_chat_operation.Succeeded _ -> ()
   | state -> fail ("an answered operation was recorded as "
       ^ Keeper_chat_operation.state_to_string state));
  check int "the conversation holds no failure for it" 0
    (Keeper_chat_store.load ~base_dir:base_path ~keeper_name
     |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
       Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     |> List.length)

(* What a turn has stored when it answered and its runner has not returned: the
   answer's row, which names the turn. *)
let store_answer ~base_path ~keeper_name id =
  let module Identity = Keeper_chat_delivery_identity in
  let turn_ref = Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn:1 in
  let request_id =
    Identity.Request_id.of_string (Keeper_chat_operation.Operation_id.to_string id) |> Result.get_ok in
  Keeper_chat_store.append_assistant_message_once ~base_dir:base_path ~keeper_name
    ~delivery_key:(Identity.Operation request_id) ~content:"the answer" ~turn_ref ()
  |> Result.get_ok |> ignore;
  Ids.Turn_ref.to_string turn_ref

let answer_workspace base_path names =
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  List.iter (fun name ->
    let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String name; "trace_id", `String ("trace-" ^ name);
               "activation_mode", `String "manual"]) |> Result.get_ok in
    Keeper_meta_store.replace_snapshot config meta |> Result.get_ok) names;
  config

let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)

let with_operations config ~keeper_name f =
  let path = Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) (fun () -> f store)

let check_answered config ~base_path ~keeper_name id ~outcome_ref =
  with_operations config ~keeper_name (fun store ->
    match (Option.get (store_ok (Keeper_chat_operation_store.get store id))).state with
    | Keeper_chat_operation.Succeeded { outcome_ref = recorded; _ } ->
      check string "the operation names the turn that answered" outcome_ref recorded
    | state -> fail ("an answered request was recorded as " ^ Keeper_chat_operation.state_to_string state));
  check int "the conversation holds no failure for it" 0
    (Keeper_chat_store.load ~base_dir:base_path ~keeper_name
     |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
       Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     |> List.length)

(* Every Owner is told to stop after a turn stored its answer and before the
   runner returned. The stop writes nothing about the request. The next start
   finds the answer and records the request as answered, and the Keeper that
   asked has the answer once. *)
let test_a_start_settles_an_answer_stored_before_a_stop () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let module Registry = Keeper_owner_registry in
  let keeper_name = "shutdown-stored-answer" and asker = "shutdown-asker" in
  let config = answer_workspace base_path [ keeper_name; asker ] in
  let owner_ok = function Ok value -> value | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let id = op_id "op-shutdown-stored-answer" in
  let stored, signal_stored = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name ~claim =
    ignore (Option.get (owner_ok (claim ())) : Keeper_chat_operation.t);
    Eio.Promise.resolve signal_stored (store_answer ~base_path ~keeper_name id);
    Eio.Fiber.await_cancel () in
  let start ~sw operation_runner =
    Registry.install_from_store ~sw ~operation_runner config
    |> Result.map_error Registry.install_error_to_string |> Result.get_ok |> ignore in
  let source = Keeper_chat_operation_payload.source_to_json
    ~submitted_by:asker ~thread_id:("keeper:" ^ keeper_name)
    ~continuation_channel:(Keeper_continuation_channel.keeper ~keeper_name:asker |> Result.get_ok)
    ~surface:Surface_ref.Agent
    ~channel:"agent" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None
    ~extra_mentions:[] ~sender_keeper:(Keeper_identity.Keeper_id.of_string asker)
    ~user_row_origin:Keeper_chat_store.Needs_append |> Result.get_ok in
  let outcome_ref = Eio.Switch.run (fun sw ->
    start ~sw
      (Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true); execute
        ; on_execution_settled = Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path
        ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
        ; on_queued_operation_cancelled = Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path });
    let owner = Registry.get ~base_path ~keeper_name
      |> Result.map_error Registry.lookup_error_to_string |> Result.get_ok in
    Keeper_owner.submit_operation owner ~operation_id:id ~source
      ~input:(`Assoc ["message", `String "answer me"])
    |> owner_ok |> ignore;
    let outcome_ref = Eio.Promise.await stored in
    (match Registry.begin_stopping_all ~base_path with
     | Ok [Ok (); Ok ()] -> ()
     | Ok _ -> fail "shutdown did not join both Owners successfully"
     | Error error -> fail (Registry.lookup_error_to_string error));
    outcome_ref) in
  with_operations config ~keeper_name (fun store ->
    match (Option.get (store_ok (Keeper_chat_operation_store.get store id))).state with
    | Keeper_chat_operation.Running _ -> ()
    | state -> fail ("the stop settled the request as " ^ Keeper_chat_operation.state_to_string state));
  Eio.Switch.run (fun sw -> start ~sw None);
  check_answered config ~base_path ~keeper_name id ~outcome_ref;
  let answers =
    Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:asker |> Result.get_ok
    |> Keeper_event_queue.to_list
    |> List.filter_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Delegate_completed { dc_terminal; _ } -> Some dc_terminal
      | _ -> None) in
  check bool "the Keeper that asked has the answer once" true
    (answers = [ Keeper_event_queue.Delegate_replied "the answer" ])

(* The process ended there instead, with no time to settle anything. The next
   start finds the answer. *)
let test_a_start_settles_a_stored_answer_as_succeeded () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let module Registry = Keeper_owner_registry in
  let keeper_name = "start-stored-answer" in
  let config = answer_workspace base_path [ keeper_name ] in
  let id = op_id "op-start-stored-answer" in
  with_operations config ~keeper_name (fun store ->
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:id
      ~source:(operation_source keeper_name) ~input:(`Assoc ["message", `String "answer me"])));
    ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.)));
  let outcome_ref = store_answer ~base_path ~keeper_name id in
  Eio.Switch.run (fun sw ->
    Registry.install_from_store ~sw ~operation_runner:None config
    |> Result.map_error Registry.install_error_to_string |> Result.get_ok |> ignore;
    (* The answer ends the operation, and its run was cut all the same. *)
    let to_string = Keeper_chat_operation.Operation_id.to_string in
    check (option string) "the start still knows which run was cut" (Some (to_string id))
      (Registry.operation_cut_off_at_start ~base_path ~keeper_name
       |> Result.map_error Registry.lookup_error_to_string |> Result.get_ok
       |> Option.map to_string));
  check_answered config ~base_path ~keeper_name id ~outcome_ref

(* A Discord answer is stored before it is sent, and a run that failed leaves
   its notice where the answer goes. Neither says that the one who asked has an
   answer, and a second run could not store one there. The start fails the
   request and does not run it again. *)
let test_a_start_does_not_run_a_request_whose_place_is_taken () =
  let module Identity = Keeper_chat_delivery_identity in
  let from_discord =
    Keeper_chat_operation_payload.source_to_json
      ~submitted_by:"gate:discord:guild-1:user-9" ~thread_id:"keeper:route"
      ~continuation_channel:(Keeper_continuation_channel.discord ~guild_id:(Some "guild-1")
        ~channel_id:"thread-7" ~parent_channel_id:(Some "channel-3") ~thread_id:(Some "thread-7")
        ~user_id:"user-9" () |> Result.get_ok)
      ~surface:(Surface_ref.Discord
        { guild_id = Some "guild-1"; channel_id = "thread-7"; channel_name = None
        ; parent_channel_id = Some "channel-3"; thread_id = Some "thread-7" })
      ~channel:"discord" ~channel_user_id:"user-9" ~channel_user_name:"User"
      ~channel_workspace_id:"guild-1" ~conversation_id:(Some "discord:guild-1:channel:thread-7")
      ~external_message_id:(Some "message-1") ~workspace_id:(Some "guild-1")
      ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> Result.get_ok in
  let store_failure_notice ~base_path ~keeper_name id =
    let request_id =
      Identity.Request_id.of_string (Keeper_chat_operation.Operation_id.to_string id) |> Result.get_ok in
    Keeper_chat_store.append_request_failure_once ~base_dir:base_path ~keeper_name
      ~delivery_key:(Identity.Operation request_id) ~content:"the run failed" ()
    |> Result.get_ok |> ignore in
  List.iter (fun (words, keeper_name, source, store_words) ->
    with_workspace @@ fun base_path ->
    Eio_main.run @@ fun env ->
    if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
    let module Registry = Keeper_owner_registry in
    let config = answer_workspace base_path [ keeper_name ] in
    let id = op_id ("op-" ^ keeper_name) in
    with_operations config ~keeper_name (fun store ->
      ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:id
        ~source ~input:(`Assoc ["message", `String "answer me"])));
      ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.)));
    store_words ~base_path ~keeper_name id;
    Eio.Switch.run (fun sw ->
      Registry.install_from_store ~sw ~operation_runner:None config
      |> Result.map_error Registry.install_error_to_string |> Result.get_ok |> ignore);
    with_operations config ~keeper_name (fun store ->
      match (Option.get (store_ok (Keeper_chat_operation_store.get store id))).state with
      | Keeper_chat_operation.Failed
          { failure = { kind = Keeper_chat_operation.Interrupted_by_restart; _ }; _ } -> ()
      | state ->
        failf "%s: the start left the request %s" words
          (Keeper_chat_operation.state_to_string state)))
    [ ( "an answer nobody knows was sent", "place-discord-answer", from_discord
      , fun ~base_path ~keeper_name id -> ignore (store_answer ~base_path ~keeper_name id) )
    ; ( "a failure notice", "place-failure-notice", operation_source "place-failure-notice"
      , store_failure_notice )
    ]

(* A stop that comes before the answer is handed over, or a write that failed,
   leaves nothing delivered: the wait ends as cancelled. *)
let test_a_stop_without_a_delivered_answer_stays_cancelled () =
  Eio_main.run @@ fun _env ->
  let module Handover = Server_keeper_chat_handover in
  let cancelled_wait prepare =
    let handover = Handover.create () in
    match
      Eio.Cancel.sub (fun context ->
        Eio.Fiber.both
          (fun () -> ignore (Handover.await handover : (unit, string) result))
          (fun () ->
            Eio.Cancel.cancel context Exit;
            prepare handover))
    with
    | () -> false
    | exception (Eio.Cancel.Cancelled _ | Exit) -> true
  in
  check bool "nothing was handed over" true (cancelled_wait ignore);
  check bool "the write failed" true
    (cancelled_wait (fun handover -> Handover.settle handover (Error "not written")))

(* A rejected failure append leaves no durable seq, and both reconnect replay
   and the live dedup key off seq membership. Broadcasting the turn's failure
   without one would put a frame on the live wire that no replay can give
   (#41687 recurrence), so settlement logs the failure and skips the turn
   frames (constitution failure_keeps_evidence). The run's end comes from the
   committed record, not the journal: it still goes out, with no position, as
   a reconnect's would. *)
let test_journal_failure_still_sends_the_record_end () =
  with_workspace @@ fun base_path ->
  let keeper_name = "unwritable-journal" and operation_id = "op-journal-failed" in
  ignore (Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id ());
  Unix.mkdir (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id) 0o700;
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:unregister @@ fun () ->
  settle ~base_path ~keeper_name (failed_operation keeper_name (op_id operation_id));
  check (list (pair string string)) "only the record's RUN_ERROR, without a position"
    [ "-", "RUN_ERROR" ] (received_frames received)

let test_transcript_failure_preserves_journal_and_live_terminal () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let module Identity = Keeper_chat_delivery_identity in
  let keeper_name = "blocked-transcript" and operation_id = "op-blocked-transcript" in
  let id = Keeper_chat_operation.Operation_id.of_string operation_id |> Result.get_ok in
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base_path "failure.sqlite3")) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
  ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:id
    ~source:(operation_source keeper_name) ~input:(`Assoc ["message", `String "accepted input"])));
  ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.));
  let operation = store_ok (Keeper_chat_operation_settlement.fail_running store ~now:42. ~operation_id:id
    ~kind:Keeper_chat_operation.Turn_cancelled ~detail:"owner shutdown" ~outcome_ref:None) in
  let transcript_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  (try Unix.mkdir (Filename.dirname transcript_path) 0o700 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Unix.mkdir transcript_path 0o700;
  let received, sink = collect_sink () in
  let unregister = Server_keeper_chat_live_sinks.register_operation_live_sink
    ~base_path ~keeper_name ~operation_id sink in
  Fun.protect ~finally:unregister @@ fun () ->
  Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path ~keeper_name
    ~claimed_operation_id:(Some id) ~operations:[operation]
    ~execution:(failed_execution "owner shutdown");
  check (list (pair string string))
    "transcript failure cannot hide the turn's failure or the run's end"
    settled_failure (received_frames received);
  let project () = Projection.persist ~base_path ~keeper_name operation in
  (match project () with
   | Ok (Projection.Projected
       {transcript=Error (Projection.Transcript_unavailable _);
        journal=Ok (Journal.Existing_terminal_error {seq=0;ts=42.;_})}) -> ()
   | _ -> fail "the pending transcript and durable journal outcomes were conflated");
  Unix.rmdir transcript_path;
  List.iter (fun () -> match project () with
    | Ok (Projection.Projected {transcript=Ok ();
        journal=Ok (Journal.Existing_terminal_error {seq=0;ts=42.;_})}) -> ()
    | _ -> fail "repair did not fill only the missing transcript projection") [(); ()];
  let key = Identity.Operation (Identity.Request_id.of_string operation_id |> Result.get_ok) in
  let rows = Keeper_chat_store.load ~base_dir:base_path ~keeper_name
    |> List.filter (fun (row : Keeper_chat_store.chat_message) -> match row.delivery_provenance with
      | Some provenance -> Identity.delivery_key_equal provenance.delivery_key key
          && Identity.transcript_slot_equal provenance.transcript_slot Identity.Settled_failure
      | None -> false) in
  check int "repair writes one settled-failure transcript" 1 (List.length rows);
  let entries = read_journal ~base_path ~keeper_name ~operation_id in
  check int "transcript recovery does not duplicate the durable terminal" 1 (List.length entries);
  let persisted = Option.get (store_ok (Keeper_chat_operation_store.get store id)) in
  check bool "recovery leaves the authoritative Failed fact unchanged" true
    (Yojson.Safe.equal (Keeper_chat_operation.to_json operation)
       (Keeper_chat_operation.to_json persisted))

(* A start that finds a failure without its end projects every retained Failed
   operation with one transcript read: an operation projected earlier is found,
   a missing one is written once, and a second pass writes nothing. *)
let test_persist_all_projects_each_failure_once () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let module Identity = Keeper_chat_delivery_identity in
  let keeper_name = "persist-all" in
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base_path "persist-all.sqlite3")) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
  let failed operation_id now =
    let id = Keeper_chat_operation.Operation_id.of_string operation_id |> Result.get_ok in
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now ~operation_id:id
      ~source:(operation_source keeper_name) ~input:(`Assoc ["message", `String operation_id])));
    ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:(now +. 1.)));
    store_ok (Keeper_chat_operation_settlement.fail_running store ~now:(now +. 2.) ~operation_id:id
      ~kind:Keeper_chat_operation.Turn_cancelled ~detail:"owner shutdown" ~outcome_ref:None) in
  let now = Unix.gettimeofday () in
  let earlier = failed "op-persist-earlier" (now -. 20.) in
  let later = failed "op-persist-later" (now -. 10.) in
  (match Projection.persist ~base_path ~keeper_name earlier with
   | Ok (Projection.Projected {transcript=Ok (); journal=Ok _}) -> ()
   | _ -> fail "the earlier failure was not projected");
  let projected () =
    Projection.persist_all ~base_path ~keeper_name [earlier; later]
    |> List.map (fun ((operation : Keeper_chat_operation.t), outcome) ->
      match outcome with
      | Ok (Projection.Projected {transcript=Ok (); journal=(None | Some (Ok _))}) ->
        Keeper_chat_operation.Operation_id.to_string operation.operation_id
      | Ok Projection.Not_failed -> fail "a Failed operation read as not failed"
      | Ok (Projection.Projected _) -> fail "a projection was refused"
      | Error error -> fail (Projection.error_to_string error)) in
  check (list string) "every failure is answered in order"
    ["op-persist-earlier"; "op-persist-later"] (projected ());
  let rows operation_id =
    let key = Identity.Operation (Identity.Request_id.of_string operation_id |> Result.get_ok) in
    Keeper_chat_store.load ~base_dir:base_path ~keeper_name
    |> List.filter (fun (row : Keeper_chat_store.chat_message) -> match row.delivery_provenance with
      | Some provenance -> Identity.delivery_key_equal provenance.delivery_key key
          && Identity.transcript_slot_equal provenance.transcript_slot Identity.Settled_failure
      | None -> false)
    |> List.length in
  check int "the earlier failure keeps one row" 1 (rows "op-persist-earlier");
  check int "the later failure gets one row" 1 (rows "op-persist-later");
  let path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  let before = In_channel.with_open_bin path In_channel.input_all in
  ignore (projected ());
  check string "a second pass writes nothing" before (In_channel.with_open_bin path In_channel.input_all);
  check int "each journal keeps one terminal" 1
    (List.length (read_journal ~base_path ~keeper_name ~operation_id:"op-persist-later"))

(* A transcript the batch cannot read fails each Failed operation's transcript
   projection, and every journal is still recorded. *)
let test_persist_all_records_journals_when_the_transcript_fails () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let keeper_name = "persist-all-blocked" in
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base_path "persist-all-blocked.sqlite3")) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
  let failed operation_id now =
    let id = Keeper_chat_operation.Operation_id.of_string operation_id |> Result.get_ok in
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now ~operation_id:id
      ~source:(operation_source keeper_name) ~input:(`Assoc ["message", `String operation_id])));
    ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:(now +. 1.)));
    store_ok (Keeper_chat_operation_settlement.fail_running store ~now:(now +. 2.) ~operation_id:id
      ~kind:Keeper_chat_operation.Turn_cancelled ~detail:"owner shutdown" ~outcome_ref:None) in
  let now = Unix.gettimeofday () in
  let first = failed "op-blocked-first" (now -. 20.) in
  let second = failed "op-blocked-second" (now -. 10.) in
  let transcript_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  (try Unix.mkdir (Filename.dirname transcript_path) 0o700 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Unix.mkdir transcript_path 0o700;
  Projection.persist_all ~base_path ~keeper_name [first; second]
  |> List.iter (fun ((operation : Keeper_chat_operation.t), outcome) ->
    let operation_id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
    match outcome with
    | Ok (Projection.Projected
        {transcript=Error (Projection.Transcript_unavailable _); journal=Some (Ok _)}) ->
      check int (operation_id ^ " keeps one journal terminal") 1
        (List.length (read_journal ~base_path ~keeper_name ~operation_id))
    | Ok _ | Error _ -> fail (operation_id ^ ": a failed transcript suppressed the journal"))

(* The transcript could not take the row, and the journal took the end all the
   same. Before the owner is returned a start leaves such a failure alone. The
   pass after ready adds the row, once. *)
let test_a_finished_failure_gets_its_missing_row_after_ready () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun _env ->
  let module Projection = Keeper_chat_failure_projection in
  let keeper_name = "row-after-ready" in
  let operation = failed_operation ~completed_at:(Unix.gettimeofday ()) keeper_name
      (op_id "op-row-after-ready") in
  let transcript = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  (try Unix.mkdir (Filename.dirname transcript) 0o700 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Unix.mkdir transcript 0o700;
  (match Projection.persist ~base_path ~keeper_name operation with
   | Ok (Projection.Projected {transcript=Error _; journal=Ok _}) -> ()
   | Ok _ | Error _ -> fail "the fixture needs a journal end without a transcript row");
  Unix.rmdir transcript;
  check int "a finished failure gets no answer before the owner is returned" 0
    (List.length (Projection.persist_all ~base_path ~keeper_name [operation]));
  check bool "and no transcript" false (Sys.file_exists transcript);
  let retry () =
    match Projection.retry_all ~base_path ~keeper_name ~still_installed:(fun () -> true)
        [operation] with
    | Projection.Retried [] -> In_channel.with_open_bin transcript In_channel.input_all
    | Projection.Retried (_ :: _) | Keeper_gone | Shutdown_reserved _ ->
      fail "the pass after ready left something out" in
  let written = retry () in
  check int "the missing row is there" 1
    (Keeper_chat_store.load ~base_dir:base_path ~keeper_name
     |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
       Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     |> List.length);
  check string "the next pass writes nothing" written (retry ())

(* A removed Keeper loses its files, and its owner keeps the list of failures.
   The pass after ready must not bring the files back: not after the removal,
   not when the removal ends between its question and its turn at the fence, and
   not while the removal holds the fence. *)
let test_the_pass_after_ready_writes_nothing_for_a_removed_keeper () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun _env ->
  let module Projection = Keeper_chat_failure_projection in
  let module Fence = Keeper_shutdown_intake_fence in
  let module Shutdown = Keeper_shutdown_types in
  let operation_id = "op-removed-keeper" in
  let retry keeper_name still_installed =
    Projection.retry_all ~base_path ~keeper_name ~still_installed
      [failed_operation ~completed_at:(Unix.gettimeofday ()) keeper_name (op_id operation_id)] in
  let check_untouched keeper_name =
    let transcript = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
    let journal = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
    check (list string) (keeper_name ^ " gets nothing back") []
      (List.filter Sys.file_exists
         [transcript; Keeper_chat_store.chat_index_path transcript; Filename.dirname journal]) in
  let check_gone keeper_name still_installed =
    (match retry keeper_name still_installed with
     | Projection.Keeper_gone -> ()
     | Retried _ | Shutdown_reserved _ -> fail (keeper_name ^ " was not gone"));
    check_untouched keeper_name in
  check_gone "removed-before" (fun () -> false);
  let questions = ref 0 in
  check_gone "removed-meanwhile" (fun () -> incr questions; !questions = 1);
  let removal = Shutdown.Operation_id.generate () in
  (match Fence.begin_shutdown ~base_path ~keeper_name:"being-removed" ~operation_id:removal with
   | Fence.Reserved _ -> ()
   | Already_reserved _ -> fail "another test holds the fence");
  (match retry "being-removed" (fun () -> true) with
   | Projection.Shutdown_reserved holder ->
     check bool "the answer names the removal" true (Shutdown.Operation_id.equal removal holder)
   | Retried _ | Keeper_gone -> fail "a Keeper being removed was written");
  check_untouched "being-removed"

(* The process died in the second run of a request, so that run wrote no row.
   The start takes the calls that ran from the journal and writes each one that
   has no row before the failure, under the execution of the batch. The other
   member holds the same events in its own journal and adds only its failure. *)
let test_a_restart_writes_the_rows_of_the_calls_that_ran () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let module Identity = Keeper_chat_delivery_identity in
  let module Transcript = Keeper_chat_store in
  let keeper_name = "restart-tool-rows" in
  let read_args = {|{"path":"lib/a.ml"}|} and edit_args = {|{"path":"lib/b.ml"}|} in
  let run run_id calls =
    Events.Run_started { run_id; thread_id = "keeper:" ^ keeper_name }
    :: List.concat
         (List.mapi
            (fun block_index (tool_call_name, snapshot, execution) ->
              let occurrence : Events.tool_stream_occurrence =
                { stream_scope = 0; provider_message_id = Some "msg_1"; block_index } in
              let tool_call_id = Some ("call-" ^ tool_call_name) in
              [ Events.Tool_call_start { occurrence; tool_call_id; tool_call_name }
              ; Events.Tool_call_args_snapshot { occurrence; tool_call_id; snapshot }
              ; Events.Tool_call_end { occurrence; tool_call_id }
              ]
              @ List.map (fun execution_id ->
                  Events.Tool_result_ready { occurrence; tool_call_id; is_error = Some false
                    ; execution_id = Ids.Execution_id.of_string execution_id })
                  (Option.to_list execution))
            calls)
  in
  let events =
    run "run-1" [ "Read", read_args, Some "exec-read" ]
    @ run "run-2" [ "Edit", edit_args, Some "exec-edit"; "Execute", "{}", None ]
  in
  let members = [ "op-cut-leader"; "op-cut-member" ] in
  let leader = Identity.Operation (Identity.Request_id.of_string "op-cut-leader" |> Result.get_ok) in
  List.iter (fun operation_id ->
    let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
    List.iteri (fun seq event -> append_event journal ~seq ~ts:1. event) events) members;
  (* The first run had saved its own row. *)
  (match Transcript.append_tool_calls_once ~base_dir:base_path ~keeper_name ~delivery_key:leader
      ~tool_calls:
        [ { Transcript.call_id = "call-Read"; call_name = "Read"; args = read_args
          ; execution_id = Some (Ids.Execution_id.of_string "exec-read") } ] () with
   | Ok (Transcript.Appended _) -> ()
   | Ok (Transcript.Already_present _) -> fail "the first run's row already existed"
   | Error detail -> fail detail);
  let start () =
    List.map (fun operation_id ->
      failed_operation ~kind:Interrupted_by_restart keeper_name (op_id operation_id)) members
    |> Projection.persist_all ~base_path ~keeper_name
    |> List.iter (function
      | _, Ok (Projection.Projected {transcript=Ok (); journal=Some (Ok _)}) -> ()
      | _ -> fail "a member of the cut request was not settled") in
  let rows () =
    Transcript.load ~base_dir:base_path ~keeper_name
    |> List.map (fun (row : Transcript.chat_message) ->
      let owner = match row.delivery_provenance with
        | Some { Identity.delivery_key; _ } ->
          if Identity.delivery_key_equal delivery_key leader then "leader " else "member "
        | None -> fail "the settlement wrote a row without a delivery" in
      match row.role with
      | Tool -> owner ^ Option.fold ~none:"no execution" ~some:Ids.Execution_id.to_string row.execution_id
                ^ " " ^ row.content
      | Request_failure -> owner ^ "failed"
      | User | Assistant | System -> fail "the settlement wrote an unexpected row") in
  let settled =
    [ "leader exec-read " ^ read_args; "leader exec-edit " ^ edit_args; "leader failed"; "member failed" ] in
  start ();
  check (list string) "each call that ran has one row, before the failure" settled (rows ());
  start ();
  check (list string) "a later start adds nothing" settled (rows ())

(* What the runs of one request leave in the conversation. Each saves one call
   and its settlement. Every run numbers its calls from zero, so under one key
   the store would refuse the later rows and the answer with them. *)
let left_by_runs runs =
  with_workspace @@ fun base_path ->
  let module Transcript = Keeper_chat_store in
  let keeper_name = "runs-again" in
  let operation_id =
    Keeper_chat_delivery_identity.Request_id.of_string "op-runs-again" |> Result.get_ok in
  List.iter (fun (run, settlement, execution_id) ->
    match Server_keeper_operation_transcript.persist ~base_dir:base_path ~keeper_name
        ~operation_id ~run ~settlement
        ~tool_calls:
          [ { Transcript.call_id = "call-read"; call_name = "Read"; args = "{}"
            ; execution_id = Some (Ids.Execution_id.of_string execution_id) } ] () with
    | Ok () -> ()
    | Error detail -> fail detail) runs;
  Transcript.load ~base_dir:base_path ~keeper_name
  |> List.map (fun (row : Transcript.chat_message) ->
    Option.fold ~none:row.content ~some:Ids.Execution_id.to_string row.execution_id)

(* A run that stalled after a call that only read keeps that call's row, and the
   request runs again from its input. *)
let test_a_request_that_runs_again_keeps_its_rows_and_answer () =
  let module Runs = Server_keeper_operation_transcript in
  let restarted first_seq = Runs.Later_run { first_seq; earlier = Runs.Stored_wait } in
  check (list string) "every run keeps its row and the answer is saved"
    [ "exec-first"; "exec-second"; "exec-third"; "the answer" ]
    (left_by_runs
       [ Runs.First_run, Runs.Runtime_deferred, "exec-first"
       ; restarted 6, Runs.Runtime_deferred, "exec-second"
       ; restarted 12, Runs.Reply "the answer", "exec-third" ])

let open_native_call () =
  let seed_checkpoint =
    Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "reopened-call" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "seed")
    |> Result.get_ok in
  let locator =
    Agent_core.Agent.execution_locator_of_yojson
      (`Assoc [ "version", `Int 1; "run_id", `String "execution-run-reopened-call" ])
    |> Result.get_ok in
  Keeper_native_call.create ~call_id:"019a0010-1000-7000-8000-000000000040"
    ~runtime_id:"native.primary"
    ~operation_digest:(Agent_core_sha256.hex "input")
    ~api:Keeper_native_call.Continue_from_checkpoint ~seed_checkpoint ~locator
  |> Result.get_ok

(* Only a request that stored a restart from its input asks the journal how its
   earlier runs ended, and only one with an open call asks it for the calls. *)
let run_of_claim ?pending ?(events = [])
    ?(trail = fun () -> Ok (Keeper_chat_tool_trail.create ())) ~native_call first_seq =
  let runs () =
    List.mapi (fun seq event -> { Journal.seq; ts = 1.; event }) events
    |> Keeper_chat_runs.of_journal |> Result.ok in
  match Server_keeper_operation_transcript.run_of_claim ~first_seq ~runs ~trail ~pending
      ~native_call with
  | Ok run -> run
  | Error detail -> fail detail

(* A run that was told of the cut can still store a restart from the input, and
   the next one starts without what it was told. *)
let test_a_stored_restart_still_tells_the_model_of_a_cut_run () =
  let started = Events.Run_started { run_id = "run"; thread_id = "keeper:" ^ keeper_name } in
  let ended = Events.Run_finished { run_id = "run" } in
  let pending =
    Keeper_direct_gate_continuation.Input_restart
      (Keeper_semantic_execution.input_restart ~attempt:1 ~earliest_start:30. |> Result.get_ok) in
  List.iter (fun (name, events, told) ->
    check bool name told
      (run_of_claim ~pending ~events ~native_call:Keeper_native_call.No_native_call
         (List.length events)
       |> Server_keeper_operation_transcript.takes_its_input_again))
    [ "no run was cut", [ started; ended ], false
    ; "a run was cut before the one that stored the restart", [ started; started; ended ], true
    ; "a cut run that never took the restart up did nothing", [ started; ended; started ], false ]

(* The end of the process can cut a request any number of times, also twice in
   the same native call. Each run saves its rows, and the last one answers. No
   run meets the rows of another. *)
let test_a_request_cut_twice_keeps_its_rows_and_answer () =
  let module Runs = Server_keeper_operation_transcript in
  List.iter (fun (goes_on_with, native_call) ->
    let claimed first_seq native_call = run_of_claim ~native_call first_seq in
    check (list string) (goes_on_with ^ ": every run keeps its row and the answer is saved")
      [ "exec-first"; "exec-second"; "exec-third"; "the answer" ]
      (left_by_runs
         [ claimed 0 Keeper_native_call.No_native_call, Runs.Runtime_deferred, "exec-first"
         ; claimed 6 native_call, Runs.Runtime_deferred, "exec-second"
         ; claimed 12 native_call, Runs.Reply "the answer", "exec-third" ]))
    [ "the call it left open", Keeper_native_call.Active (open_native_call ())
    ; "its input", Keeper_native_call.No_native_call ]

(* The person reads what the Keeper said before each approval. The answer is a
   row of its own, and a write that is repeated after a crash adds nothing. *)
let test_words_before_an_approval_leave_room_for_the_answer () =
  let module Runs = Server_keeper_operation_transcript in
  let waiting absolute_turn content =
    Runs.Words_before_waiting
      { content; turn_ref = Ids.Turn_ref.make ~trace_id:"approval-wait" ~absolute_turn } in
  let first = Runs.First_run, waiting 1 "first draft", "exec-first" in
  let reopened = run_of_claim ~native_call:(Keeper_native_call.Active (open_native_call ())) 6 in
  let restarted = Runs.Later_run { first_seq = 12; earlier = Runs.Stored_wait } in
  check (list string) "each run keeps its words and the answer is saved"
    [ "exec-first"; "first draft"; "exec-second"; "second draft"; "exec-third"; "the answer" ]
    (left_by_runs
       [ first
       ; first
       ; reopened, waiting 2 "second draft", "exec-second"
       ; restarted, Runs.Reply "the answer", "exec-third" ])

(* The journal of a run that the end of the process cut: its start, and each
   call it [opened] with the execution of its result. The next run starts at
   the number this returns. *)
let journal_of_a_cut_run ~base_path ~keeper_name ~operation opened =
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:operation () in
  let events =
    Events.Run_started { run_id = "run-cut"; thread_id = "keeper:" ^ keeper_name }
    :: List.concat
         (List.mapi
            (fun block_index (call_id, execution) ->
              let occurrence : Events.tool_stream_occurrence =
                { stream_scope = 0; provider_message_id = Some "msg_1"; block_index } in
              let tool_call_id = Some call_id in
              [ Events.Tool_call_start { occurrence; tool_call_id; tool_call_name = "Read" }
              ; Events.Tool_call_args_snapshot { occurrence; tool_call_id; snapshot = "{}" }
              ; Events.Tool_call_end { occurrence; tool_call_id }
              ; Events.Tool_result_ready
                  { occurrence; tool_call_id; is_error = Some false
                  ; execution_id = Ids.Execution_id.of_string execution }
              ])
            opened) in
  List.iteri (fun seq event -> append_event journal ~seq ~ts:1. event) events;
  List.length events

let trail_of_journal ~base_path ~keeper_name ~operation () =
  Keeper_chat_failure_projection.journal_trail ~base_path ~keeper_name ~operation_id:operation

let read_call call_id execution : Keeper_chat_store.tool_call =
  { call_id; call_name = "Read"; args = "{}"
  ; execution_id = Option.map Ids.Execution_id.of_string execution }

(* A process that dies saves no rows, and a stop saves those of the run it
   cuts. Either way the conversation of a request that is answered after a cut
   has one row for each call that had its result: the run that answers finds
   the calls of the cut run in the journal. *)
let test_an_answered_request_keeps_the_calls_of_its_cut_run () =
  let module Runs = Server_keeper_operation_transcript in
  let module Transcript = Keeper_chat_store in
  let keeper_name = "cut-then-answered" and operation = "op-cut-then-answered" in
  let operation_id = Keeper_chat_delivery_identity.Request_id.of_string operation |> Result.get_ok in
  let ok = function Ok () -> () | Error detail -> fail detail in
  let rows ~native_call ~restored ~cut_run_saved =
    with_workspace @@ fun base_path ->
    let first_seq =
      journal_of_a_cut_run ~base_path ~keeper_name ~operation [ "call-cut", "exec-cut" ] in
    let persist run settlement tool_calls =
      ok (Runs.persist ~base_dir:base_path ~keeper_name ~operation_id ~run ~settlement ~tool_calls ()) in
    if cut_run_saved then
      persist Runs.First_run Runs.Runtime_deferred [ read_call "call-cut" (Some "exec-cut") ];
    let start first_seq =
      let run =
        run_of_claim ~trail:(trail_of_journal ~base_path ~keeper_name ~operation) ~native_call
          first_seq in
      ok (Runs.keep_calls_of_cut_runs ~base_dir:base_path ~keeper_name ~operation_id ~run ());
      run in
    (* This one is cut before it does anything. *)
    ignore (start first_seq : Runs.run);
    persist (start (first_seq + 1)) (Runs.Reply "the answer")
      (restored @ [ read_call "call-new" (Some "exec-new") ]);
    Transcript.load ~base_dir:base_path ~keeper_name
    |> List.map (fun (row : Transcript.chat_message) ->
      Option.fold ~none:row.content ~some:Ids.Execution_id.to_string row.execution_id) in
  List.iter (fun cut_run_saved ->
    List.iter (fun (goes_on_with, native_call, restored) ->
      check (list string)
        (Printf.sprintf "%s, rows of the cut run saved: %b" goes_on_with cut_run_saved)
        [ "exec-cut"; "exec-new"; "the answer" ] (rows ~native_call ~restored ~cut_run_saved))
      [ ( "the call it left open", Keeper_native_call.Active (open_native_call ())
        , [ read_call "call-cut" None ] )
      ; "its input", Keeper_native_call.No_native_call, [] ])
    [ false; true ]

(* A cut request that a person cancels in the queue has no later run. The
   messages of a batch hold the calls of their shared run in a journal each, and
   a call still gets one row. *)
let test_a_cancelled_request_keeps_the_calls_of_its_cut_run () =
  with_workspace @@ fun base_path ->
  let module Transcript = Keeper_chat_store in
  let keeper_name = "cut-then-cancelled" in
  let journal operation opened =
    ignore (journal_of_a_cut_run ~base_path ~keeper_name ~operation opened : int) in
  let shared = "call-shared", "exec-shared" in
  journal "op-cancelled-a" [ shared ];
  journal "op-cancelled-b" [ "call-alone", "exec-alone"; shared ];
  let cancel () =
    Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path ~keeper_name
      ~operations:
        (List.map (fun id ->
           operation_record keeper_name (op_id id) (Cancelled { completed_at = 44. }))
           [ "op-cancelled-a"; "op-cancelled-b"; "op-cancelled-never-ran" ]) in
  let rows () =
    Transcript.load ~base_dir:base_path ~keeper_name
    |> List.map (fun (row : Transcript.chat_message) ->
      Option.fold ~none:row.content ~some:Ids.Execution_id.to_string row.execution_id) in
  cancel ();
  check (list string) "each call that ran has one row" [ "exec-shared"; "exec-alone" ] (rows ());
  cancel ();
  check (list string) "cancelling again adds nothing" [ "exec-shared"; "exec-alone" ] (rows ())

(* The process died after a tool answered, and the next start opened the native
   call again. That run restores the call of the cut turn without its execution,
   runs one more, and a person stops it. The settlement reads the journal, which
   names the execution of the restored call. After the claim the journal can stop
   being readable, until the settlement or for good. *)
type journal_after_the_claim =
  | Readable
  | Readable_again_at_the_settlement
  | Never_readable_again

let rows_of_a_stopped_reopened_run ?(journal = Readable) ~opened ~first_run_saved () =
  with_workspace @@ fun base_path ->
  let module Runs = Server_keeper_operation_transcript in
  let module Transcript = Keeper_chat_store in
  let module Projection = Keeper_chat_failure_projection in
  let keeper_name = "reopened-then-stopped" and operation = "op-reopened-then-stopped" in
  let operation_id = Keeper_chat_delivery_identity.Request_id.of_string operation |> Result.get_ok in
  let first_seq = journal_of_a_cut_run ~base_path ~keeper_name ~operation opened in
  let save run tool_calls =
    match Runs.persist ~base_dir:base_path ~keeper_name ~operation_id ~run
        ~settlement:Runs.Runtime_deferred ~tool_calls () with
    | Ok () -> ()
    | Error detail -> fail detail in
  if first_run_saved then
    save Runs.First_run
      (List.map (fun (call_id, execution) -> read_call call_id (Some execution)) opened);
  let reopened =
    run_of_claim ~trail:(trail_of_journal ~base_path ~keeper_name ~operation)
      ~native_call:(Keeper_native_call.Active (open_native_call ())) first_seq in
  let journal_path =
    Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id:operation in
  let journal_rows = In_channel.with_open_bin journal_path In_channel.input_all in
  let write_journal rows =
    Out_channel.with_open_bin journal_path (fun channel -> output_string channel rows) in
  (match journal with
   | Readable -> ()
   | Readable_again_at_the_settlement | Never_readable_again -> write_journal "not an event\n");
  let calls = [ read_call "call-cut" None; read_call "call-new" (Some "exec-new") ] in
  save reopened calls;
  (* The same write again, as a stop after a saved answer makes it. *)
  save reopened calls;
  let committed =
    match Runs.committed_tool_events ~base_dir:base_path ~keeper_name ~operation_id ~run:reopened
        calls with
    | Ok events ->
      List.map (function
        | Events.Tool_transcript_committed { execution_id; _ } ->
          Ids.Execution_id.to_string execution_id
        | _ -> fail "a commit event of another kind") events
    | Error detail -> fail detail in
  (match journal with
   | Readable | Never_readable_again -> ()
   | Readable_again_at_the_settlement -> write_journal journal_rows);
  (match
     journal, Projection.persist ~base_path ~keeper_name (failed_operation keeper_name (op_id operation))
   with
   | ( (Readable | Readable_again_at_the_settlement)
     , Ok (Projection.Projected { transcript = Ok (); journal = Ok _ }) )
   | Never_readable_again, Ok (Projection.Projected { transcript = Ok (); journal = Error _ }) -> ()
   | _, (Ok _ | Error _) -> fail "the stopped run was not settled");
  let rows =
    Transcript.load ~base_dir:base_path ~keeper_name
    |> List.map (fun (row : Transcript.chat_message) ->
      match row.role with
      | Tool -> Option.fold ~none:"no execution" ~some:Ids.Execution_id.to_string row.execution_id
      | Request_failure -> "failed"
      | User | Assistant | System -> fail "the stopped run wrote an unexpected row") in
  committed, rows

let test_a_stopped_reopened_run_writes_each_call_once () =
  let check_rows name ~committed ~rows found =
    check (pair (list string) (list string)) name (committed, rows) found in
  let opened = [ "call-cut", "exec-cut" ] in
  check_rows "the restored call has the execution of its result, and one row"
    ~committed:[ "exec-cut"; "exec-new" ] ~rows:[ "exec-cut"; "exec-new"; "failed" ]
    (rows_of_a_stopped_reopened_run ~opened ~first_run_saved:false ());
  check_rows "a call that the cut run saved gets no second row"
    ~committed:[ "exec-new" ] ~rows:[ "exec-cut"; "exec-new"; "failed" ]
    (rows_of_a_stopped_reopened_run ~opened ~first_run_saved:true ())

(* The journal could be read when the run was claimed and not when it saved its
   calls. *)
let test_a_reopened_run_names_its_calls_without_a_second_read () =
  let opened = [ "call-cut", "exec-cut" ] in
  List.iter (fun (when_read, journal) ->
    List.iter (fun (first_run_saved, committed) ->
      check (pair (list string) (list string))
        (Printf.sprintf "%s, rows of the cut run saved: %b" when_read first_run_saved)
        (committed, [ "exec-cut"; "exec-new"; "failed" ])
        (rows_of_a_stopped_reopened_run ~journal ~opened ~first_run_saved ()))
      [ false, [ "exec-cut"; "exec-new" ]; true, [ "exec-new" ] ])
    [ "the settlement can read the journal again", Readable_again_at_the_settlement
    ; "nobody can read the journal again", Never_readable_again ]

(* Retention removes the journal of an old failure. A start leaves it removed: a
   new file with one error line would read as a request whose tool rows are
   lost. A recent failure that has no journal still gets one. *)
let test_a_start_leaves_a_pruned_journal_removed () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let keeper_name = "pruned-journal" in
  let now = Unix.gettimeofday () in
  let window = Masc_time_constants.days_to_seconds
      (Env_config_runtime_services.Maintenance.jsonl_retention_days ()) in
  let failed operation_id completed_at =
    failed_operation ~completed_at keeper_name (op_id operation_id) in
  (match Projection.persist_all ~base_path ~keeper_name
      [ failed "op-pruned" (now -. window -. Masc_time_constants.hour)
      ; failed "op-recent" (now -. Masc_time_constants.hour) ] with
   | [ _, Ok (Projection.Projected {transcript=Ok (); journal=None})
     ; _, Ok (Projection.Projected {transcript=Ok (); journal=Some (Ok _)}) ] -> ()
   | _ -> fail "the start did not tell a pruned journal from one never written");
  check bool "nothing is written for the pruned journal" false
    (Sys.file_exists
       (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id:"op-pruned"));
  check int "the recent failure has its terminal" 1
    (List.length (read_journal ~base_path ~keeper_name ~operation_id:"op-recent"))

(* Every settlement path without a live stream ends the journal through
   [record_terminal_error], so the helper itself carries the guarantees: one
   terminal per failure, never a second one, and a finished earlier segment
   does not stand in for it. *)
let test_record_terminal_error_writes_once () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-once" and operation_id = "op-terminal-once" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let append seq event =
    match Journal.append_result journal ~seq ~ts:1.0 event with
    | Ok () -> ()
    | Error detail -> fail detail in
  append 0 (Events.Run_started { run_id = "run-1"; thread_id = "keeper:terminal-once" });
  append 1 (Events.Run_finished { run_id = "run-1" });
  append 2 (Events.Run_started { run_id = "run-2"; thread_id = "keeper:terminal-once" });
  (match Journal.record_terminal_error journal ~ts:2.0 ~message:"first cause" with
   | Ok (Journal.Recorded_terminal_error { seq; _ }) ->
     check int "appended after the unfinished segment" 3 seq
   | Ok (Journal.Existing_terminal_error _) ->
     fail "an earlier Run_finished stood in for this failure"
   | Error detail -> fail detail);
  (match Journal.record_terminal_error journal ~ts:3.0 ~message:"second cause" with
   | Ok (Journal.Existing_terminal_error { seq; message; _ }) ->
     check int "the first terminal is reported" 3 seq;
     check string "with the cause it recorded" "first cause" message
   | Ok (Journal.Recorded_terminal_error _) -> fail "a second terminal was appended"
   | Error detail -> fail detail);
  check int "one terminal in the journal" 1
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id)))

(* A restart can cut an append between its write and its newline. The terminal
   still has to land: the next sequence comes from the complete rows, and the
   append cuts the fragment before it writes. *)
let test_record_terminal_error_cuts_a_torn_tail () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-torn" and operation_id = "op-terminal-torn" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let append seq event =
    match Journal.append_result journal ~seq ~ts:1.0 event with
    | Ok () -> ()
    | Error detail -> fail detail in
  append 0 (Events.Run_started { run_id = "run-torn"; thread_id = "keeper:terminal-torn" });
  append 1 (Events.Text_delta {text="partial"; response=Server_text});
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  let oc = open_out_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path in
  output_string oc "{\"v\":2,\"seq\":2,\"ts\":1.5,\"event\":{\"type\":\"text_del";
  close_out oc;
  (match Journal.record_terminal_error journal ~ts:2.0 ~message:"cut by restart" with
   | Ok (Journal.Recorded_terminal_error { seq; _ }) ->
     check int "appended after the last complete row" 2 seq
   | Ok (Journal.Existing_terminal_error _) -> fail "a torn fragment stood in for a terminal"
   | Error detail -> fail ("the torn journal refused its terminal: " ^ detail));
  let entries = read_journal ~base_path ~keeper_name ~operation_id in
  check (list int) "the fragment is gone and the rows are in order" [ 0; 1; 2 ]
    (List.map (fun (entry : Journal.journaled_event) -> entry.seq) entries);
  check int "one terminal in the journal" 1 (List.length (error_entries entries))

let test_record_terminal_error_creates_a_missing_journal () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-missing" and operation_id = "op-terminal-missing" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  (match Journal.record_terminal_error journal ~ts:1.0 ~message:"never started" with
   | Ok (Journal.Recorded_terminal_error { seq; _ }) -> check int "first row" 0 seq
   | Ok (Journal.Existing_terminal_error _) -> fail "nothing existed to report"
   | Error detail -> fail detail);
  check int "the terminal is the journal" 1
    (List.length (read_journal ~base_path ~keeper_name ~operation_id))

let test_operation_settlement_retries_and_replays_past_a_live_cursor () =
  with_workspace @@ fun base_path ->
  let keeper_name = "restart-replay" and operation_id = "op-restart-replay" in
  let id = match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Ok id -> id | Error detail -> fail detail in
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base_path "restart-replay.sqlite3")) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) (fun () ->
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:id
      ~source:(`Assoc ["kind",`String "dashboard"]) ~input:(`Assoc ["message",`String "work"])));
    ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.));
    ignore (store_ok (Keeper_chat_operation_settlement.fail_running store ~now:3. ~operation_id:id
      ~kind:Keeper_chat_operation.Interrupted_by_restart ~detail:"the run ended with the server" ~outcome_ref:None));
    let operation = Option.get (store_ok (Keeper_chat_operation_store.get store id)) in
    let settlement : Journal.operation_settlement = {operation_id=id;completed_at=3.} in
    let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
    let message = Keeper_request_failure.summary {cause=Keeper_request_failure.Server_restarted} in
    append_event journal ~seq:0 ~ts:1. (Events.Run_started {run_id="run";thread_id="keeper:restart-replay"});
    (* Identical text from an earlier segment does not identify this settlement. *)
    append_event journal ~seq:1 ~ts:2. (Events.event_error message);
    (match Journal.record_terminal_error ~segment:(Operation_settlement settlement) journal ~ts:3. ~message with
     | Ok (Recorded_terminal_error {seq=2;_}) -> ()
     | _ -> fail "restart must append its own identified terminal");
    (* Simulate restart after append success without any in-memory receipt. *)
    let reopened = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
    (match Journal.record_terminal_error ~segment:(Operation_settlement settlement) reopened ~ts:99. ~message with
     | Ok (Existing_terminal_error {seq=2;ts=3.;_}) -> ()
     | _ -> fail "retry must reuse the durable settlement marker");
    check int "retry appends no duplicate" 3 (List.length (read_journal ~base_path ~keeper_name ~operation_id));
    let suffix = Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id
      ~resume:(Server_keeper_chat_replay.From_seq 50) in
    check int "the client's live cursor is ahead of the journal" 0 (List.length suffix);
    (* The run's end comes from the record, whatever the cursor: a reconnect
       past the repaired journal still ends with it. *)
    (match Server_routes_http_keeper_stream.For_testing.operation_run_end ~keeper_name operation with
     | Some event ->
         check (option string) "the restart failure ends the run with RUN_ERROR"
           (Some "Interrupted_by_restart")
           (Option.bind (run_error_of event)
              (fun (error : Keeper_chat_wire.Keeper_chat_wire_t.run_error) -> error.code));
         let wire = Ag_ui.event_to_sse event in
         check bool "the run's end does not regress the cursor" false (String.starts_with ~prefix:"id:" wire)
     | None -> fail "a cursor beyond the repaired journal lost the run's end");
    (* A whole replay ends with the journaled failure, a turn CUSTOM: the
       run's end still follows it. *)
    (match List.rev (Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id
        ~resume:Server_keeper_chat_replay.Whole_turn) with
     | (_, last) :: _ -> check string "the replay ends at the turn's failure" turn_failed (kind last)
     | [] -> fail "the repaired journal does not replay");
    let metadata = `Assoc ["operation_id",`String operation_id;"completed_at",`Float 3.] in
    List.iter (fun (event, fields) ->
      let envelope = Journal.journaled_event_to_json {seq=0;ts=3.;event} in
      let envelope = match envelope with `Assoc base -> `Assoc (base @ fields) | _ -> assert false in
      check bool "malformed restart provenance is refused" true (Result.is_error (Journal.journaled_event_of_json envelope)))
      [ Events.event_error message, ["operation_settlement",`String "unknown"]
      ; Events.event_error message, ["operation_settlement",metadata;"operation_settlement",metadata]
      ; Events.Text_delta {text="not terminal"; response=Server_text}, ["operation_settlement",metadata] ])

let journal_past_the_tail_window = 256 * 1024 (* the tail reads 64 KiB *)

let settlement_of ~operation_id : Journal.operation_settlement =
  let id = match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Ok id -> id | Error detail -> fail detail in
  {operation_id=id;completed_at=3.}

(* A journal that ends in the terminal [segment] records. It is longer than
   the tail window, and the row before the terminal is not JSON, which a full
   read would refuse. [ask] is put to that journal: the last row alone has to
   answer it, and nothing may be written. *)
let with_terminal_behind_a_corrupt_row ~name segment ask =
  with_workspace @@ fun base_path ->
  let keeper_name = name and operation_id = "op-" ^ name in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let append seq event =
    match Journal.append_result journal ~seq ~ts:1.0 event with
    | Ok () -> ()
    | Error detail -> fail detail in
  append 0 (Events.Run_started { run_id = "run-tail"; thread_id = "keeper:" ^ name });
  let delta = String.make 200 'x' in
  let deltas = 1 + (journal_past_the_tail_window / String.length delta) in
  for seq = 1 to deltas do
    append seq (Events.Text_delta {text=delta; response=Server_text})
  done;
  let message = "cut by restart" in
  (match Journal.record_terminal_error ~segment journal ~ts:3. ~message with
   | Ok (Recorded_terminal_error {seq;_}) -> check int "terminal after the deltas" (deltas + 1) seq
   | Ok (Existing_terminal_error _) | Error _ -> fail "the first call must append");
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  let rows = In_channel.with_open_bin path In_channel.input_all
    |> String.split_on_char '\n' |> List.filter (fun line -> line <> "") in
  let terminal = List.nth rows (List.length rows - 1) in
  let before_terminal = List.filteri (fun index _ -> index < List.length rows - 1) rows in
  let corrupted = String.concat "\n" (before_terminal @ ["not json"; terminal]) ^ "\n" in
  Out_channel.with_open_gen [ Open_wronly; Open_trunc; Open_binary ] 0o600 path
    (fun oc -> Out_channel.output_string oc corrupted);
  check bool "the journal is longer than the tail window" true
    (String.length corrupted > journal_past_the_tail_window);
  (match ask journal with
   | Ok (Some (Journal.Existing_terminal_error {seq;ts;message=recorded})) ->
     check int "the recorded terminal is reported" (deltas + 1) seq;
     check (float 0.) "at its own time" 3. ts;
     check string "with its cause" message recorded
   | Ok (Some (Journal.Recorded_terminal_error _)) -> fail "a second terminal was appended"
   | Ok None -> fail "the last row was not taken for the terminal"
   | Error detail -> fail ("the tail did not answer: " ^ detail));
  check string "nothing was written" corrupted (In_channel.with_open_bin path In_channel.input_all)

(* Boot settles every retained failure again, and most journals already end
   with that settlement's terminal. *)
let test_operation_settlement_reads_its_terminal_from_the_journal_tail () =
  let name = "terminal-tail" in
  let segment = Journal.Operation_settlement (settlement_of ~operation_id:("op-" ^ name)) in
  with_terminal_behind_a_corrupt_row ~name segment (fun journal ->
    Result.map Option.some
      (Journal.record_terminal_error ~segment journal ~ts:99. ~message:"cut by restart"))

(* The Owner's settle hook asks once more without a settlement, right after
   the failure projection recorded the terminal with one. *)
let test_existing_segment_reads_a_settled_terminal_from_the_journal_tail () =
  let name = "terminal-tail-segment" in
  with_terminal_behind_a_corrupt_row ~name
    (Journal.Operation_settlement (settlement_of ~operation_id:("op-" ^ name)))
    (fun journal ->
       Result.map Option.some
         (Journal.record_terminal_error journal ~ts:99. ~message:"another cause"))

(* A reader that reconnects to a settled operation asks for its terminal and
   records nothing. *)
let test_find_operation_terminal_reads_the_journal_tail () =
  let name = "terminal-tail-find" in
  let settlement = settlement_of ~operation_id:("op-" ^ name) in
  with_terminal_behind_a_corrupt_row ~name (Journal.Operation_settlement settlement)
    (fun journal -> Journal.find_operation_terminal journal ~settlement)

(* A crash can cut an append written after the settled terminal. The terminal
   still answers [ask], as the full read answers it, and the fragment is left
   for the next append to cut. *)
let with_torn_fragment_after_the_terminal ~name ask =
  with_workspace @@ fun base_path ->
  let keeper_name = name and operation_id = "op-" ^ name in
  let settlement = settlement_of ~operation_id in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  (match Journal.record_terminal_error ~segment:(Operation_settlement settlement)
           journal ~ts:3. ~message:"cut by restart" with
   | Ok (Recorded_terminal_error {seq=0;_}) -> ()
   | Ok _ | Error _ -> fail "the first settlement must append");
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  Out_channel.with_open_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path
    (fun oc -> Out_channel.output_string oc "{\"v\":2,\"seq\":1,\"ts\":4.0,\"event\":{\"type\":\"text_del");
  let torn = In_channel.with_open_bin path In_channel.input_all in
  (match ask journal settlement with
   | Ok (Journal.Existing_terminal_error {seq=0;ts=3.;_}) -> ()
   | Ok (Journal.Existing_terminal_error _) -> fail "another row stood in for the terminal"
   | Ok (Journal.Recorded_terminal_error _) -> fail "a second terminal was appended"
   | Error detail -> fail ("the torn journal refused its terminal: " ^ detail));
  check string "nothing was written" torn (In_channel.with_open_bin path In_channel.input_all)

let test_operation_settlement_terminal_stands_before_a_torn_fragment () =
  with_torn_fragment_after_the_terminal ~name:"terminal-tail-torn" (fun journal settlement ->
    Journal.record_terminal_error ~segment:(Operation_settlement settlement)
      journal ~ts:99. ~message:"cut by restart")

let test_existing_segment_terminal_stands_before_a_torn_fragment () =
  with_torn_fragment_after_the_terminal ~name:"terminal-tail-torn-segment" (fun journal _settlement ->
    Journal.record_terminal_error journal ~ts:99. ~message:"another cause")

(* The last row is not the settlement's terminal, so the tail has no answer
   and the whole journal is read: a journal that is not there and one without
   a terminal hold none, and a row that does not decode is the read's
   error. *)
let test_find_operation_terminal_reads_the_whole_journal_without_a_terminal () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-find-whole" and operation_id = "op-terminal-find-whole" in
  let settlement = settlement_of ~operation_id in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let holds_none label =
    match Journal.find_operation_terminal journal ~settlement with
    | Ok None -> ()
    | Ok (Some _) -> fail (label ^ ": a terminal was found")
    | Error detail -> fail (label ^ ": " ^ detail) in
  holds_none "a journal that is not there";
  (match Journal.append_result journal ~seq:0 ~ts:1.0
           (Events.Run_started { run_id = "run-find"; thread_id = "keeper:" ^ keeper_name }) with
   | Ok () -> ()
   | Error detail -> fail detail);
  holds_none "a journal without a terminal";
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  Out_channel.with_open_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path
    (fun oc -> Out_channel.output_string oc "not json\n");
  match Journal.find_operation_terminal journal ~settlement with
  | Error _ -> ()
  | Ok _ -> fail "a row that is not JSON was read past"

(* The read that gives a terminal its sequence refuses rows whose sequences do
   not increase, and nothing is written. *)
let test_record_terminal_error_refuses_sequences_that_do_not_increase () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-sequences" and operation_id = "op-terminal-sequences" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  (match Journal.append_result journal ~seq:0 ~ts:1.0 Events.Agent_core_stream_ping with
   | Ok () -> ()
   | Error detail -> fail detail);
  let row seq =
    Journal.journaled_event_to_string
      ({ seq; ts = 1.0; event = Events.Agent_core_stream_ping } : Journal.journaled_event)
    ^ "\n" in
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  Out_channel.with_open_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path
    (fun oc -> Out_channel.output_string oc (row 2 ^ row 1));
  let rows = In_channel.with_open_bin path In_channel.input_all in
  (match Journal.record_terminal_error journal ~ts:9. ~message:"cut by restart" with
   | Error _ -> ()
   | Ok _ -> fail "a terminal was recorded after sequences that do not increase");
  check string "nothing was written" rows (In_channel.with_open_bin path In_channel.input_all)

(* A last row that is another settlement of the same operation does not stand
   in for this one: the tail gives no answer and the full read appends. *)
let test_operation_settlement_tail_of_another_settlement_still_appends () =
  with_workspace @@ fun base_path ->
  let keeper_name = "terminal-tail-other" and operation_id = "op-terminal-tail-other" in
  let id = match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Ok id -> id | Error detail -> fail detail in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let settle completed_at =
    Journal.record_terminal_error ~segment:(Operation_settlement {operation_id=id;completed_at})
      journal ~ts:completed_at ~message:"cut by restart" in
  (match settle 3. with
   | Ok (Recorded_terminal_error {seq=0;_}) -> ()
   | Ok _ | Error _ -> fail "the first settlement must append");
  (match settle 4. with
   | Ok (Recorded_terminal_error {seq=1;_}) -> ()
   | Ok (Existing_terminal_error _) -> fail "an earlier settlement stood in for this one"
   | Ok (Recorded_terminal_error _) | Error _ -> fail "the second settlement must append after the first");
  check int "two terminals" 2
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id)))

let ok_or_fail = function Ok v -> v | Error detail -> fail detail

let discord_channel () =
  Keeper_continuation_channel.discord ~guild_id:(Some "g-1") ~channel_id:"c-1"
    ~parent_channel_id:None ~thread_id:None ~user_id:"u-1" () |> ok_or_fail

let slack_channel () =
  Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "t-1") ~channel_id:"c-1"
    ~thread_ts:(Some "1700.001") ~user_id:"u-1" |> ok_or_fail

let telegram_channel () =
  Keeper_continuation_channel.telegram ~bot_user_id:1L ~chat_id:2L
    ~message_thread_id:None ~direct_messages_topic_id:None
    ~reply_to_message_id:None ~user_id:3L |> ok_or_fail

let imessage_channel () =
  Keeper_continuation_channel.imessage ~chat_identifier:"chat-1"
    ~chat_guid:(Some "iMessage;-;+1555") ~user_id:"u-1" |> ok_or_fail

let keeper_channel () =
  Keeper_continuation_channel.keeper ~keeper_name:"asker-keeper" |> ok_or_fail

let dashboard_channel () =
  Keeper_continuation_channel.dashboard ~thread_id:"keeper:wire-test" |> ok_or_fail

let gate_channel () =
  Keeper_continuation_channel.gate ~channel:"gate-http" ~workspace_id:None
    ~conversation_id:None ~user_id:"u-1" |> ok_or_fail

let test_projection_mode_covers_every_continuation_channel () =
  let mode_name = function
    | Server_routes_http_keeper_stream.For_testing.Adapter_projects -> "adapter"
    | Server_routes_http_keeper_stream.For_testing.Recorder_projects -> "recorder"
    | Server_routes_http_keeper_stream.For_testing.No_observer_projection -> "none"
  in
  let check_mode label expected channel =
    check string label (mode_name expected)
      (mode_name (Server_routes_http_keeper_stream.For_testing.operation_wire_projection_mode_of_channel channel))
  in
  check_mode "dashboard" Adapter_projects (dashboard_channel ());
  check_mode "gate" Adapter_projects (gate_channel ());
  check_mode "discord" Recorder_projects (discord_channel ());
  check_mode "slack" Recorder_projects (slack_channel ());
  check_mode "telegram" Recorder_projects (telegram_channel ());
  check_mode "imessage" Recorder_projects (imessage_channel ());
  check_mode "keeper" Recorder_projects (keeper_channel ());
  check_mode "unrouted" No_observer_projection
    (Keeper_continuation_channel.unrouted "missing route")

let observer_op_events ~keeper_name events =
  List.rev events
  |> List.filter_map (fun (ev : Sse.external_event) ->
       let open Yojson.Safe.Util in
       match ev.Sse.ext_payload |> member "type" |> to_string_option with
       | Some "keeper_chat_operation_event" ->
         let name = ev.Sse.ext_payload |> member "name" |> to_string_option in
         if Option.equal String.equal name (Some keeper_name)
         then Some ev.Sse.ext_payload
         else None
       | Some _ | None -> None)

(* A queue cancel ran no turn. The runner's cancel hook sends each cancelled
   member only the run's end its record builds, RUN_FINISHED cancelled
   without a position, to its live sinks and to observers, and journals
   nothing. *)
let test_a_queue_cancel_sends_each_member_its_cancelled_end () =
  with_workspace @@ fun base_path ->
  let ids = [ "op-queue-cancel-a"; "op-queue-cancel-b" ] in
  let observed = ref [] in
  let sub_id = "test-queue-cancel-observer" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id ~callback:(fun ev -> observed := ev :: !observed) ();
  let sinks =
    List.map (fun operation_id ->
      let received, sink = collect_sink () in
      ( operation_id
      , received
      , Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id
          sink ))
      ids
  in
  Fun.protect ~finally:(fun () ->
    Sse.unsubscribe_external sub_id;
    List.iter (fun (_, _, unregister) -> unregister ()) sinks)
  @@ fun () ->
  Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path ~keeper_name
    ~operations:
      (List.map (fun id ->
         operation_record keeper_name (op_id id) (Cancelled { completed_at = 44. }))
         ids);
  List.iter (fun (operation_id, received, _) ->
    check (list (pair string string))
      (operation_id ^ " hears only RUN_FINISHED, without a position")
      [ "-", "RUN_FINISHED" ] (received_frames received);
    check bool (operation_id ^ " journals nothing") false
      (Sys.file_exists (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id)))
    sinks;
  let open Yojson.Safe.Util in
  check (list (pair string string)) "observers get each member's cancelled end, in batch order"
    (List.map (fun id -> id, "cancelled") ids)
    (observer_op_events ~keeper_name !observed
     |> List.map (fun json ->
       ( json |> member "operation_id" |> to_string
       , json |> member "ag_ui_event" |> member "outcome" |> member "type" |> to_string )))

(* A turn whose process stopped wrote no end. The restart requeued its
   operation (its native call was active) and a cancel settled it in the
   queue. Every path that ends the run closes that turn's open items first,
   without positions, in the order a turn's end closes them, then sends the
   run's end: the queue-cancel hook to live sinks and observers, the
   heartbeat, and the end after a replay (RFC-agui-1-0-conformance D2
   「끊긴 item」). *)
let test_a_cancel_after_a_cut_turn_closes_its_items_first () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-cut-turn" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let occurrence : Events.tool_stream_occurrence =
    { stream_scope = 1; provider_message_id = Some "msg_1"; block_index = 1 }
  in
  List.iteri
    (fun seq event -> append_event journal ~seq ~ts:(1. +. Float.of_int seq) event)
    [ Events.Run_started
        { run_id = "keeper-operation-run-" ^ operation_id; thread_id = "keeper:" ^ keeper_name }
    ; Events.Text_delta
        { text = "Reading"
        ; response = Events.Observed_response { response_generation = 0; response_scope = 1 }
        }
    ; Events.Tool_call_start
        { occurrence; tool_call_id = Some "toolu_cat"; tool_call_name = "shell" }
    ];
  let operation =
    operation_record keeper_name (op_id operation_id) (Cancelled { completed_at = 44. })
  in
  let closing = [ "TEXT_MESSAGE_END"; "TOOL_CALL_END"; "RUN_FINISHED" ] in
  let observed = ref [] in
  let sub_id = "test-cut-turn-observer" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id ~callback:(fun ev -> observed := ev :: !observed) ();
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id; unregister ()) (fun () ->
    Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path ~keeper_name
      ~operations:[ operation ]);
  check (list (pair string string)) "live: the item ends, then the run's end, no positions"
    (List.map (fun kind -> "-", kind) closing) (received_frames received);
  let open Yojson.Safe.Util in
  check (list string) "observers: the same frames" closing
    (observer_op_events ~keeper_name !observed
     |> List.map (fun json -> kind_of_json (json |> member "ag_ui_event")));
  check bool "the item ends are not journaled" true
    (match Journal.read_journal_path_result
             (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id) with
     | Ok entries -> List.length entries = 3
     | Error _ -> false);
  let queued = ref [] in
  ignore
    (Server_routes_http_keeper_stream.keeper_chat_idle ~operation:(fun () -> Some operation)
       ~run_close:(Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name)
       ~queue_run_end:(fun close -> queued := close :: !queued)
     : Server_sse_response.idle);
  (match !queued with
   | [ { Server_keeper_chat_operation_runner.item_ends; run_end } ] ->
     check (list string) "heartbeat: the same frames" closing
       (List.map kind (item_ends @ [ run_end ]))
   | queued -> failf "the heartbeat queued %d ends" (List.length queued));
  match Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name operation with
  | None -> fail "a cancelled record has an end"
  | Some close ->
    (match Server_routes_http_keeper_stream.For_testing.keeper_chat_step ~replayed:(Hashtbl.create 1) (Run_end close) with
     | Send_last frames ->
       check (list string) "after a replay: the same frames, in one last write" closing
         (String.split_on_char '\n' frames
          |> List.filter_map (fun line ->
            if String.starts_with ~prefix:"data: " line then
              Some (kind_of_json (Yojson.Safe.from_string (String.sub line 6 (String.length line - 6))))
            else None))
     | Skip | Send _ | Stop -> fail "a run's end is the stream's last write")

(* A restart cut turn 1 inside a text and a tool call and put the operation
   back in the queue; a client that attached then got those items' starts
   from the replay. When the operation runs again, its new bus starts each
   member's live projection from the journal before the turn, so turn 2's
   Run_started closes turn 1's items live, with the frames and positions a
   replay gives (RFC-agui-1-0-conformance D2 「끊긴 item」). The fold leaves
   out what the new turn already appended. *)
let test_a_rerun_after_a_cut_turn_closes_its_items_live () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let operation_id = "op-rerun-after-cut" in
  let op_id = Keeper_chat_operation.Operation_id.of_string operation_id |> ok_or_fail in
  let run_id = "keeper-operation-run-" ^ operation_id in
  let thread_id = "keeper:" ^ keeper_name in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let occurrence : Events.tool_stream_occurrence =
    { stream_scope = 1; provider_message_id = Some "msg_1"; block_index = 1 }
  in
  List.iteri
    (fun seq event -> append_event journal ~seq ~ts:(1. +. Float.of_int seq) event)
    [ Events.Run_started { run_id; thread_id }
    ; Events.Text_delta
        { text = "Reading"
        ; response = Events.Observed_response { response_generation = 0; response_scope = 1 }
        }
    ; Events.Tool_call_start
        { occurrence; tool_call_id = Some "toolu_cat"; tool_call_name = "shell" }
    ];
  let observed = ref [] in
  let sub_id = "test-rerun-after-cut-observer" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id ~callback:(fun ev -> observed := ev :: !observed) ();
  let received, sink = collect_sink () in
  let unregister =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink
  in
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id; unregister ()) @@ fun () ->
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(discord_channel ()) ~first_seq:3 ~now:(fun () -> 10.0)
      ~journals:[ op_id, journal ] ()
  in
  Events.reader_gone events;
  Events.publish events (Events.Run_started { run_id; thread_id });
  check (list (pair string string)) "live: turn 1's items close before turn 2 starts"
    [ "3:0", "TEXT_MESSAGE_END"; "3:1", "TOOL_CALL_END"; "3:2", "masc.KEEPER_TURN_STARTED" ]
    (received_frames received);
  let wire (position, event) =
    Chat_frame_position.to_sse_id position ^ " " ^ Yojson.Safe.to_string (Ag_ui.event_to_json event)
  in
  check (list string) "live frames are the replay's, byte for byte"
    (List.map wire
       (Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id
          ~resume:(Server_keeper_chat_replay.From_seq 3)))
    (List.rev_map
       (fun (position, event) ->
          match position with
          | Some position -> wire (position, event)
          | None -> "- " ^ Yojson.Safe.to_string (Ag_ui.event_to_json event))
       !received);
  let open Yojson.Safe.Util in
  check (list string) "observers: the same frames"
    [ "TEXT_MESSAGE_END"; "TOOL_CALL_END"; "masc.KEEPER_TURN_STARTED" ]
    (observer_op_events ~keeper_name !observed
     |> List.map (fun json -> kind_of_json (json |> member "ag_ui_event")));
  match
    Journal.read_journal_path_result
      (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id)
  with
  | Error _ -> fail "the journal reads back"
  | Ok entries ->
    let turn_two_start =
      Server_keeper_chat_agui_projection.project ~seq:3 ~timestamp:10.0 ~redact_text:Fun.id
        (Server_keeper_chat_replay.projection_before ~redact_text:Fun.id ~seq:3 entries)
        (Events.Run_started { run_id; thread_id })
      |> snd |> List.map (fun (_, event) -> kind event)
    in
    check int "the journal holds turn 2's Run_started" 4 (List.length entries);
    check (list string) "a fold read after turn 2 began appending gives the same state"
      [ "TEXT_MESSAGE_END"; "TOOL_CALL_END"; "masc.KEEPER_TURN_STARTED" ] turn_two_start

(* What gathers behind one slow append becomes frames all at once, and an
   observer's queue holds [Sse.stream_capacity] of them. An observer that takes
   what it is given stays connected through a batch larger than that. *)
let test_a_large_batch_leaves_a_reading_observer_connected () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let operation_id = "op-large-batch" in
  let op_id = Keeper_chat_operation.Operation_id.of_string operation_id |> ok_or_fail in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let session_id = "observer-of-a-large-batch" in
  Masc.Mcp_session_store.touch ~id:session_id ();
  let queue =
    match
      Sse.register ~kind:Sse.Observer ~may_read:(fun _ -> true) ~on_disconnect:ignore
        ~principal:(Masc_test_deps.gate_principal "large-batch-observer") session_id
        ~last_event_id:0
    with
    | Ok (_, queue) -> queue
    | Error error -> fail (Sse.registration_error_to_string error)
  in
  Fun.protect ~finally:(fun () -> Sse.unregister session_id) @@ fun () ->
  let taken = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec take () =
      let (_ : Sse.delivery) = Sse.take_delivery queue in
      incr taken;
      take ()
    in
    take ());
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(discord_channel ()) ~first_seq:0
      ~journals:[ op_id, journal ] ()
  in
  Events.reader_gone events;
  (* Text outside an open turn has no frame. *)
  Events.publish events
    (Events.Run_started { run_id = operation_id; thread_id = "keeper:" ^ keeper_name });
  let pieces = 2 * Sse.stream_capacity in
  for _ = 1 to pieces do
    Events.publish events (Events.Text_delta { text = "x"; response = Events.Server_text })
  done;
  Events.close events;
  check bool "the observer is still connected" true (Sse.exists session_id);
  check bool "it took a frame for every piece" true (!taken >= pieces)

let test_connector_bus_streams_live_observer_events_and_redacts_secrets with_bus () =
  with_bus @@ fun ~sw ~base_path ->
  let keeper_name = "connector-live" in
  let secret = "connector-super-secret-token-999" in
  let secret_file =
    Keeper_secret_redaction.ssh_remote_token_file ~base_path ~keeper_name
  in
  Fs_compat.mkdir_p (Filename.dirname secret_file);
  Out_channel.with_open_bin secret_file (fun oc -> output_string oc (secret ^ "\n"));
  let op_str = "op-discord-live-1" in
  let op_id = Keeper_chat_operation.Operation_id.of_string op_str |> ok_or_fail in
  let journal =
    Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_str ()
  in
  let sse_received = ref [] in
  let sub_id = "test-connector-observer-live" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun ev -> sse_received := ev :: !sse_received) ();
  let sink_received = ref [] in
  let unregister_sink =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name
      ~operation_id:op_str (fun ~position ev -> sink_received := (position, ev) :: !sink_received)
  in
  Fun.protect ~finally:(fun () ->
    Sse.unsubscribe_external sub_id;
    unregister_sink ())
  @@ fun () ->
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(discord_channel ()) ~first_seq:0
      ~now:(fun () -> 100.0) ~journals:[ op_id, journal ] ()
  in
  (* Live observer projection must work even if the external adapter is absent or slow. *)
  Events.reader_gone events;
  Events.publish events
    (Events.Run_started { run_id = "run-orig"; thread_id = "keeper:" ^ keeper_name });
  Events.publish events
    (Events.Text_message_start { message_id = "msg-orig"; role = Events.Assistant });
  Events.publish events
    (Events.Agent_core_thinking_delta
       { index = 0; delta = "checking " ^ secret
       ; response = { response_generation = 0; response_scope = 1 } });
  Events.publish events
    (Events.Tool_call_start
       { occurrence = { stream_scope = 1; provider_message_id = None; block_index = 0 }
       ; tool_call_id = Some "tc-1"
       ; tool_call_name = "Read"
       });
  Events.publish events
    (Events.Text_delta { text = "answer " ^ secret; response = Events.Server_text });
  (* Connector-only block: persisted to journal, omitted from AG-UI observer stream. *)
  Events.publish events
    (Events.Status_block { kind = Keeper_chat_blocks.Continuation_checkpoint });
  Events.publish events Events.Text_message_end;
  Events.publish events (Events.Run_finished { run_id = "run-orig" });
  (* The turn's end is a CUSTOM and goes out as published. The run's end
     waits for the settlement, which knows whether delivery succeeded. *)
  let frames = observer_op_events ~keeper_name !sse_received in
  let open Yojson.Safe.Util in
  let positions =
    List.map (fun j ->
      Printf.sprintf "%d:%d" (j |> member "seq" |> to_int) (j |> member "frame_index" |> to_int))
      frames
  in
  let kinds = List.map (fun j -> kind_of_json (j |> member "ag_ui_event")) frames in
  check (list string)
    "positions: the per-turn message start (1) and the connector-only block (5) have no frame"
    [ "0:0"; "2:0"; "2:1"; "2:2"; "3:0"; "4:0"; "4:1"; "4:2"; "4:3"; "6:0"; "7:0"; "7:1" ]
    positions;
  check (list string) "AG-UI event sequence"
    [ "masc.KEEPER_TURN_STARTED"; "REASONING_START"; "REASONING_MESSAGE_START"
    ; "REASONING_MESSAGE_CONTENT"; "TOOL_CALL_START"; "REASONING_MESSAGE_END"; "REASONING_END"
    ; "TEXT_MESSAGE_START"; "TEXT_MESSAGE_CONTENT"; "TEXT_MESSAGE_END"; "TOOL_CALL_END"
    ; "masc.KEEPER_TURN_FINISHED" ]
    kinds;
  List.iter (fun frame ->
    let raw = Yojson.Safe.to_string frame in
    check bool "observer frame never leaks secret" false
      (Astring.String.is_infix ~affix:secret raw))
    frames;
  let text_frame = List.nth frames 8 in
  check string "text delta is redacted" "answer [REDACTED]"
    (text_frame |> member "ag_ui_event" |> member "delta" |> to_string);
  check int "live sink receives the same 12 projected frames" 12 (List.length !sink_received);
  List.iter (fun entry ->
    check bool "a journal row never holds the secret" false
      (Astring.String.is_infix ~affix:secret
         (Yojson.Safe.to_string (Journal.journaled_event_to_json entry))))
    (read_journal ~base_path ~keeper_name ~operation_id:op_str);
  (* Also verify Slack, Telegram, iMessage, and Keeper delegation emit live frames. *)
  List.iter (fun (label, channel) ->
    let id_str = "op-" ^ label in
    let id = Keeper_chat_operation.Operation_id.of_string id_str |> ok_or_fail in
    let j = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:id_str () in
    let before = List.length !sse_received in
    let events =
      Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
        ~continuation_channel:channel ~first_seq:0 ~now:(fun () -> 101.0)
        ~journals:[ id, j ] ()
    in
    Events.reader_gone events;
    Events.publish events (Events.Run_started { run_id = "r"; thread_id = "keeper:" ^ keeper_name });
    Events.publish events (Events.Text_delta { text = "hi"; response = Events.Server_text });
    Events.publish events (Events.Run_finished { run_id = "r" });
    (* The turn's start, the text's message start and content, then the
       message's end and the turn's end. *)
    check int (label ^ " emits 5 observer frames as the turn publishes") 5
      (List.length !sse_received - before))
    [ "slack", slack_channel ()
    ; "telegram", telegram_channel ()
    ; "imessage", imessage_channel ()
    ; "keeper", keeper_channel ()
    ]

let test_connector_bus_projects_batch_members_and_settles_interruption () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let keeper_name = "connector-batch" in
  let op_a_str = "op-slack-batch-a" and op_b_str = "op-slack-batch-b" in
  let op_a = Keeper_chat_operation.Operation_id.of_string op_a_str |> ok_or_fail in
  let op_b = Keeper_chat_operation.Operation_id.of_string op_b_str |> ok_or_fail in
  let journals =
    [ op_a, Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_a_str ()
    ; op_b, Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_b_str ()
    ]
  in
  let sse_received = ref [] in
  let sub_id = "test-connector-batch-observer" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun ev -> sse_received := ev :: !sse_received) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id) @@ fun () ->
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(slack_channel ()) ~first_seq:0
      ~now:(fun () -> 200.0) ~journals ()
  in
  Events.reader_gone events;
  Events.publish events
    (Events.Run_started { run_id = "shared-run"; thread_id = "keeper:" ^ keeper_name });
  Events.publish events
    (Events.Batch_bound { operation_id = op_a; execution_id = op_a });
  Events.publish events
    (Events.Text_delta { text = "partial"; response = Events.Server_text });
  Events.close events;
  let frames = observer_op_events ~keeper_name !sse_received in
  let open Yojson.Safe.Util in
  let frames_for op_id frames =
    List.filter (fun j -> String.equal (j |> member "operation_id" |> to_string) op_id) frames
  in
  (* The turn's start, the batch notice, the text's message start and content. *)
  check int "member A gets 4 frames" 4 (List.length (frames_for op_a_str frames));
  check int "member B gets 4 frames" 4 (List.length (frames_for op_b_str frames));
  let b_start = List.hd (frames_for op_b_str frames) in
  check string "member B's turn names its own run" ("keeper-operation-run-" ^ op_b_str)
    (b_start |> member "ag_ui_event" |> member "metadata" |> member "masc" |> member "runId"
     |> to_string);
  let b_batch = List.nth (frames_for op_b_str frames) 1 in
  check string "member B batch event names member B" op_b_str
    (b_batch |> member "ag_ui_event" |> member "value" |> member "operation_id" |> to_string);
  (* Interrupted before Run_finished: the Owner settles the whole batch, and
     each member's journaled failure closes its open message, fails its turn
     and ends its run. *)
  Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled ~base_path ~keeper_name
    ~claimed_operation_id:(Some op_a)
    ~operations:[ failed_operation keeper_name op_a; failed_operation keeper_name op_b ]
    ~execution:(failed_execution "interrupted mid-turn");
  let after_settle = observer_op_events ~keeper_name !sse_received in
  List.iter (fun op_id ->
    let settled = List.filteri (fun i _ -> i >= 4) (frames_for op_id after_settle) in
    check (list string) (op_id ^ " the message closes and the turn fails before the run's end")
      [ "TEXT_MESSAGE_END"; turn_failed; "RUN_ERROR" ]
      (List.map (fun frame -> kind_of_json (frame |> member "ag_ui_event")) settled);
    let position frame =
      match frame |> member "seq", frame |> member "frame_index" with
      | `Int seq, `Int index -> Printf.sprintf "%d:%d" seq index
      | `Null, `Null -> "-"
      | _ -> fail "an observer frame has half a position"
    in
    let replayed =
      Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id:op_id
        ~resume:Server_keeper_chat_replay.Whole_turn
    in
    check (list string) (op_id ^ " live positions are the replay's, and the run's end has none")
      ((frame_positions replayed |> List.filteri (fun i _ -> i >= List.length replayed - 2)) @ [ "-" ])
      (List.map position settled);
    check int (op_id ^ " journal records one durable error") 1
      (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id:op_id))))
    [ op_a_str; op_b_str ]

let test_dashboard_and_unrouted_buses_skip_the_recorder_projection () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let keeper_name = "no-recorder-projection" in
  let sse_received = ref [] in
  let sub_id = "test-no-recorder-projection-observer" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun ev -> sse_received := ev :: !sse_received) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id) @@ fun () ->
  List.iter (fun (label, channel) ->
    let op_str = "op-" ^ label in
    let op_id = Keeper_chat_operation.Operation_id.of_string op_str |> ok_or_fail in
    let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_str () in
    let events =
      Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
        ~continuation_channel:channel ~first_seq:0 ~now:(fun () -> 300.0)
        ~journals:[ op_id, journal ] ()
    in
    Events.reader_gone events;
    Events.publish events (Events.Run_started { run_id = "r"; thread_id = "keeper:" ^ keeper_name });
    Events.publish events (Events.Text_delta { text = "hello"; response = Events.Server_text });
    Events.close events;
    check int (label ^ " emits no observer frames from the recorder") 0
      (List.length (observer_op_events ~keeper_name !sse_received));
    check int (label ^ " still journals every event") 2
      (List.length (read_journal ~base_path ~keeper_name ~operation_id:op_str)))
    [ "dashboard", dashboard_channel ()
    ; "gate", gate_channel ()
    ; "unrouted", Keeper_continuation_channel.unrouted "missing route"
    ]

(* A prior segment can end with its own failure. Only the current publisher
   supplies the classification to the Owner, including when the observer
   resumes after seeing the first typed frame. *)
let test_classified_turn_survives_owner_settlement () =
  with_workspace @@ fun base_path ->
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let module Notice = Keeper_chat_notice in
  let keeper_name = "classified-owner" and operation_id = "op-effect-committed" in
  let id = op_id operation_id in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let started = Events.Run_started { run_id = "run"; thread_id = "keeper:" ^ keeper_name } in
  append_event journal ~seq:0 ~ts:1. started;
  append_event journal ~seq:1 ~ts:2.
    (Events.event_error ~issue:Notice.interrupted (Notice.message Notice.interrupted));
  let received, sink = collect_sink () and observed = ref [] in
  let sub_id = "test-classified-settlement" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun event -> observed := event :: !observed) ();
  let unregister = Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id sink in
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id; unregister ()) @@ fun () ->
  let owner_ok = function Ok value -> value | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let meta = Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String keeper_name; "trace_id", `String "classified-trace";
              "activation_mode", `String "manual" ]) |> ok_or_fail in
  let issue = Connector_laws.Already_done in
  let settled, resolve = Eio.Promise.create () in
  let execute ~sw ~keeper_name ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    let events = Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
        ~continuation_channel:(discord_channel ()) ~first_seq:2 ~now:(fun () -> 3.)
        ~journals:[ id, journal ] () in
    Events.reader_gone events;
    Events.publish events started;
    let detail = "private diagnostic" in
    let outcome =
      Server_keeper_chat_turn.publish_turn_failure events ~message:detail
        { kind = Transcript_persist_failed; detail; issue; turn_ref = None }
    in
    Events.close events;
    let resolve_outcome state =
      Server_keeper_chat_operation_runner.operation_execution_of_outcome
        ~operation_state:(fun () -> state)
        ~pending_continuation:(fun () -> Ok None) ~outcome ~delivery:(Error detail)
    in
    (match resolve_outcome (Error "state unavailable") with
     | Keeper_operation_runner.Operation_failed { kind = Store_unavailable; issue = Some Already_done; _ } -> ()
     | Keeper_operation_runner.Operation_failed _ | Keeper_operation_runner.Operation_succeeded _
     | Keeper_operation_runner.Operation_handed_over _ | Keeper_operation_runner.Operation_deferred ->
       fail "state read failure lost the published effect");
    resolve_outcome (Ok operation.Keeper_chat_operation.state)
  in
  let on_execution_settled ~keeper_name ~claimed_operation_id ~operations ~execution =
    Server_routes_http_keeper_stream.For_testing.on_operation_execution_settled
      ~base_path ~keeper_name ~claimed_operation_id ~operations ~execution;
    Eio.Promise.resolve resolve operations
  in
  let owner = owner_ok (Keeper_owner.start ~base_path ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_store_path:(Filename.concat base_path "operations.sqlite3")
    ~session_root:(Filename.concat base_path "traces") ~now:(fun () -> 4.)
    ~operation_runner:(Some Keeper_operation_runner.{ ready = (fun ~keeper_name:_ -> true); execute; on_execution_settled
      ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
      ; on_queued_operation_cancelled = Server_routes_http_keeper_stream.For_testing.on_queued_operation_cancelled ~base_path })
    ~keeper_name ~initial_meta:(Some meta)) in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:id ~source:(operation_source keeper_name)
    ~input:(`Assoc [ "message", `String "perform the action" ])));
  let operations = Eio.Promise.await settled in
  (match operations with
   | [ { Keeper_chat_operation.state = Failed { failure = { issue = Some Already_done; _ }; _ }; _ } ] -> ()
   | _ -> fail "the accepted operation lost the publisher's evidence");
  let failures frames =
    let open Yojson.Safe.Util in
    List.filter_map (fun json ->
      if String.equal (kind_of_json json) turn_failed then
        let value = json |> member "value" in
        Some (value |> member "code" |> to_string, value |> member "message" |> to_string)
      else None) frames
  in
  let committed = "effect_committed", Notice.message issue in
  let both = [ committed; committed ] in
  let check_frames = check (list (pair string string)) in
  check_frames "live sink preserves both error classifications" both
    (failures (List.rev_map (fun (_, event) -> Ag_ui.event_to_json event) !received));
  check_frames "the observer sees the same public failures" both
    (failures (List.map (Yojson.Safe.Util.member "ag_ui_event") (observer_op_events ~keeper_name !observed)));
  let replay resume = Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id ~resume
    |> List.map (fun (_, event) -> Ag_ui.event_to_json event) |> failures in
  check_frames "whole replay keeps distinct segments"
    (("interrupted", Notice.message Notice.interrupted) :: both) (replay Whole_turn);
  check_frames "the next frame after the typed failure still reports the committed action"
    [ committed ] (replay (From_seq 5));
  ignore (Keeper_chat_failure_projection.persist_all ~base_path ~keeper_name operations);
  check_frames "a later recovery preserves the settled issue" [ committed ] (replay (From_seq 5))

(* The failed operation committed but the journal could not append its
   settlement. Nothing from the publisher survives the database reopen.
   An earlier untagged segment cannot be used to guess the settled issue. *)
let test_recover_classification_without_settlement () =
  with_workspace @@ fun base_path ->
  let module Projection = Keeper_chat_failure_projection in
  let keeper_name = "classified-restart" and operation_id = "op-classified-restart" in
  let id = op_id operation_id and issue = Connector_laws.Already_done in
  let expected = Keeper_chat_notice.message issue in
  let db = Filename.concat base_path "classified-restart.sqlite3" in
  let ok = function Ok v -> v | Error e -> fail (Keeper_chat_operation_store.error_to_string e) in
  let with_store open_store f =
    let store = ok (open_store ~path:db) in
    Fun.protect ~finally:(fun () -> ok (Keeper_chat_operation_store.close store)) (fun () -> f store)
  in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  append_event journal ~seq:0 ~ts:1.
    (Events.event_error ~issue:Keeper_chat_notice.interrupted "previous turn");
  let path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id in
  with_store Keeper_chat_operation_store.open_or_create (fun store ->
    ignore (ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:id ~source:(operation_source keeper_name)
      ~input:(`Assoc [ "message", `String "send once" ])));
    ignore (ok (Keeper_chat_operation_queue.claim_next store ~now:2.));
    let failed = ok (Keeper_chat_operation_settlement.fail_running ~issue store ~now:3. ~operation_id:id
      ~kind:Keeper_chat_operation.Turn_exception ~detail:"private incident" ~outcome_ref:None) in
    Unix.rename path (path ^ ".before");
    Unix.mkdir path 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename (path ^ ".before") path)
      (fun () ->
        match Projection.persist ~base_path ~keeper_name failed with
        | Ok (Projection.Projected { transcript = Ok (); journal = Error (Journal_unavailable _) }) -> ()
        | _ -> fail "the interrupted settlement must have no journal receipt"));
  let operations = with_store Keeper_chat_operation_store.open_existing (fun store -> ok (Keeper_chat_operation_store.list_failed store)) in
  let recovered = match operations with
    | [ operation ] -> operation
    | _ -> fail "expected one durable failure" in
  (match Server_routes_http_keeper_stream.For_testing.operation_run_end ~keeper_name recovered with
   | Some event ->
     let open Yojson.Safe.Util in
     check string "the run warns even without a journal" expected
       (Ag_ui.event_to_json event |> member "message" |> to_string)
   | None -> fail "the durable failure needs a run end");
  let recover () = Projection.persist_all ~base_path ~keeper_name operations in
  (match recover () with
   | [ _, Ok (Projected { transcript = Ok (); journal = Some (Ok receipt) }) ] ->
     (match receipt with
      | Journal.Recorded_terminal_error { seq = 1; _ } -> ()
      | _ -> fail "the settlement did not follow the earlier segment")
   | _ -> fail "recovery failed to restore both projections");
  (match recover () with
   | [] -> ()
   | _ :: _ -> fail "a finished failure was recovered again");
  match Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name ~operation_id
          ~resume:(Server_keeper_chat_replay.From_seq 1) with
  | [ _, event ] ->
    let open Yojson.Safe.Util in
    let value = Ag_ui.event_to_json event |> member "value" in
    check string "the new settlement carries its own classification" "effect_committed"
      (value |> member "code" |> to_string);
    check string "only public detail reaches replay" expected (value |> member "message" |> to_string)
  | _ -> fail "a resumed reader must receive exactly one failure"

let test_restart_does_not_adopt_prior_effect () =
  with_workspace @@ fun base_path ->
  let operation_id = "op-prior-committed" in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id () in
  let issue = Connector_laws.Already_done in
  append_event journal ~seq:0 ~ts:1. (Events.event_error ~issue (Keeper_chat_notice.message issue));
  let operation = failed_operation ~kind:Interrupted_by_restart keeper_name (op_id operation_id) in
  ignore (Keeper_chat_failure_projection.persist_all ~base_path ~keeper_name [ operation ]);
  match read_journal ~base_path ~keeper_name ~operation_id with
  | [ _; { event = Events.Event_error { issue; _ }; _ } ] ->
    check string "no evidence borrowed on restart" "event_error" (Keeper_chat_notice.to_wire issue)
  | _ -> fail "restart needs its own failure terminal"

let test_connector_bus_masks_internal_event_error_detail () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let keeper_name = "connector-error-mask" in
  let op_str = "op-discord-err" in
  let op_id = Keeper_chat_operation.Operation_id.of_string op_str |> ok_or_fail in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_str () in
  let sse_received = ref [] in
  let sub_id = "test-connector-error-mask" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun ev -> sse_received := ev :: !sse_received) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external sub_id) @@ fun () ->
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(discord_channel ()) ~first_seq:0 ~now:(fun () -> 400.0)
      ~journals:[ op_id, journal ] ()
  in
  Events.reader_gone events;
  Events.publish events (Events.Run_started { run_id = "r"; thread_id = "keeper:" ^ keeper_name });
  Events.publish events (Events.event_error "raw internal stacktrace with secret");
  let frames = observer_op_events ~keeper_name !sse_received in
  let open Yojson.Safe.Util in
  check (list string) "the turn starts, then fails"
    [ "masc.KEEPER_TURN_STARTED"; turn_failed ]
    (List.map (fun frame -> kind_of_json (frame |> member "ag_ui_event")) frames);
  let failure = List.nth frames 1 |> member "ag_ui_event" |> member "value" in
  check string "the failure uses the public safe copy" Events.public_error_message
    (failure |> member "message" |> to_string);
  check string "the failure carries the public code" Events.public_error_code
    (failure |> member "code" |> to_string);
  check bool "raw detail never leaks" false
    (Astring.String.is_infix ~affix:"raw internal stacktrace"
       (Yojson.Safe.to_string (List.nth frames 1)))

(* A connector turn that finished can still fail its run: delivery runs after
   the turn, and the settlement knows how it went. The turn's end goes out
   as the turn publishes it; the delivery failure the settlement journals
   follows it, then the run's RUN_ERROR from the record. *)
let test_connector_delivery_failure_ends_the_run_after_the_turn_finished () =
  with_bus_workspace @@ fun ~sw ~base_path ->
  let keeper_name = "connector-delivery-failed" in
  let op_str = "op-discord-delivery-fail" in
  let op_id = Keeper_chat_operation.Operation_id.of_string op_str |> ok_or_fail in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:op_str () in
  let sse_received = ref [] in
  let sub_id = "test-connector-delivery-fail" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
    ~callback:(fun ev -> sse_received := ev :: !sse_received) ();
  let received, sink = collect_sink () in
  let unregister_sink =
    Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name
      ~operation_id:op_str sink
  in
  Fun.protect ~finally:(fun () ->
    Sse.unsubscribe_external sub_id;
    unregister_sink ())
  @@ fun () ->
  let events =
    Server_routes_http_keeper_stream.For_testing.create_operation_event_bus ~sw ~base_path ~keeper_name
      ~continuation_channel:(discord_channel ()) ~first_seq:0 ~now:(fun () -> 500.0)
      ~journals:[ op_id, journal ] ()
  in
  Events.reader_gone events;
  Events.publish events (Events.Run_started { run_id = "r"; thread_id = "keeper:" ^ keeper_name });
  Events.publish events (Events.Text_delta { text = "answer"; response = Events.Server_text });
  Events.publish events (Events.Run_finished { run_id = "r" });
  let operation = failed_operation ~kind:Delivery_failed keeper_name op_id in
  settle ~execution:(Keeper_operation_runner.Operation_failed
      { kind = Keeper_chat_operation.Delivery_failed
      ; detail = "DISCORD_BOT_TOKEN is not configured"
      ; issue = None; outcome_ref = None
      })
    ~base_path ~keeper_name operation;
  let expected =
    [ "masc.KEEPER_TURN_STARTED"; "TEXT_MESSAGE_START"; "TEXT_MESSAGE_CONTENT"
    ; "TEXT_MESSAGE_END"; "masc.KEEPER_TURN_FINISHED"; turn_failed; "RUN_ERROR" ]
  in
  let open Yojson.Safe.Util in
  check (list string) "observers see the finished turn, then the failed delivery and the run's end"
    expected
    (List.map (fun frame -> kind_of_json (frame |> member "ag_ui_event"))
       (observer_op_events ~keeper_name !sse_received));
  check (list string) "the live sink sees the same frames" expected
    (List.map snd (received_frames received));
  (match !received with
   | (_, run_end) :: _ ->
     check (option string) "the run's end names the delivery failure" (Some "Delivery_failed")
       (Option.bind (run_error_of run_end)
          (fun (error : Keeper_chat_wire.Keeper_chat_wire_t.run_error) -> error.code))
   | [] -> fail "the live sink heard nothing");
  check int "durable journal records the failure after Run_finished" 1
    (List.length (error_entries (read_journal ~base_path ~keeper_name ~operation_id:op_str)))

let () =
  Alcotest.run "keeper_wire_terminal"
    [ ( "wire-terminal"
      , [ test_case "the record builds the run's end once settled" `Quick
            test_the_record_builds_the_run_end_once_settled
        ; test_case "projection mode covers every continuation channel" `Quick
            test_projection_mode_covers_every_continuation_channel
        ; test_case "connector bus streams live observer events and redacts secrets" `Quick
            (test_connector_bus_streams_live_observer_events_and_redacts_secrets
               with_bus_workspace)
        ; test_case "a worker masks and journals what the connector bus streams" `Quick
            (test_connector_bus_streams_live_observer_events_and_redacts_secrets
               with_bus_workspace_and_worker)
        ; test_case "a large batch leaves a reading observer connected" `Quick
            test_a_large_batch_leaves_a_reading_observer_connected
        ; test_case "connector bus projects batch members and settles interruption" `Quick
            test_connector_bus_projects_batch_members_and_settles_interruption
        ; test_case "dashboard, gate, and unrouted buses skip the recorder projection" `Quick
            test_dashboard_and_unrouted_buses_skip_the_recorder_projection
        ; test_case "classified turn survives Owner settlement and resume" `Quick
            test_classified_turn_survives_owner_settlement
        ; test_case "restart repairs a classified failure after settlement append failed" `Quick
            test_recover_classification_without_settlement
        ; test_case "restart does not adopt an earlier effect" `Quick
            test_restart_does_not_adopt_prior_effect
        ; test_case "connector bus masks internal event error detail" `Quick
            test_connector_bus_masks_internal_event_error_detail
        ; test_case "connector delivery failure ends the run after the turn finished" `Quick
            test_connector_delivery_failure_ends_the_run_after_the_turn_finished
        ; test_case "same request ID has separate Keeper wire audiences" `Quick
            test_same_request_id_keeps_keeper_wire_audiences_separate
        ; test_case "unregistering one Keeper keeps the other's sink" `Quick
            test_unregistering_one_keeper_keeps_the_others_sink
        ; test_case "same Keeper and request ID have separate runtime roots" `Quick
            test_same_keeper_and_request_id_keep_runtime_roots_separate
        ; test_case "settle sends the journaled failure, then the record's end" `Quick
            test_settle_sends_the_journaled_failure_then_the_record_end
        ; test_case "a succeeded settlement sends RUN_FINISHED" `Quick
            test_a_succeeded_settlement_sends_run_finished
        ; test_case "a handed-over settlement wakes the Keeper" `Quick
            test_a_handed_over_settlement_wakes_the_keeper
        ; test_case "a queue cancel sends each member its cancelled end" `Quick
            test_a_queue_cancel_sends_each_member_its_cancelled_end
        ; test_case "a cancel after a cut turn closes its items first" `Quick
            test_a_cancel_after_a_cut_turn_closes_its_items_first
        ; test_case "a rerun after a cut turn closes its items live" `Quick
            test_a_rerun_after_a_cut_turn_closes_its_items_live
        ; test_case "settle sends the record's end when the journal reads no frame" `Quick
            test_settle_sends_the_record_end_when_the_journal_reads_no_frame
        ; test_case "settle persists without audience" `Quick
            test_settle_persists_without_audience
        ; test_case "a sink that left hears nothing" `Quick
            test_a_sink_that_left_hears_nothing
        ; test_case "production glue settles claimed operation" `Quick
            test_production_glue_settles_claimed_operation
        ; test_case "interrupted owner replays failure without subscriber" `Quick
            test_interrupted_owner_without_subscriber_replays_failure
        ; test_case "failed continuation follows prior finished segment" `Quick
            test_failed_continuation_after_prior_finished_segment
        ; test_case "registry shutdown projects both claimed batch members" `Quick
            test_registry_shutdown_projects_every_claimed_batch_member
        ; test_case "registry shutdown keeps an answer being handed over" `Quick
            test_registry_shutdown_keeps_an_answer_being_handed_over
        ; test_case "a start settles an answer stored before a stop" `Quick
            test_a_start_settles_an_answer_stored_before_a_stop
        ; test_case "a start settles a stored answer as succeeded" `Quick
            test_a_start_settles_a_stored_answer_as_succeeded
        ; test_case "a start does not run a request whose place is taken" `Quick
            test_a_start_does_not_run_a_request_whose_place_is_taken
        ; test_case "a stop without a delivered answer stays cancelled" `Quick
            test_a_stop_without_a_delivered_answer_stays_cancelled
        ; test_case "journal failure still sends the record's end" `Quick
            test_journal_failure_still_sends_the_record_end
        ; test_case "transcript failure preserves durable and live terminal" `Quick
            test_transcript_failure_preserves_journal_and_live_terminal
        ; test_case "persist_all projects each failure once" `Quick
            test_persist_all_projects_each_failure_once
        ; test_case "persist_all records journals when the transcript fails" `Quick
            test_persist_all_records_journals_when_the_transcript_fails
        ; test_case "a finished failure gets its missing row after ready" `Quick
            test_a_finished_failure_gets_its_missing_row_after_ready
        ; test_case "the pass after ready writes nothing for a removed Keeper" `Quick
            test_the_pass_after_ready_writes_nothing_for_a_removed_keeper
        ; test_case "a restart writes the rows of the calls that ran" `Quick
            test_a_restart_writes_the_rows_of_the_calls_that_ran
        ; test_case "a request that runs again keeps its rows and its answer" `Quick
            test_a_request_that_runs_again_keeps_its_rows_and_answer
        ; test_case "words before an approval leave room for the answer" `Quick
            test_words_before_an_approval_leave_room_for_the_answer
        ; test_case "a request cut twice keeps its rows and its answer" `Quick
            test_a_request_cut_twice_keeps_its_rows_and_answer
        ; test_case "a stored restart still tells the model of a cut run" `Quick
            test_a_stored_restart_still_tells_the_model_of_a_cut_run
        ; test_case "a cancelled request keeps the calls of its cut run" `Quick
            test_a_cancelled_request_keeps_the_calls_of_its_cut_run
        ; test_case "an answered request keeps the calls of its cut run" `Quick
            test_an_answered_request_keeps_the_calls_of_its_cut_run
        ; test_case "a stopped reopened run writes each call once" `Quick
            test_a_stopped_reopened_run_writes_each_call_once
        ; test_case "a reopened run names its calls without a second read" `Quick
            test_a_reopened_run_names_its_calls_without_a_second_read
        ; test_case "a start leaves a pruned journal removed" `Quick
            test_a_start_leaves_a_pruned_journal_removed
        ; test_case "record_terminal_error writes once" `Quick
            test_record_terminal_error_writes_once
        ; test_case "record_terminal_error cuts a torn tail" `Quick
            test_record_terminal_error_cuts_a_torn_tail
        ; test_case "record_terminal_error creates a missing journal" `Quick
            test_record_terminal_error_creates_a_missing_journal
        ; test_case "durable restart settlement retries and survives a newer live cursor" `Quick
            test_operation_settlement_retries_and_replays_past_a_live_cursor
        ; test_case "settlement terminal is read from the journal tail" `Quick
            test_operation_settlement_reads_its_terminal_from_the_journal_tail
        ; test_case "a settled terminal answers a recording without a settlement from the tail" `Quick
            test_existing_segment_reads_a_settled_terminal_from_the_journal_tail
        ; test_case "find_operation_terminal reads the journal tail" `Quick
            test_find_operation_terminal_reads_the_journal_tail
        ; test_case "find_operation_terminal reads the whole journal without a terminal" `Quick
            test_find_operation_terminal_reads_the_whole_journal_without_a_terminal
        ; test_case "record_terminal_error refuses sequences that do not increase" `Quick
            test_record_terminal_error_refuses_sequences_that_do_not_increase
        ; test_case "tail of another settlement still appends" `Quick
            test_operation_settlement_tail_of_another_settlement_still_appends
        ; test_case "settled terminal stands before a torn fragment" `Quick
            test_operation_settlement_terminal_stands_before_a_torn_fragment
        ; test_case "settled terminal answers a recording without a settlement before a torn fragment" `Quick
            test_existing_segment_terminal_stands_before_a_torn_fragment
        ] )
    ]
