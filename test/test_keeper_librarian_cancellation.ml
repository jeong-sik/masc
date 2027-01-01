open Masc

module Librarian_runtime = Keeper_librarian_runtime
module Librarian = Keeper_librarian
module Runs = Exact_lane_run_registry
module Fixture = Exact_output_fixture

exception Operator_cancelled

type stage =
  | Provider
  | After_completion
  | After_failed_completion

let test_cancel ?(observer_checks = true) ?(closed_pool = false) ~base_path ~registry stage () =
  Eio_main.run @@ fun env ->
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect ~finally:(fun () -> match previous_pool with
    | None -> Domain_pool_ref.clear_for_tests ()
    | Some pool -> Domain_pool_ref.set pool) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  let keeper_id = match stage with
    | Provider -> "cancel-provider"
    | After_completion -> "cancel-after-completion"
    | After_failed_completion -> "cancel-after-failed-completion" in
  let keeper_id = if observer_checks then keeper_id else keeper_id ^ "-deferred" in
  let keeper_id = if closed_pool then keeper_id ^ "-closed-pool" else keeper_id in
  let expected_status = match stage with
    | After_completion -> "succeeded"
    | After_failed_completion -> "failed"
    | Provider -> "cancelled" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let input : Librarian.input =
    { turn_ref = Ids.Turn_ref.make ~trace_id:keeper_id ~absolute_turn:9
    ; goal_context = Librarian.No_task
    ; keeper_id = Masc_test_deps.keeper_id_fixture keeper_id
    ; keeper_instructions = "Keep both service deployment instructions."
    ; working_context = Keeper_librarian_context.empty } in
  let answer = `Assoc [ Librarian.wire_field_working_contexts, `List [] ] in
  let blocked, signal_blocked = Eio.Promise.create () in
  let block () =
    Eio.Promise.resolve signal_blocked ();
    Eio.Fiber.await_cancel () in
  let librarian = Fixture.start_server ~sw ~net ~clock
      ~on_request_before_reply:(fun () -> match stage with
        | Provider -> block ()
        | After_completion | After_failed_completion -> ())
      (Fixture.Reply (Fixture.openai_response
        (if stage = After_failed_completion then `Assoc [ "working_contexts", `String "invalid" ] else answer))) in
  let resolver = Fixture.resolver_snapshot ~source:"cancel-fixture"
    [ { Fixture.id = "cancel-librarian-fixture"; base_url = librarian.base_url } ] in
  (match Runtime_exact_output_registry.publish ~cli_runtime_ids:[]
      ~lanes:[ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Librarian
               ; enabled = true
               ; steps = Own []
               ; slot_ids = [ "cancel-librarian-fixture" ]
               ; max_output_tokens = Some 4_096
               } ] resolver with
   | Ok _ -> ()
   | Error error -> Alcotest.fail
       (Runtime_exact_output_registry.publication_error_to_string error));
  let cancel_context, set_cancel_context = Eio.Promise.create () in
  let completed_before_cancellation = ref None in
  let previous_observer = Atomic.get Runs.change_observer_fn in
  Atomic.set Runs.change_observer_fn (fun () ->
    previous_observer ();
    if (stage = After_completion || stage = After_failed_completion)
       && Option.is_none !completed_before_cancellation then
      match List.find_opt (fun (run : Runs.run) ->
        run.actor = keeper_id
        && match run.status with
          | Runs.Completed _ -> true
          | Runs.Running | Runs.Completion_persistence_failed _ -> false) (Runs.list_runs registry) with
      | None -> ()
      | Some run ->
        completed_before_cancellation := Runs.get registry ~run_id:run.run_id;
        Eio.Cancel.cancel (Eio.Promise.await cancel_context) Operator_cancelled;
        if observer_checks then Eio.Fiber.check ());
  Fun.protect ~finally:(fun () ->
    Atomic.set Runs.change_observer_fn previous_observer) @@ fun () ->
  let runtime_cancelled = ref false in
  let worker = Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun cc ->
      Eio.Promise.resolve set_cancel_context cc;
      try
        Librarian_runtime.run_best_effort ~base_path ~keepers_dir ~keeper_id input
      with Eio.Cancel.Cancelled _ as exn ->
        runtime_cancelled := true;
        raise exn)) in
  let await failure = Fixture.await_within_fixture_budget ~clock ~failure in
  let cc = await "worker did not enter its cancellation scope" cancel_context in
  (match stage with
   | Provider ->
     await "the selected HTTP request did not block" blocked;
     if closed_pool then (
       Eio.Switch.run (fun pool_sw ->
         let pool = Domain_pool.create ~sw:pool_sw ~domain_count:1
             (Eio.Stdenv.domain_mgr env) in
         Domain_pool_ref.set pool);
       let refused = try
           Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> ()); false
         with Invalid_argument _ -> true in
       Alcotest.(check bool) "fixture executor no longer accepts work" true refused);
     Eio.Cancel.cancel cc Operator_cancelled
   | After_completion | After_failed_completion -> ());
  (match await "cancelled Librarian did not return" worker with
   | Error (Eio.Cancel.Cancelled Operator_cancelled) -> ()
   | Error exn -> Alcotest.failf "wrong cancellation: %s" (Printexc.to_string exn)
   | Ok () -> Alcotest.fail "Librarian swallowed cancellation");
  Alcotest.(check bool) "the runtime itself propagated cancellation" true !runtime_cancelled;
  Alcotest.(check int) "one actual Librarian request" 1 (Fixture.post_count librarian);
  let run = match List.filter (fun (run : Runs.run) -> run.actor = keeper_id) (Runs.list_runs registry) with
    | [ run ] -> Runs.get registry ~run_id:run.run_id |> Option.get
    | _ -> Alcotest.fail "one Librarian run must be retained" in
  Alcotest.(check string) "the live registry retains the actual terminal outcome" expected_status
    (Lane_run_status.(label (fst (of_exact run.status))));
  let replayed = Runs.replay (Filename.concat base_path Runs.storage_filename) in
  let replayed_run = Runs.get replayed ~run_id:run.run_id |> Option.get in
  Alcotest.(check string) "restart retains the actual terminal outcome"
    expected_status (Lane_run_status.(label (fst (of_exact replayed_run.status))));
  Option.iter (fun completed ->
    Alcotest.(check bool) "late cancellation preserves the complete stored run" true
      (completed = replayed_run))
    !completed_before_cancellation;
  (match previous_pool with
   | None -> Domain_pool_ref.clear_for_tests ()
   | Some pool -> Domain_pool_ref.set pool)

module Lane = Keeper_memory_lane
module Seats = Llm_provider.Slot_scheduler
module Store = Keeper_chat_operation_store
module Queue = Keeper_chat_operation_queue

let ok = function Ok v -> v | Error detail -> Alcotest.fail detail
let stored = function Ok v -> v | Error e -> Alcotest.fail (Store.error_to_string e)

type storage_lock = Snapshot | Index | Pin

type replacement_case =
  | While_queued
  | Before_http
  | Still_running
  | Event_remains
  | Unreadable
  | Review_wait
  | Review_reply
  | Review_retry
  | After_review of storage_lock

let replace_waiting_writer ~clock ~keepers_dir ~keeper_id ~pin ~release ~replace lock =
  let while_held lock_path () =
    Eio.Promise.resolve release ();
    Eio.Time.with_timeout_exn clock Fixture.fixture_wait_seconds (fun () ->
      while File_lock_eio.For_testing.holders_and_waiters ~lock_path < 2 do
        Eio.Fiber.yield ()
      done);
    replace ()
  in
  match lock with
  | Snapshot | Index ->
    let path = if lock = Snapshot then Keeper_librarian_context.path ~keepers_dir ~keeper_id
      else Keeper_librarian_context_recall.path ~keepers_dir ~keeper_name:keeper_id in
    File_lock_eio.with_lock path (while_held path)
  | Pin ->
    let lock_path = pin ^ ".lock" in
    (match File_lock_eio.with_durable_lock ~lock_path (while_held lock_path) with
     | Ok () -> ()
     | Error error -> Alcotest.fail (File_lock_eio.durable_lock_error_to_string error))

let review_fixture ~sw ~net ~clock case =
  let resume, release = Eio.Promise.create () in
  let reviewer = Fixture.start_server ~sw ~net ~clock
      ~on_request_before_reply:(fun () -> Eio.Promise.await resume)
      (Fixture.Reply_with (fun index _ ->
        if case = Review_retry && index = 0 then `Service_unavailable, "{}"
        else `OK,
          {|{"model":"review","answers":{"meaning_preservation":{"type":"choice","choice":"faithful",
            "probabilities":{"faithful":1,"needs_revision":0,"insufficient_evidence":0},"confidence":1}}}|})) in
  let policy = Masc_test_deps.shipped_system_one () in
  let policy = match case with
    | While_queued | Before_http | Still_running | Event_remains | Unreadable ->
      { policy with context_review = false }
    | Review_wait | Review_reply | Review_retry | After_review _ ->
      let route : Runtime_schema.system_one_route =
        if case = Review_wait then Model_order "claude-sonnet-5"
        else
          let first =
            { Runtime_schema.endpoint = reviewer.base_url ^ "/decision"
            ; api_key_env = "CONTEXT_REVIEW_TEST_KEY"
            ; model = "review" } in
          Decision_servers (first, [ { first with model = "reserve" } ])
      in
      { policy with lane_enabled = true; context_review = true; excluded_keepers = [];
                    routes = [ Context_review, route ] }
  in
  policy, reviewer, release

let test_replacement ~base_path ~registry case () =
  let open Alcotest in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = env#net and clock = env#clock in
  Eio_context.with_test_env ~net ~clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  Fixture.with_official_client_runtimes @@ fun () ->
  let keeper_id = match case with
    | While_queued -> "replacement-waiting"
    | Before_http -> "replacement-http"
    | Still_running -> "replacement-running"
    | Event_remains -> "replacement-event"
    | Review_wait -> "replacement-review-wait"
    | Review_reply -> "replacement-review-reply"
    | Review_retry -> "replacement-review-retry"
    | After_review Snapshot -> "replacement-snapshot"
    | After_review Index -> "replacement-index"
    | After_review Pin -> "replacement-pin"
    | Unreadable -> "replacement-unreadable" in
  let base_path = Filename.concat base_path keeper_id in
  Fs_compat.mkdir_p base_path;
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect ~finally:Keeper_registry.For_testing.clear @@ fun () ->
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_id; "trace_id", `String ("trace-" ^ keeper_id)]) |> ok in
  Keeper_meta_store.replace_snapshot config meta |> ok;
  ignore (Keeper_registry.For_testing.register ~base_path keeper_id meta);
  let with_event = case = Event_remains || case = Before_http in
  let events =
    if with_event then
      Keeper_event_queue.enqueue Keeper_event_queue.empty
        { post_id = "wake"; urgency = Normal; arrived_at = 1.; payload = Bootstrap }
    else Keeper_event_queue.empty in
  let persist = Keeper_event_queue_persistence.persist ~base_path ~keeper_name:keeper_id in
  persist events;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  let pin = Filename.concat (Filename.concat (Workspace.keepers_runtime_dir config) keeper_id)
      "librarian-recall-current.json" in
  let path = Store.path_for_keeper ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
      ~keeper_name:keeper_id in
  Fs_compat.mkdir_p (Filename.dirname path);
  let store = Store.open_or_create ~path |> stored in
  Fun.protect ~finally:(fun () -> ignore (Store.close store)) @@ fun () ->
  let submit name =
    let operation_id = Keeper_chat_operation.Operation_id.of_string name |> ok in
    let result = Queue.submit store ~now:1. ~operation_id ~source:(`Assoc ["kind", `String "dashboard"])
      ~input:(`Assoc ["message", `String "check the plan"]) |> stored in
    match result with
    | Queue.Accepted op | Existing op -> operation_id, Keeper_librarian_context.source_of_chat op in
  let original, _ = submit "original" in
  ignore (Queue.claim_next store ~now:2. |> stored);
  let working_context = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name:keeper_id in
  check bool "capture reads the queues" true (working_context.unavailable = []);
  check int "the captured sources include the original question and any event"
    (if with_event then 2 else 1) (List.length working_context.sources);
  let sources = if with_event then [`String "s1"; `String "s2"] else [`String "s1"] in
  let input : Librarian.input =
    { turn_ref = Ids.Turn_ref.make ~trace_id:keeper_id ~absolute_turn:1
    ; goal_context = Librarian.No_task
    ; keeper_id = Masc_test_deps.keeper_id_fixture keeper_id
    ; keeper_instructions = "Keep the outstanding question."
    ; working_context } in
  let answer =
    `Assoc [ Librarian.wire_field_working_contexts,
      `List [`Assoc ["merge_contexts", `List []; "sources", `List sources;
                    "context", `String "The plan needs review."; "next_steps", `List []]] ] in
  let review = match case with
    | Review_wait | Review_reply | Review_retry | After_review _ -> true
    | While_queued | Before_http | Still_running | Event_remains | Unreadable -> false in
  let server = Fixture.start_server ~sw ~net ~clock
      (if review then Fixture.Reply (Fixture.openai_response answer)
       else Fixture.Reply_with (fun _ _ -> `Internal_server_error, "{}")) in
  let cli = Fixture.cli_primary_runtime in
  let http = "replacement-fixture" in
  ignore (Fixture.publish_registry ~lane_id:"librarian_exact"
    ~slot_ids:(if review || case = Before_http || case = While_queued then [http] else [])
    ~official_clients:[cli]
    (Fixture.resolver_snapshot ~source:keeper_id [{ Fixture.id = http; base_url = server.base_url }])
    : Runtime_exact_output_registry.t);
  let policy, reviewer, release = review_fixture ~sw ~net ~clock case in
  Masc_test_deps.with_process_env "CONTEXT_REVIEW_TEST_KEY" (Some "synthetic") @@ fun () ->
  Masc_test_deps.with_system_one_policy policy @@ fun () ->
  Fun.protect ~finally:Lane.For_testing.reset @@ fun () ->
  let client_ran = ref false and wrote = ref false in
  let cli_runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
    client_ran := true;
    Ok (Yojson.Safe.to_string answer) in
  Lane.init ~sw;
  let launch, begin_pass = Eio.Promise.create () in
  let next, started_next = Eio.Promise.create () in
  let retired = match case with
    | While_queued | Before_http | Review_wait | Review_reply | Review_retry | After_review _ -> true
    | Still_running | Event_remains | Unreadable -> false in
  let enqueue work = Lane.submit ~base_path ~keeper_name:keeper_id work in
  let run () =
    Eio.Promise.await launch;
    Librarian_runtime.run_best_effort ~cli_runner ~base_path ~keepers_dir ~keeper_id
      ~on_context_committed:(fun _ -> wrote := true) input in
  let replace () =
    (* The second question has identical prose but a distinct execution. *)
    if case <> Still_running then
      ignore (Keeper_chat_operation_settlement.succeed_running store ~now:3.
        ~operation_id:original ~outcome_ref:"answered" |> stored);
    let _, another = submit "another" in
    if case = Before_http then persist Keeper_event_queue.empty;
    if case = Unreadable then Sys.rename path (path ^ ".away");
    ignore (enqueue (fun () ->
      let fresh =
        if not retired then None else
        let input = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name:keeper_id in
        Some (input.unavailable = [] &&
              match input.sources with
              | [ source ] -> String.equal source.reference another.reference
              | [] | _ :: _ :: _ -> false)
      in
      Eio.Promise.resolve started_next fresh)) in
  let await_next () =
    let fresh = Fixture.await_within_fixture_budget ~clock ~failure:"successor never ran" next in
    if retired then check (option bool) "successor captured only the new question" (Some true) fresh in
  (match case with
   | While_queued | Review_wait ->
     let runtime = Runtime.get_runtime_by_id cli |> Option.get in
     let seats = Exact_lane_slots.account_scheduler runtime |> Option.get in
     let rec busy remaining f =
       if remaining = 0 then f ()
       else Seats.with_permit ~admission_class:Standard seats (fun () -> busy (remaining - 1) f)
     in
     busy (Seats.snapshot seats).max_slots (fun () ->
       ignore (enqueue run);
       Eio.Promise.resolve begin_pass ();
       Eio.Time.with_timeout_exn clock Fixture.fixture_wait_seconds (fun () ->
         while (Seats.snapshot seats).queue_length = 0 do Eio.Fiber.yield () done);
       replace ();
       await_next ();
       check int "the new pass starts before the seat frees" 0 (Seats.snapshot seats).queue_length)
   | Review_reply | Review_retry | After_review _ ->
     ignore (enqueue run);
     Eio.Promise.resolve begin_pass ();
     Fixture.await_within_fixture_budget ~clock ~failure:"review never reached the server"
       reviewer.first_request_arrived;
     (match case with
      | After_review lock ->
        replace_waiting_writer ~clock ~keepers_dir ~keeper_id ~pin ~release ~replace lock
      | Review_reply | Review_retry -> replace (); Eio.Promise.resolve release ()
      | While_queued | Review_wait | Before_http | Still_running | Event_remains | Unreadable ->
        fail "this case has no direct decision server");
     await_next ();
     check int "the sent review finishes without asking a reserve" 1 (Fixture.post_count reviewer)
   | Before_http | Still_running | Event_remains | Unreadable ->
     ignore (enqueue run);
     replace ();
     Eio.Promise.resolve begin_pass ();
     await_next ());
  check bool "only confirmed departures skip the client" (not retired) !client_ran;
  check int "only the dispatched draft reaches the provider"
    (if case = While_queued || review then 1 else 0) (Fixture.post_count server);
  let module Recall = Keeper_librarian_context_recall in
  let index = Recall.path ~keepers_dir ~keeper_name:keeper_id in
  let recall () =
    ignore (Recall.render ~base_path ~keepers_dir ~keeper_name:keeper_id () |> ok |> Option.get)
  in
  let version () = Keeper_librarian_context.read ~keepers_dir ~keeper_id |> ok
      |> Option.map Keeper_librarian_context.version in
  if retired then (
    check bool "no old draft committed" false !wrote;
    check bool "no old authority for recall to repair" true (version () = None);
    recall ();
    check bool "ordinary recall cannot republish the withdrawn draft" false (Sys.file_exists index);
    check bool "no current recall pin published" false (Sys.file_exists pin))
  else if case = Still_running then (
    let committed = version () in
    check bool "live input is stored and published" true
      (!wrote && Option.is_some committed && Sys.file_exists index && Sys.file_exists pin);
    Sys.remove index;
    recall ();
    check bool "ordinary recall repairs a damaged genuine publication" true
      (Sys.file_exists index && version () = committed));
  let history = Runs.replay (Filename.concat (Filename.dirname base_path) Runs.storage_filename) in
  let recorded r = List.filter_map (fun (v : Runs.run) ->
    if v.actor = keeper_id then Runs.get r ~run_id:v.run_id else None) (Runs.list_runs r) in
  let actual = recorded registry in
  check bool "live and replayed run agree" true (actual = recorded history);
  match actual with
  | [{ status = Runs.Completed { outcome; selected_slot; output; usage; _ }; _ }] ->
    if retired then (
      check bool "superseded pass ended without a provider failure" true (outcome = Runs.Cancelled);
      check (option string) "preserve any prior call"
        (if case = While_queued || review then Some http else None) selected_slot;
      if review then (
        let open Yojson.Safe.Util in
        check bool "preserve usage of the completed draft" true (Option.is_some usage);
        check string "the review evidence survives withdrawal"
          (if case = Review_wait || case = Review_retry then "withdrawn" else "judged")
          (member "context_review" output |> member "status" |> to_string);
        check string "withdrawal precedes the authoritative write" "not_attempted"
          (member "context_write" output |> member "status" |> to_string);
        check bool "no publication claimed" true (member "context_publication" output = `Null));
      check string "the receipt identifies a withdrawal" "sources_departed"
        Yojson.Safe.Util.(member "reason" output |> to_string))
    else (
      check bool "a newer wake alone cannot retire a question" true (outcome = Runs.Succeeded);
      if case = Still_running then check string "publication recorded" "published"
        Yojson.Safe.Util.(member "context_publication" output |> to_string))
  | _ -> fail "expected a completed working-context run"

let () =
  let base_path = Filename.temp_dir "librarian-cancellation-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let registry = Runs.create ~path:(Filename.concat base_path Runs.storage_filename) () in
    (match Runs.install_global registry with
     | Ok () -> ()
     | Error Runs.Already_installed -> Alcotest.fail "registry already installed");
    let root = match Sys.getenv_opt "DUNE_SOURCEROOT" with
      | Some root -> root | None -> Sys.getcwd () in
    Prompt_registry.set_markdown_dir (Filename.concat root "config/prompts");
    Prompt_defaults.init ();
    Alcotest.run "Librarian cancellation evidence"
      [ "working-context cancellation",
        [ Alcotest.test_case "pending provider preserves terminal evidence" `Quick
            (test_cancel ~base_path ~registry Provider)
        ; Alcotest.test_case "provider cancellation journals after shared workers exit" `Quick
            (test_cancel ~closed_pool:true ~base_path ~registry Provider)
        ; Alcotest.test_case "late notification cancellation preserves completed evidence" `Quick
            (test_cancel ~base_path ~registry After_completion)
        ; Alcotest.test_case "failed completion keeps its cancellation journal" `Quick
            (test_cancel ~base_path ~registry After_failed_completion)
        ; Alcotest.test_case "completion observer requests cancellation without checking" `Quick
            (test_cancel ~observer_checks:false ~base_path ~registry After_completion)
        ; Alcotest.test_case "failed completion observer requests cancellation without checking" `Quick
            (test_cancel ~observer_checks:false ~base_path ~registry After_failed_completion) ]
      ; "working-context replacement",
        [ Alcotest.test_case "all inputs left during account wait" `Quick
            (test_replacement ~base_path ~registry While_queued)
        ; Alcotest.test_case "inputs left before HTTP dispatch" `Quick
            (test_replacement ~base_path ~registry Before_http)
        ; Alcotest.test_case "a queued review releases its place without losing draft usage" `Quick
            (test_replacement ~base_path ~registry Review_wait)
        ; Alcotest.test_case "a late faithful review cannot publish a superseded context" `Quick
            (test_replacement ~base_path ~registry Review_reply)
        ; Alcotest.test_case "withdrawal after a review error stops the reserve server" `Quick
            (test_replacement ~base_path ~registry Review_retry)
        ; Alcotest.test_case "a question ends while its reviewed draft waits for the file" `Quick
            (test_replacement ~base_path ~registry (After_review Snapshot))
        ; Alcotest.test_case "a question ends before publication while waiting for the recall index" `Quick
            (test_replacement ~base_path ~registry (After_review Index))
        ; Alcotest.test_case "a question ends while waiting for the current recall pin" `Quick
            (test_replacement ~base_path ~registry (After_review Pin))
        ; Alcotest.test_case "the captured question still runs" `Quick
            (test_replacement ~base_path ~registry Still_running)
        ; Alcotest.test_case "an original queue event remains after the question ends" `Quick
            (test_replacement ~base_path ~registry Event_remains)
        ; Alcotest.test_case "an unreadable queue does not settle a question" `Quick
            (test_replacement ~base_path ~registry Unreadable) ] ])
