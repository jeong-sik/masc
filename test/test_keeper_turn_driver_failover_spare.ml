open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_walk_deferral = Masc.Keeper_walk_deferral
module Keeper_turn_driver = Masc.Keeper_turn_driver

module Keeper_turn_input_limit = Masc.Keeper_turn_input_limit

(* [runtime].spare: an operator Keeper's turn walks the spare lane's candidates
   after its own. [reserve] repeats [own_b], which the walk calls once, and holds
   [spare_d], whose window is smaller than the smallest of [mine]'s, which the
   walk never calls. *)
let spare_lane_toml ~spare =
  {|
[runtime]
default = "own_a"
|} ^ spare ^ {|

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.own_b]
display-name = "Own B"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.spare_c]
display-name = "Spare C"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[providers.spare_d]
display-name = "Spare D"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:4"

[runtime.orders.own_a]
steps = [{ service = "own_a", model = "wide_model" }]

[runtime.orders.own_b]
steps = [{ service = "own_b", model = "wide_model" }]

[runtime.orders.mine]
steps = [
  { service = "own_a", model = "wide_model" },
  { service = "own_b", model = "wide_model" },
]

[runtime.orders.reserve]
steps = [
  { service = "own_b", model = "wide_model" },
  { service = "spare_c", model = "wide_model" },
  { service = "spare_d", model = "narrow_model" },
]

[runtime.services.own_a.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.own_b.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.spare_c.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.spare_d.models.narrow_model]
max-context = 100000
tools-support = true
streaming = true
|}

let runtime_toml_spare_lane = spare_lane_toml ~spare:{|spare = "reserve"|}

let spare_lane_ids = [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model"; "spare_d.narrow_model" ]

let spare_lane_candidate id =
  (Option.get (Runtime.get_runtime_by_id id)).Runtime_instance.candidate_backpressure

let with_spare_lane ?(toml = runtime_toml_spare_lane) f =
  with_runtime_config toml (fun () ->
    let reset () =
      Runtime_quota_window.reset_for_testing ();
      List.iter
        (fun id ->
           Runtime_candidate_backpressure.For_testing.reset
             ~candidate:(spare_lane_candidate id))
        spare_lane_ids
    in
    reset ();
    Fun.protect ~finally:reset f)

let spare_walk_order ~spill ~walk =
  match Keeper_walk_order.assignment_walk_order ~spill ~walk ~now:(Unix.gettimeofday ()) "mine" with
  | Error _ -> Alcotest.fail "the lane resolves"
  | Ok order -> order

let test_an_operator_walk_goes_on_into_the_spare_lane () =
  with_spare_lane (fun () ->
    let operator = spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) in
    Alcotest.(check (list string)) "own first, then the spare candidates that fit, each once"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ] operator.Keeper_walk_order.order;
    Alcotest.(check (list string)) "the declared walk carries the same candidates"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ] operator.Keeper_walk_order.declared;
    let own_only = spare_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) in
    Alcotest.(check (list string)) "a walk that keeps to its assignment has no spare"
      [ "own_a.wide_model"; "own_b.wide_model" ] own_only.Keeper_walk_order.order)

(* What the Keepers of such an order read stays with the accounts it names, also
   while every one of them rests. The other orders go on as before. *)
let test_an_order_off_the_spare_keeps_its_turns_to_itself () =
  let toml =
    runtime_toml_spare_lane
    ^ {|
[runtime.orders.apart]
spare = false
steps = [
  { service = "own_a", model = "wide_model" },
  { service = "own_b", model = "wide_model" },
]
|}
  in
  with_spare_lane ~toml (fun () ->
    let walk assignment =
      match
        Keeper_walk_order.assignment_walk_order ~spill:Runtime.Operator_keeper_spill
          ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) assignment
      with
      | Error _ -> Alcotest.fail "the lane resolves"
      | Ok walk -> walk.Keeper_walk_order.order
    in
    let own = [ "own_a.wide_model"; "own_b.wide_model" ] in
    Alcotest.(check (list string)) "its own candidates alone" own (walk "apart");
    List.iter
      (fun id ->
         Runtime_candidate_backpressure.note_rate_limit
           ~candidate:(spare_lane_candidate id) ~retry_after:(Some 3600.))
      own;
    let calls_another id = not (List.exists (String.equal id) own) in
    Alcotest.(check bool) "nobody else while they rest" false
      (List.exists calls_another (walk "apart"));
    Alcotest.(check bool) "another order goes on" true (List.exists calls_another (walk "mine")))

(* Without [runtime].spare an operator Keeper's walk is the walk it always was. *)
let test_without_a_spare_an_operator_walk_keeps_its_lane () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match
      Keeper_walk_order.assignment_walk_order ~spill:Runtime.Operator_keeper_spill
        ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "resilient"
    with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check (list string)) "the declared candidates alone"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order)

(* A failed attempt that may have had an effect holds this turn on that
   candidate: the walk calls neither its next own candidate nor a spare one.
   Both are left to the next turn. *)
let test_an_effect_fence_holds_the_walk_before_the_spare () =
  with_spare_lane (fun () ->
    let ids =
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill
         ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)).Keeper_walk_order.order
    in
    let attempts = ref [] and deferred = ref [] in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
        ~retry_deferral:(collecting_deferral Keeper_walk_deferral.Restart_cycle deferred)
        ~runtime_id:"mine" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempts := !attempts @ [ runtime_id ];
          ( Error (retryable_network_error "failed after a possible effect")
          , None
          , Masc.Keeper_provider_attempt_effect.Effect_attempted
          , Masc.Keeper_attempt_dispatch.Dispatched ))
        ids
    in
    (match result with
     | Ok _ -> Alcotest.fail "the fenced walk succeeded"
     | Error _ -> ());
    Alcotest.(check (list string)) "only the candidate that may have had an effect is called"
      [ "own_a.wide_model" ] !attempts;
    Alcotest.(check (list (list string))) "the next turn gets the others, the spare last"
      [ [ "own_b.wide_model"; "spare_c.wide_model" ] ]
      (List.map Keeper_walk_order.deferred_runtime_ids !deferred))

(* Only an operator Keeper's own turn spills: a person's Keeper turn, a guest
   walk whoever hosts it, and a one-shot walk do not. *)
let test_only_an_operator_turn_spills () =
  let spill_name owner =
    match Keeper_walk_owner.spill_of_walk_owner owner with
    | Runtime.Operator_keeper_spill -> "operator_keeper_spill"
    | Runtime.Own_assignment_only -> "own_assignment_only"
  in
  let owner =
    match Authz_types.User_id.of_string (String.make 32 'a') with
    | Ok id -> id
    | Error _ -> Alcotest.fail "fixture user_id refused"
  in
  let keeper_id =
    match Authz_types.Keeper_id.of_string "person-keeper" with
    | Ok id -> id
    | Error _ -> Alcotest.fail "fixture keeper_id refused"
  in
  Alcotest.(check string) "an operator Keeper's turn" "operator_keeper_spill"
    (spill_name (Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn));
  Alcotest.(check string) "a person's Keeper turn" "own_assignment_only"
    (spill_name
       (Keeper_walk_owner.Person_keeper_turn
          { owner
          ; keeper_id
          ; engine_name = "person-keeper"
          ; channel = Authz_types.Channel.Direct
          ; stored_scope = Authz_types.Authorization_scope.all
          ; pat = Authz_types.Pat_binding.Not_pat
          }));
  Alcotest.(check string) "a guest's turn of a person's Keeper" "own_assignment_only"
    (spill_name
       (Keeper_walk_owner.Person_keeper_guest_turn { owner; keeper_id; engine_name = "person-keeper" }));
  Alcotest.(check string) "a one-shot walk" "own_assignment_only"
    (spill_name Keeper_walk_owner.One_shot_walk)

(* The walk [run_named] takes is the one its owner allows. The assignment is an
   order of one account, which rests until a time its provider stated; the
   spare lane holds a live listener. An operator Keeper's turn goes
   on into the spare lane and is answered there; a one-shot walk on the same
   assignment waits for the stated release and never reaches the listener. *)
let spare_run_catalog =
  {|[[models]]
model_id = "wide_model"
provider_name = "own_a"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false

[[models]]
model_id = "wide_model"
provider_name = "spare_c"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
|}

let spare_run_toml ?(primary_endpoint = "http://127.0.0.1:1") ~spare_endpoint () =
  Printf.sprintf
    {|
[runtime]
default = "main"
spare = "reserve"

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = %S
max-concurrent = 1

[providers.spare_c]
display-name = "Spare C"
protocol = "openai-compatible-http"
endpoint = %S
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "own_a", model = "wide_model" }]

[runtime.orders.reserve]
steps = [{ service = "spare_c", model = "wide_model" }]

[runtime.services.own_a.models.wide_model]
max-context = 200000
tools-support = true
streaming = false

[runtime.services.spare_c.models.wide_model]
max-context = 200000
tools-support = true
streaming = false
|}
    primary_endpoint spare_endpoint

let test_a_full_http_account_passes_only_a_turn_with_a_spare () =
  let module Admission = Llm_provider.Provider_admission in
  let module Fixture = Exact_output_fixture in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server = Fixture.start_server ~sw ~net:env#net ~clock:env#clock in
  let answer value = Fixture.openai_response (`Assoc [ "answer", `String value ]) in
  let lookup =
    {|{"id":"tool","model":"fixture","choices":[{"index":0,"message":{"role":"assistant",
       "content":null,"tool_calls":[{"id":"busy-check","type":"function",
       "function":{"name":"lookup","arguments":"{}"}}]},"finish_reason":"tool_calls"}],
       "usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
  in
  let primary = server (Fixture.Replies [answer "primary"; lookup; answer "done"; answer "returned"]) in
  let spare = server (Fixture.Reply (answer "spare")) in
  with_model_catalog_content spare_run_catalog @@ fun () ->
  with_runtime_config
    (spare_run_toml ~primary_endpoint:primary.base_url ~spare_endpoint:spare.base_url ())
  @@ fun () ->
  let config =
    match Runtime.get_runtime_by_id "own_a.wide_model" with
    | Some { execution = Runtime_execution.Agent_core sealed; _ } -> Masc_test_deps.api_config sealed
    | Some { execution = (Acp _ | Claude_code _ | Codex_app_server _); _ } | None ->
      Alcotest.fail "expected the primary HTTP account"
  in
  let failures = ref [] in
  let run ?provider_config_transform ?(agent_core_tools = []) trace_id walk_owner =
    let base_path = Filename.get_temp_dir_name () in
    match Keeper_turn_driver.run_named
            ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id })
            ~raw_trace:None ~walk_owner ~runtime_id:"main" ~keeper_name:"failover-test"
            ~system_prompt:"You are the runtime failover test Keeper."
            ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
            ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
              failures := (runtime_id, dispatch, Keeper_provider_refusal.of_core_error error) :: !failures)
            ?provider_config_transform ~agent_core_tools ~goal:"answer once" ~sw ~net:env#net ()
    with
    | Ok answered -> answered.selected_runtime_id
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
  in
  let operator = Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn in
  let snapshot () =
    match Admission.snapshot_for ~config with
    | Some snapshot -> snapshot
    | None -> Alcotest.fail "no admission record for the primary account"
  in
  let rec await_queue pending =
    if (snapshot ()).queue_length = 0 then (
      if Eio.Promise.is_resolved pending then Alcotest.fail "the required request did not wait";
      Eio.Fiber.yield ();
      await_queue pending)
  in
  Eio.Time.with_timeout_exn env#clock Fixture.fixture_wait_seconds @@ fun () ->
  (* The holder cannot give back its permit before the operator gets an
     answer. An admission that waits here deadlocks the case. *)
  let waiting =
    Admission.with_admission ~config @@ fun () ->
    Alcotest.(check string) "the open spare answers" "spare_c.wide_model" (run "busy-own" operator);
    (match !failures with
     | [ "own_a.wide_model", Masc.Keeper_attempt_dispatch.Rejected_before_dispatch,
         Some (Keeper_provider_refusal.Account_busy { provider = "own_a"; _ }) ] -> ()
     | _ -> Alcotest.fail "the held account must report one local refusal");
    Alcotest.(check int) "no queued request left behind" 0 (snapshot ()).queue_length;
    Alcotest.(check int) "no dispatch to the busy account" 0 (Fixture.post_count primary);
    Alcotest.(check int) "one request to the spare" 1 (Fixture.post_count spare);
    let pending =
      Eio.Fiber.fork_promise ~sw (fun () -> run "only-own" Keeper_walk_owner.One_shot_walk)
    in
    await_queue pending;
    pending
  in
  Alcotest.(check string) "the last candidate waits for its grant" "own_a.wide_model"
    (Eio.Promise.await_exn waiting);
  (* Occupy the only slot between two generations of the same turn. The
     result of the tool must stay on this attempt, despite a free spare. *)
  let holding, signal = Eio.Promise.create () in
  let calls = ref 0 in
  let tool = Agent_core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
    (fun _ ->
      incr calls;
      let seat = Admission.take_first_seat_until
          ((), Admission.Endpoint_seats config) (Seq.return (Error ())) in
      if not (Eio.Promise.try_resolve signal seat) then
        Result.iter (fun ((), permit) -> Admission.release_seat permit) seat;
      Ok { Agent_core.Types.content = "read once"; content_blocks = None; _meta = None })
  in
  let running = Eio.Fiber.fork_promise ~sw (fun () ->
    run ~agent_core_tools:[tool] "free-own" operator) in
  (match Eio.Promise.await holding with
   | Error () -> Alcotest.fail "the model held its permit during tool execution"
   | Ok ((), seat) ->
     Fun.protect ~finally:(fun () -> Admission.release_seat seat) (fun () -> await_queue running));
  Alcotest.(check string) "the follow-up returns to the primary" "own_a.wide_model"
    (Eio.Promise.await_exn running);
  Alcotest.(check int) "the tool ran once" 1 !calls;
  Alcotest.(check int) "one single call and a two-step turn" 3 (Fixture.post_count primary);
  (* A later candidate's own admission can fail even when it looked
     callable at selection. The original request still has a viable path. *)
  let refused = ref false in
  let reject_spare (provider : Llm_provider.Provider_config.t) =
    if String.equal provider.base_url spare.base_url then (
      refused := true;
      Error (Keeper_account_refusal.core_error Keeper_account_refusal.Account_home_unusable))
    else Ok provider
  in
  let returned =
    Admission.with_admission ~config @@ fun () ->
    let pending = Eio.Fiber.fork_promise ~sw (fun () ->
        run ~provider_config_transform:reject_spare "unavailable-spare" operator) in
    await_queue pending;
    Alcotest.(check bool) "the alternative was tried before waiting" true !refused;
    pending
  in
  Alcotest.(check string) "the original account was not lost" "own_a.wide_model"
    (Eio.Promise.await_exn returned);
  Alcotest.(check int) "the returned request was sent once" 4 (Fixture.post_count primary);
  Alcotest.(check int) "no second dispatch to the spare" 1 (Fixture.post_count spare);
  Alcotest.(check int) "all permits returned" 0 (snapshot ()).active
;;

(* Long enough that the rest written below does not end during the case. *)
let spare_run_rest_s = 3600.0

let test_run_named_spills_only_for_an_operator_turn () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc [ "answer", `String "spare" ])))
  in
  with_model_catalog_content spare_run_catalog (fun () ->
    with_runtime_config
      (spare_run_toml ~spare_endpoint:server.Exact_output_fixture.base_url ())
      (fun () ->
         Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
           (match Runtime.quota_scope_of_runtime_id "own_a.wide_model" with
            | Some scope ->
              Runtime_quota_window.note_exhausted ~scope
                ~source:Runtime_quota_window.Provider_quota_refused
                ~resets_at:(Unix.gettimeofday () +. spare_run_rest_s)
            | None -> Alcotest.fail "own_a.wide_model has no quota scope");
           let run walk_owner =
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "spare-run" })
               ~raw_trace:None ~walk_owner
               ~system_prompt:"You are the runtime failover test Keeper."
               ~runtime_id:"main" ~keeper_name:"failover-test"
               ~base_path:(Filename.get_temp_dir_name ())
               ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
               ~agent_core_tools:[] ~goal:"answer from the spare" ~sw ~net:env#net ()
           in
           (match run Keeper_walk_owner.One_shot_walk with
            | Ok _ -> Alcotest.fail "a one-shot walk was answered while its only candidate rests"
            | Error (_ : Agent_core.Error.t) -> ());
           Alcotest.(check int) "a one-shot walk does not reach the spare lane" 0
             (Exact_output_fixture.post_count server);
           (match run (Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn) with
            | Ok _ -> ()
            | Error error ->
              Alcotest.failf "the operator turn was not answered: %s" (Agent_core.Error.to_string error));
           Alcotest.(check int) "the operator turn is answered on the spare lane" 1
             (Exact_output_fixture.post_count server))))

(* A registered operator Keeper in a workspace with person homes. The
   primary client cannot disable its built-ins. A loopback listener
   observes exactly which turns reached the permitted spare. *)
let test_native_isolation_in_run_named () =
  let keeper_name = test_fleet_turn.keeper_name in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
  @@ fun () ->
  Eio_context.set_env env;
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Masc_test_rbac_fixture.with_fixture ~operator_keepers:[keeper_name] @@ fun fixture ->
  let base_path = fixture.base_path in
  let accounts =
    Filename.concat (Common.masc_dir_from_base_path ~base_path)
      Runtime_account_home_layout.accounts_dir in
  Fs_compat.mkdir_p accounts;
  (* Native tools are refused while a file a person left stays under accounts;
     an empty folder alone would not refuse them. *)
  Fs_compat.save_file (Filename.concat accounts "login") "";
  let marker = Filename.concat base_path "unexpected-codex" in
  let command = Filename.concat base_path "client.sh" in
  write_file command ("#!/bin/sh\n: > " ^ Filename.quote marker ^ "\nexit 97\n");
  Unix.chmod command 0o700;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc ["answer", `String "spare"])))
  in
  let toml ?account_home () =
    let account =
      match account_home with
      | Some path -> Printf.sprintf "account-home = %S" path
      | None -> ""
    in
    spare_run_toml ~spare_endpoint:server.Exact_output_fixture.base_url ()
    ^ Printf.sprintf {|
[providers.codex]
protocol = "codex-app-server"
command = %S
%s
[runtime.orders.wide_primary]
steps = [{ service = "codex", model = "wide_primary" }]
[runtime.orders.codex]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.wide_primary]
max-context = 400000
[runtime.services.codex.models.codex]
max-context = 200000
|} command account
  in
  with_model_catalog_content spare_run_catalog @@ fun () ->
  with_runtime_config (toml ()) @@ fun () ->
  let run ?official_client_continuation ?on_request_execution_ready ?(held = [])
        ~walk_owner ~order ~expected ~answered () =
    let runtime_id = "codex." ^ order in
    let errors = ref [] and terminal = ref None in
    let before = Exact_output_fixture.post_count server in
    let result =
      Keeper_turn_driver.run_named
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "native-probe" })
        ~raw_trace:None ~walk_owner ~runtime_id:order ~keeper_name ~base_path
        ?official_client_continuation ?on_request_execution_ready
        ~runtime_retry_deferral:
          { Keeper_walk_deferral.continuation = Keeper_walk_deferral.Restart_cycle
          ; on_deferred = (fun _ -> Alcotest.fail "this turn cannot defer another candidate") }
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~system_prompt:"Test candidate admission." ~goal:"Answer from an admitted candidate."
        ~agent_core_tools:[] ~sw ~net:env#net
        ~on_runtime_attempt_error:(fun ~runtime_id ~attempt ~dispatch error ->
          errors := (runtime_id, attempt, dispatch, error) :: !errors)
        ~on_runtime_lane_terminal_error:(fun record -> terminal := Some record)
        ()
    in
    (match !terminal with
     | Some {origin_runtime_id; origin_attempt = 0; held = observed; _} when not answered ->
       Alcotest.(check string) "admission refusal origin" runtime_id origin_runtime_id;
       Alcotest.(check bool) "actual provider holds on the terminal" true (held = observed)
     | None when answered -> ()
     | _ -> Alcotest.fail "unexpected admission refusal terminal");
    (match List.rev !errors with
     | [(id, 0, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch, err)]
       when id = runtime_id && Keeper_account_refusal.of_core_error err = Some expected -> ()
     | failures ->
       Alcotest.failf "unexpected attempts: %s"
         (String.concat ", " (List.map (fun (id, _, dispatch, err) ->
            id ^ " " ^ Masc.Keeper_attempt_dispatch.to_string dispatch ^ " "
            ^ Agent_core.Error.to_string err) failures)));
    (match result with
     | Ok _ when answered -> ()
     | Error err when not answered && Keeper_account_refusal.of_core_error err = Some expected -> ()
     | Error err -> Alcotest.fail (Agent_core.Error.to_string err)
     | Ok _ -> Alcotest.fail "a walk without an eligible alternative ran");
    Alcotest.(check int) "requests received by the only spare" (Bool.to_int answered)
      (Exact_output_fixture.post_count server - before);
    Alcotest.(check bool) "the incompatible client never started" false (Sys.file_exists marker);
    Alcotest.(check bool) "the incompatible client left no session" true
      (Masc.Keeper_official_client_session_store.load ~base_path ~keeper_name = Ok None)
  in
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
  let walk_owner = Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn in
  let expected = Keeper_account_refusal.Client_needs_native_tools in
  (* A spare with a smaller context than the assignment remains ineligible. *)
  run ~walk_owner ~order:"wide_primary" ~expected ~answered:false ();
  let run = run ~order:"codex" in
  run ~walk_owner:Keeper_walk_owner.One_shot_walk ~expected ~answered:false ();
  (* A continuation belongs to this client alone. Even a callable spare
     cannot replace its refusal or carry the retained checkpoint. *)
  let official_client_continuation : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.codex"
    ; session_id = "retained-session"; turn_id = "retained-turn"
    ; tool_surface_sha256 = Masc.Keeper_official_client_session_store.tool_surface_sha256
        ~native_posture:Runtime_native_tools.Native_read []
    ; frame = Keeper_repetition_snapshot.empty }
  in
  run ~official_client_continuation ~walk_owner ~expected ~answered:false ();
  let absent = {official_client_continuation with runtime_id = "unassigned.client"} in
  (match Keeper_turn_driver.run_named
           ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "absent" })
           ~walk_owner ~runtime_id:"codex" ~keeper_name ~base_path
           ~official_client_continuation:absent
           ~on_runtime_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
             Alcotest.fail "a missing retained runtime must not probe a different one")
           ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
           ~system_prompt:"Test continuation admission." ~goal:"Resume." ~agent_core_tools:[]
           ~raw_trace:None ~sw ~net:env#net () with
   | Error err when Keeper_official_client_session_refusal.of_core_error err
       = Some Keeper_official_client_session_refusal.Continuation_on_other_runtime -> ()
   | Error err -> Alcotest.fail (Agent_core.Error.to_string err)
   | Ok _ -> Alcotest.fail "the retained runtime was outside the assignment");
  run ~walk_owner ~expected ~answered:true ();
  let profile = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  let declare native =
    write_file profile (Printf.sprintf
      "[keeper]\ninstructions = \"fixture\"\n[keeper.tools]\nnative = %S\n" native)
  in
  declare "none";
  run ~walk_owner ~expected ~answered:true ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    let runtime_id = "spare_c.wide_model" in
    let scope = Runtime.quota_scope_of_runtime_id runtime_id |> Option.get in
    let until = Unix.gettimeofday () +. spare_run_rest_s in
    Runtime_quota_window.note_exhausted ~scope ~source:Provider_quota_refused ~resets_at:until;
    run ~held:[{Keeper_runtime_walk_evidence.runtime_id; until}] ~walk_owner ~expected
      ~answered:false ();
    run ~official_client_continuation ~walk_owner ~expected ~answered:false ());
  (* A non-rotating account denial takes precedence over client capability. *)
  let account_home = Filename.concat accounts "fixture/codex" in
  Fs_compat.mkdir_p account_home;
  reload_runtime_config (toml ~account_home ());
  run ~walk_owner ~expected:Keeper_account_refusal.Operator_turn_refused ~answered:false ();
  reload_runtime_config (toml ());
  (* A rejected declaration cannot reach the owner callback or change
     its classification if that callback would rewrite the profile. *)
  let claimed = ref false in
  let on_request_execution_ready ~runtime_id:_ ~execution:_ =
    claimed := true;
    declare "none";
    Ok ()
  in
  List.iter (fun posture ->
    declare posture;
    run ~on_request_execution_ready ~walk_owner
      ~expected:Keeper_account_refusal.Native_posture_not_permitted ~answered:false ();
    Alcotest.(check bool) "the rejected client cannot bind the request owner" false !claimed)
    ["read"; "full"]
;;

(* Every own candidate rests until a time its provider stated, and a spare
   candidate can answer now: the walk serves on the spare candidate. When the
   spare rests too, the walk waits for the earliest release. *)
let test_a_spare_candidate_serves_while_every_own_candidate_rests () =
  with_spare_lane (fun () ->
    List.iter
      (fun id ->
         Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate id)
           ~retry_after:(Some 3600.0))
      [ "own_a.wide_model"; "own_b.wide_model" ];
    let now = Unix.gettimeofday () in
    (match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill ~now "mine" with
     | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
       Alcotest.(check string) "the spare candidate serves" "spare_c.wide_model" runtime_id
     | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "a spare candidate can answer now");
    (match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Own_assignment_only ~now "mine" with
     | Keeper_walk_rest.Walk_waits_until _ -> ()
     | Keeper_walk_rest.Walk_head_serving _ -> Alcotest.fail "without the spare, every candidate rests");
    Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate "spare_c.wide_model")
      ~retry_after:(Some 1800.0);
    match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill ~now:(Unix.gettimeofday ()) "mine" with
    | Keeper_walk_rest.Walk_waits_until { resting_runtime_id; release_at = _; release_basis = _ } ->
      Alcotest.(check string) "the walk waits for the earliest release" "spare_c.wide_model"
        resting_runtime_id
    | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
      Alcotest.failf "every candidate rests, yet %s serves" runtime_id)

(* A failed attempt the Keeper recorded keeps its candidate ahead of the spare
   in that Keeper's next fresh walk; every other walk demotes it. *)
let test_a_marked_own_candidate_stays_ahead_of_the_spare () =
  with_spare_lane (fun () ->
    Runtime_candidate_backpressure.note_failed_attempt ~candidate:(spare_lane_candidate "own_a.wide_model")
      ~failure:Runtime_candidate_backpressure.Provider_timeout ~recorded_by:test_recorder;
    Alcotest.(check (list string)) "the Keeper's own mark keeps its place"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ]
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)).Keeper_walk_order.order;
    Alcotest.(check (list string)) "another walk sends the marked candidate back"
      [ "own_b.wide_model"; "spare_c.wide_model"; "own_a.wide_model" ]
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:Keeper_walk_owner.Every_mark_demotes).Keeper_walk_order.order)

(* The walk that resumes a hint calls the spare candidate, which the hint
   does not name, before the runtime that failed; a spare candidate resting
   until a stated time goes behind that runtime. *)
let test_a_resumed_operator_walk_reaches_the_failed_runtime_after_the_spare () =
  with_spare_lane (fun () ->
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"own_b.wide_model"
        ~later_runtime_ids:[] ~failure:(retryable_network_error "own_a failed")
    in
    let resumed () =
      Keeper_walk_order.resumed_runtime_lane ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now:(Unix.gettimeofday ()) hint
      |> Keeper_walk_order.resumed_walk_ids
    in
    Alcotest.(check (list string)) "the hint, the spare, then the failed runtime"
      [ "own_b.wide_model"; "spare_c.wide_model"; "own_a.wide_model" ] (resumed ());
    Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate "spare_c.wide_model")
      ~retry_after:(Some 3600.0);
    Alcotest.(check (list string)) "a resting spare goes behind the failed runtime"
      [ "own_b.wide_model"; "own_a.wide_model"; "spare_c.wide_model" ] (resumed ()))

(* Gate admission restores the saved suffix after the operator may have
   removed the spare. Its binding remains live for other assignments. *)
let test_a_gate_retry_cannot_restore_a_removed_spare () =
  with_spare_lane (fun () ->
    let hint =
      Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[ "own_b.wide_model" ] ~failure:(retryable_network_error "own_a failed")
    in
    let resume () =
      Keeper_walk_order.resumed_runtime_lane ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now:(Unix.gettimeofday ()) hint
    in
    Alcotest.(check (list string)) "the saved spare leads while admitted"
      [ "spare_c.wide_model"; "own_b.wide_model"; "own_a.wide_model" ]
      (Keeper_walk_order.resumed_walk_ids (resume ()));
    reload_runtime_config (spare_lane_toml ~spare:"");
    Alcotest.(check bool) "only the spare setting changed" true
      (Option.is_some (Runtime.get_runtime_by_id "spare_c.wide_model"));
    let resumed = resume () in
    Alcotest.(check (list string)) "the Gate's saved suffix is intact"
      [ "spare_c.wide_model"; "own_b.wide_model" ] (Keeper_walk_order.deferred_runtime_ids resumed);
    Alcotest.(check (list string)) "only the surviving suffix leads the resumed walk"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids resumed))

(* While an own candidate stands ahead of a spare one, an image turn does not
   lead with that spare candidate. *)
let test_an_image_turn_does_not_lead_with_a_spare_behind_an_own_candidate () =
  let walk =
    Runtime_lane.with_spare ~admit:(fun _ -> true)
      (Runtime_lane.make ~id:"mine" [ "a"; "b" ])
      ~spare:(Runtime_lane.make ~id:"reserve" [ "b"; "c"; "d" ])
  in
  Alcotest.(check (list string)) "own, then the spare not already own" [ "a"; "b"; "c"; "d" ]
    (Runtime_lane.walk_ids walk);
  let leads ordered id = Runtime_lane.may_lead_media_walk walk ~ordered id in
  Alcotest.(check bool) "an own candidate may lead" true (leads [ "a"; "c"; "b"; "d" ] "b");
  Alcotest.(check bool) "a spare behind an own candidate may not" false (leads [ "a"; "c"; "b"; "d" ] "c");
  Alcotest.(check bool) "a spare ahead of every own candidate may" true (leads [ "c"; "d"; "a"; "b" ] "d");
  Alcotest.(check bool) "a spare after an own candidate may not" false (leads [ "c"; "a"; "d"; "b" ] "d")

(* The dispatch snapshot holds the spare candidates of an operator Keeper's
   walk, so an edit of the spare wakes a Keeper waiting on that snapshot. *)
let test_the_dispatch_snapshot_holds_the_spare_candidates () =
  with_spare_lane (fun () ->
    let keeper_name = "failover-test" in
    let before = Runtime.keeper_dispatch_snapshot ~keeper_name in
    reload_runtime_config runtime_toml_spare_lane;
    Alcotest.(check bool) "an unchanged reload keeps the snapshot" true
      (Runtime.same_keeper_dispatch before (Runtime.keeper_dispatch_snapshot ~keeper_name));
    reload_runtime_config (spare_lane_toml ~spare:"");
    Alcotest.(check bool) "dropping the spare changes the snapshot" false
      (Runtime.same_keeper_dispatch before (Runtime.keeper_dispatch_snapshot ~keeper_name)))

(* A direct retry saved by an operator Keeper's walk may name a spare
   candidate; a restart keeps it while the walk still calls that candidate. *)
let test_a_restored_direct_retry_keeps_its_spare_candidate () =
  let assigned = runtime_toml_spare_lane ^ "\n[runtime.assignments]\n\"failover-test\" = \"mine\"\n" in
  with_spare_lane ~toml:assigned (fun () ->
    let module Semantic = Keeper_semantic_execution in
    let checkpoint =
      Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "spare-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "owned effects")
      |> Result.get_ok
    in
    let retry =
      Semantic.runtime_retry ~not_before:None ~checkpoint ~assignment_id:"mine"
        ~failed_runtime_id:"own_b.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[]
      |> Result.get_ok
    in
    match
      Masc.Keeper_direct_runtime_continuation.For_testing.restore_retry ~keeper_name:"failover-test"
        retry
    with
    | Ok restored ->
      Alcotest.(check string) "the spare candidate stays next" "spare_c.wide_model"
        restored.next_runtime_id
    | Error reason -> Alcotest.failf "the restart dropped the spare candidate: %s" reason)

let test_a_gate_retry_follows_the_keepers_current_assignment () =
  let keeper_name = "failover-test" in
  let assign id =
    spare_lane_toml ~spare:"" ^ "\n[runtime.assignments]\n\"failover-test\" = \"" ^ id ^ "\"\n" in
  with_spare_lane ~toml:(assign "mine") (fun () ->
    let checkpoint =
      Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "gate-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "owned effects")
      |> Result.get_ok in
    let retry =
      Keeper_semantic_execution.runtime_retry ~not_before:None ~checkpoint ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[] |> Result.get_ok in
    let resume () =
      Masc.Keeper_direct_gate_continuation.For_testing.resume_runtime_lane ~keeper_name retry
      |> Result.get_ok in
    let frozen = resume () in
    Alcotest.(check (list string)) "no saved candidate survives, failed one stays last"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids frozen);
    reload_runtime_config (assign "own_b");
    let changed = resume () in
    Alcotest.(check string) "Gate follows the new assignment" "own_b"
      changed.assignment_id;
    Alcotest.(check (list string)) "old lane still exists but no longer participates"
      [ "own_b.wide_model" ] (Keeper_walk_order.resumed_walk_ids changed);
    Alcotest.(check (list string)) "the previously frozen order has not changed"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids frozen))

(* A sub-second 429 on an assignment of one candidate: a walk that keeps to
   the assignment waits out the retry floor, while an operator Keeper's walk
   holds the spare candidates too, so its next turn keeps the ordinary cadence
   and starts on a spare candidate. *)
let test_a_short_429_on_a_lone_candidate_sends_an_operator_turn_to_the_spare () =
  let module B = Runtime_candidate_backpressure in
  let module Route = Keeper_runtime_failure_route in
  let assignment_id = "own_a" and runtime_id = "own_a.wide_model" in
  with_spare_lane (fun () ->
    let candidate = spare_lane_candidate runtime_id in
    let err = rate_limit_error_from_a_429
        ~body:{|{"error":{"message":"slow down"},"retry_after":0.25}|} () in
    let terminal = ref None and mark = ref None in
    let result = Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:assignment_id ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
          mark := (fst (B.standing_evidence ~candidate ~now:0.)).rate_limit)
        ~on_lane_terminal_error:(fun t -> terminal := Some t)
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
        [runtime_id] in
    Alcotest.(check bool) "the refusal reached the caller" true (Result.is_error result);
    let noted_at, failure_release_at, route = match !mark, !terminal with
      | Some (B.Unknown_scope_rate_limit { noted_at; retry_after = Some _ }),
        Some { Keeper_lane_walk.failure_release_at = Some floor; lane_error; _ } ->
        noted_at, floor, Route.route_of_error ~boundary:Route.Agent_core_execution lane_error
      | _ -> Alcotest.fail "a 429 should supply both the hint and its retry floor" in
    let now = noted_at +. 0.1 in
    let next spill =
      Keeper_walk_rest.next_dispatch_after_failure ~keeper_name:"failover-test" ~spill ~now
        ~failure_release_at ~route ~assignment_id None in
    (match next Runtime.Own_assignment_only with
     | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Retry_floor _; _ }) -> ()
     | Some (Keeper_walk_rest.Wait_until _ | Keeper_walk_rest.Dispatch_now _) | None ->
       Alcotest.fail "a walk of its one candidate waits out the retry floor");
    (match next Runtime.Operator_keeper_spill with
     | None -> ()
     | Some (Keeper_walk_rest.Wait_until _ | Keeper_walk_rest.Dispatch_now _) ->
       Alcotest.fail "an operator turn keeps the ordinary cadence while a spare candidate serves");
    match
      Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now assignment_id
    with
    | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
      Alcotest.(check string) "the next turn starts on a spare candidate" "own_b.wide_model" runtime_id
    | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "a spare candidate can answer now")
;;

(* A suffix an operator Keeper's walk recorded may name spare candidates; the
   restart check reads the same walk, so it keeps them. *)
let test_a_restored_suffix_keeps_its_spare_candidates () =
  with_spare_lane (fun () ->
    with_deferred_store (fun base_path ->
      let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
      let keepers_dir = workspace_keepers_dir base_path in
      let restore () =
        Loop.restore_deferred_lane_slot
          ~lane_now:(Loop.current_deferred_lane ~keeper_name:"backend")
          ~base_path ~keepers_dir ~keeper_name:"backend"
      in
      let hint =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane ~assignment_id:"mine"
          ~failed_runtime_id:"own_b.wide_model" ~next_runtime_id:"spare_c.wide_model"
          ~later_runtime_ids:[] ~failure:(retryable_network_error "own_b failed")
      in
      Loop.record_deferred_lane (restore ()) hint;
      Alcotest.(check (option string)) "the suffix naming a spare candidate survives the restart"
        (Some "spare_c.wide_model")
        (Option.map
           (fun (restored : Keeper_walk_order.deferred_runtime_lane) -> restored.next_runtime_id)
           (Loop.deferred_lane_for_assignment ~assignment_id:"mine" (restore ())))))
;;

let test_model_retry_requires_same_endpoint () =
  let module Config = Llm_provider.Provider_config in
  let current =
    Config.make ~kind:OpenAI_compat ~provider_id:"primary"
      ~api_key:"" ~base_url:"http://127.0.0.1:1"
      ~request_path:"/v1/chat/completions" ~model_id:"first" ()
  in
  let matches = Keeper_turn_driver.For_testing.model_retry_same_endpoint ~current in
  Alcotest.(check bool) "next model at the same endpoint" true
    (matches { current with model_id = "next" });
  Alcotest.(check bool) "different protocol" false
    (matches { current with kind = Config.Anthropic });
  Alcotest.(check bool) "different base URL" false
    (matches { current with base_url = "http://127.0.0.1:2" });
  Alcotest.(check bool) "different request path" false
    (matches { current with request_path = "/v1/responses" })

(* What the model that takes over inside the attempt does with its first
   request. *)
type takeover =
  | Calls_a_tool
  | Refuses
  | Is_cut_short  (** Its answer stops at the output limit with nothing usable. *)

let test_model_retry_uses_eligible_runtime takeover () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let module Core = Agent_core in
  let module Checkpoints = Masc.Keeper_turn_checkpoint in
  let module Journal = Runtime_agent_execution_runtime in
  Fs_compat.set_fs env#fs;
  (match Journal.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Journal.initialization_error_to_string error));
  let root = Filename.temp_file "keeper-model-retry-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree Eio.Path.(env#fs / root));
  let requests = ref [] in
  let sse = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
  let tool_round index =
    Printf.sprintf {|data: {"id":"tool-round","model":"test","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_%d","type":"function","function":{"name":"lookup","arguments":"{}"}}]},"finish_reason":null}]}

data: {"id":"tool-round","model":"test","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]

|} index
  in
  let cut_short = {|data: {"id":"cut-short","model":"test-next","choices":[{"index":0,"delta":{"role":"assistant","content":"the output limit stopped"},"finish_reason":null}]}

data: {"id":"cut-short","model":"test-next","choices":[{"index":0,"delta":{},"finish_reason":"length"}]}

data: [DONE]

|}
  in
  let handler _connection _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:1_000_000 body |> take_all) in
    requests := body :: !requests;
    match takeover, List.length !requests with
    | Refuses, 4 ->
      Cohttp_eio.Server.respond_string ~status:`Too_many_requests
        ~headers:(Cohttp.Header.of_list ["content-type", "application/json"; "retry-after", "137"])
        ~body:{|{"error":{"type":"rate_limit_error","message":"throttled"}}|} ()
    | (Calls_a_tool | Refuses | Is_cut_short), sent ->
    let response =
      match takeover, sent with
      | Is_cut_short, 4 -> cut_short
      | (Calls_a_tool | Refuses | Is_cut_short), 1
      | Calls_a_tool, 4
      | Is_cut_short, 5 -> tool_round sent
      | (Calls_a_tool | Refuses | Is_cut_short), (2 | 3) ->
        Eio.Time.sleep env#clock 1.;
        ""
      | _ ->
        {|data: {"id":"completed","model":"test-next","choices":[{"index":0,"delta":{"role":"assistant","content":"recovered"},"finish_reason":null}]}

data: {"id":"completed","model":"test-next","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: [DONE]

|}
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers:sse ~body:response ()
  in
  let listener = Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run listener (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun _ -> ()));
  let toml = Printf.sprintf {|
[runtime]
default = "main"

[providers.primary]
display-name = "Loopback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
max-concurrent = 1

[providers.other]
display-name = "Other Loopback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
request-path = "/other/chat/completions"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "primary", model = "test-model" }]

[runtime.orders.retry_lane]
steps = [
  { service = "primary", model = "test-model" },
  { service = "other", model = "test-other" },
  { service = "primary", model = "test-without-tools" },
  { service = "primary", model = "test-next" },
]

[runtime.services.primary.models.test-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.primary.models.test-without-tools]
max-context = 200000
tools-support = false
streaming = true

[runtime.services.primary.models.test-next]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.other.models.test-other]
max-context = 200000
tools-support = true
streaming = true
|} port port in
  let catalog = {|
[[providers]]
id = "primary"
kind = "openai_compat"
base_url = "http://127.0.0.1:9"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"

[[models]]
model_id = "test-model"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true

[[models]]
model_id = "test-without-tools"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = false

[[models]]
model_id = "test-other"
provider_name = "other"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true

[[models]]
model_id = "test-next"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true
recommended_temperature = 1.0
|} in
  let reset_timeouts = Masc.Keeper_runtime_resolved.reset_for_tests in
  with_model_catalog_content catalog (fun () ->
  Fun.protect ~finally:reset_timeouts (fun () ->
  with_env "MASC_KEEPER_FIRST_EVENT_TIMEOUT_SEC" "0.25" (fun () ->
  with_runtime_config toml (fun () ->
    reset_timeouts ();
    Alcotest.(check bool) "other provider is installed in the runtime registry" true
      (Option.is_some (Runtime.get_runtime_by_id "other.test-other"));
    let primary = Option.get (Runtime.get_runtime_by_id "primary.test-model") in
    let next = Option.get (Runtime.get_runtime_by_id "primary.test-next") in
    Alcotest.(check bool) "same provider and quota scope" true
      (Keeper_turn_driver.For_testing.model_retry_same_account primary next);
    let distinct_quota =
      { next with quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:"other" None }
    in
    Alcotest.(check bool) "same provider with a different quota scope" false
      (Keeper_turn_driver.For_testing.model_retry_same_account primary distinct_quota);
    let next_config = match next.execution with
      | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
      | _ -> Alcotest.fail "expected a direct HTTP runtime"
    in
    let account = Authz_types.Provider_account_id.of_string "retry-other-account" |> Result.get_ok in
    let distinct_account =
      { next with execution = Runtime_execution.Agent_core
          (Runtime_account_access.seal_person_api ~provider_account_id:account next_config) }
    in
    Alcotest.(check bool) "same provider and quota scope with a different account ID" false
      (Keeper_turn_driver.For_testing.model_retry_same_account primary distinct_account);
    let admitted = Keeper_turn_driver.For_testing.model_retry_candidate_admitted
        ~tool_requirement:Masc.Keeper_required_tools.Required in
    Alcotest.(check bool) "eligible candidate passes credential and tool admission" true
      (admitted next next_config);
    Alcotest.(check bool) "credential admission unavailable" false
      (admitted { next with credential_admission = None } next_config);
    let session_id = "keeper-model-retry" in
    let wire_owners = ref [] in
    let failed_owners = ref [] in
    let journal_owners = ref [] in
    let response_owners = ref [] in
    let trace_id = Keeper_id.Trace_id.of_string session_id |> Result.get_ok in
    let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
    let place : Masc.Keeper_turn_log_recorder.place =
      { keepers_dir = root; base_path = root; keeper_name = session_id
      ; session_dir = Filename.concat root "session"; session_id }
    in
    let model = ref None and calling_models = ref [] in
    let tool = Core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
        (fun _ ->
          calling_models := !model :: !calling_models;
          Ok { Core.Types.content = "saved-tool-value"; content_blocks = None; _meta = None })
    in
    let result = Masc.Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:primary.id
        ~task:Masc.Keeper_turn_log.No_task ~stimuli:[] ~succeeded:Result.is_ok
        (fun turn_log ->
          let checkpoints =
            Checkpoints.create ~base_path:root ~keeper_name:session_id ~session_dir:place.session_dir
              ~trace_id ~turn_id:1 ~turn_log ~source:Checkpoints.Native_continuation
              ~history:(Masc.Keeper_turn_history.Full (checkpoint_with_session_id session_id))
              ~working_context:None ()
          in
          Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
            ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
            ~keeper_name:session_id ~keeper_turn_ref:turn_ref ~runtime_id:"retry_lane"
            ~base_path:root ~media_store:(Core.History.Memory_store.create ())
            ~goal:"Read a value" ~system_prompt:"Use lookup to read values."
            ~accept:Keeper_tooling.Response.accepts_response
            ~agent_core_tools:[tool] ~on_event:(fun _ -> ()) ~on_model:(fun asked -> model := asked)
            ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
              failed_owners := runtime_id :: !failed_owners)
            ~on_request_wire_observation:(fun ~runtime_id ~body_bytes:_ ~serialized:_ ~projected_messages:_ ->
              wire_owners := runtime_id :: !wire_owners)
            ~on_request_observation:(fun (observation : Request_observation.t) ->
              journal_owners := observation.runtime_profile :: !journal_owners)
            ~on_response_observed_model_input:(fun (observation : Turn_record.response_observed_model_input) ->
              response_owners := observation.runtime_profile :: !response_owners)
            ~checkpoint_sink:(Checkpoints.sink checkpoints)
            ~checkpoint_progress:(Checkpoints.progress checkpoints)
            ~saved_tool_boundary_is_current:(Checkpoints.saved_tool_boundary_is_current checkpoints)
            ~sw ~net:env#net ())
    in
    let models = List.rev_map (fun body ->
      Yojson.Safe.from_string body |> Yojson.Safe.Util.member "model" |> Yojson.Safe.Util.to_string)
        !requests in
    List.iter (fun body ->
      let json = Yojson.Safe.from_string body in
      let field name = Yojson.Safe.Util.member name json in
      Alcotest.(check (option (float 1e-9))) "each model is sent its own temperature"
        (if field "model" = `String "test-next" then Some 1.0 else None)
        (Yojson.Safe.Util.to_number_option (field "temperature")))
      !requests;
    let sent = ["test-model"; "test-model"; "test-model"; "test-next"] in
    let owners = [primary.id; primary.id; primary.id; next.id] in
    Alcotest.(check (list string)) "every invocation journal retains the original owner"
      [primary.id] (List.sort_uniq String.compare !journal_owners);
    match takeover with
    | Refuses ->
      Alcotest.(check bool) "the final model refused the request" true (Result.is_error result);
      Alcotest.(check (list string)) "no other replay after the saved tool" sent models;
      Alcotest.(check (list (option string))) "the saved tool ran once, for the first model"
        [Some "test-model"] !calling_models;
      Alcotest.(check (list string)) "wire owners" owners (List.rev !wire_owners);
      Alcotest.(check (list string)) "refusal owner" [next.id] !failed_owners;
      let wait runtime_id =
        Option.bind (observed_candidate runtime_id) (fun observation ->
          Option.bind observation.Runtime_candidate_backpressure.rate_limit
            (fun (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after; _ }) ->
              retry_after))
      in
      Alcotest.(check (option (float 0.))) "primary did not issue the 429" None (wait primary.id);
      Alcotest.(check (option (float 0.))) "retry owns its stated wait" (Some 137.) (wait next.id)
    | Calls_a_tool | Is_cut_short ->
      (* The cut answer costs one request more; its continuation is still the
         model that took over. *)
      let later = match takeover with
        | Is_cut_short -> 2
        | Calls_a_tool | Refuses -> 1 in
      (match result with
       | Error error -> Alcotest.fail (Core.Error.to_string error)
       | Ok selected ->
         Alcotest.(check string) "response attributed to the eligible runtime"
           next.id selected.selected_runtime_id);
      Alcotest.(check (list (option string))) "two distinct tool calls ran, each for the model that made it"
        [Some "test-model"; Some "test-next"] (List.rev !calling_models);
      Alcotest.(check (option string)) "last response belongs to the alternate"
        (Some next.id) (List.nth_opt !response_owners 0);
      Alcotest.(check (list string)) "retry, eligible candidate, and next round"
        (sent @ List.init later (fun _ -> "test-next")) models;
      Alcotest.(check (list string)) "subsequent round stays on the selected model"
        (owners @ List.init later (fun _ -> next.id)) (List.rev !wire_owners)))))
;;

(* #58097: both lanes with a continuation (heartbeat [Restart_cycle] and
   message operations [Resume_operation_checkpoint]) roll over once a
   provider-reported request count exceeds the active binding's declared input
   limit; only a run with no lane continuation ([None]) runs to size refusal. *)
let test_past_input_limit_of_deferral () =
  let operation_id =
    match Keeper_operation_id.of_string "kmsg-rollover-policy" with
    | Ok id -> id
    | Error detail -> Alcotest.fail detail
  in
  let check_policy label expected deferral =
    let actual = Keeper_walk_deferral.past_input_limit deferral in
    match expected, actual with
    | Keeper_turn_input_limit.Rolls_over, Keeper_turn_input_limit.Rolls_over
    | Keeper_turn_input_limit.Runs_to_size_refusal, Keeper_turn_input_limit.Runs_to_size_refusal -> ()
    | Keeper_turn_input_limit.Rolls_over, Keeper_turn_input_limit.Runs_to_size_refusal ->
      Alcotest.failf "%s: expected Rolls_over, got Runs_to_size_refusal" label
    | Keeper_turn_input_limit.Runs_to_size_refusal, Keeper_turn_input_limit.Rolls_over ->
      Alcotest.failf "%s: expected Runs_to_size_refusal, got Rolls_over" label
  in
  check_policy "heartbeat lane rolls over" Keeper_turn_input_limit.Rolls_over
    (Some { Keeper_walk_deferral.continuation = Keeper_walk_deferral.Restart_cycle; on_deferred = ignore });
  check_policy "message op (admitted input) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some { Keeper_walk_deferral.continuation = resume_chat_operation; on_deferred = ignore });
  check_policy "message op (runtime retry) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some
       { Keeper_walk_deferral.continuation =
           Keeper_walk_deferral.Resume_operation_checkpoint
             { operation_id; start = Keeper_walk_deferral.From_runtime_retry }
       ; on_deferred = ignore
       });
  check_policy "message op (other continuation) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some
       { Keeper_walk_deferral.continuation =
           Keeper_walk_deferral.Resume_operation_checkpoint
             { operation_id; start = Keeper_walk_deferral.From_other_continuation }
       ; on_deferred = ignore
       });
  check_policy "run without lane continuation runs to size refusal"
    Keeper_turn_input_limit.Runs_to_size_refusal None
;;

type non_rejecting_step =
  | Non_rejecting_tool_call of int option
  | Non_rejecting_final of int option * string

let turn_context_hooks () =
  let injected = ref false in
  { Agent_core.Hooks.empty with
    before_turn_params =
      Some
        (function
          | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
            if !injected
            then Agent_core.Hooks.Continue
            else (
              injected := true;
              Agent_core.Hooks.AdjustParams
                { current_params with extra_system_context = Some "turn context" })
          | Agent_core.Hooks.BeforeTurn _
          | Agent_core.Hooks.AfterTurn _
          | Agent_core.Hooks.AfterRestoredTurn _
          | Agent_core.Hooks.PreToolUse _
          | Agent_core.Hooks.PostToolUse _
          | Agent_core.Hooks.PostToolUseFailure _
          | Agent_core.Hooks.OnStop _
          | Agent_core.Hooks.OnError _
          | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
  }
;;

let make_rollover_lookup_tool tool_calls =
  Agent_core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
    (fun _ ->
       incr tool_calls;
       Ok { Agent_core.Types.content = "saved-tool-value"; content_blocks = None; _meta = None })
;;

let with_non_rejecting_400k_provider f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  Fs_compat.set_fs env#fs;
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  Masc.Keeper_model_input_ledger.Table.For_testing.reset ();
  Eio.Switch.on_release sw (fun () ->
    Masc.Keeper_model_input_ledger.Table.For_testing.reset ());
  let root = Filename.temp_file "keeper-msg-limit-rollover-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree Eio.Path.(env#fs / root));
  let requests = ref [] in
  let steps : non_rejecting_step list ref = ref [] in
  let call_seq = ref 0 in
  let json_headers = Cohttp.Header.of_list [ "content-type", "application/json" ] in
  let usage = function
    | None -> []
    | Some count ->
      [ ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int count
            ; "completion_tokens", `Int 1
            ; "total_tokens", `Int (count + 1)
            ] )
      ]
  in
  let response_body ~index ~message ~finish_reason count =
    `Assoc
      ([ "id", `String (Printf.sprintf "glm-400k-resp-%d" index)
       ; "object", `String "chat.completion"
       ; "created", `Int 0
       ; "model", `String "glm-400k"
       ; ( "choices"
         , `List
             [ `Assoc
                 [ "index", `Int 0
                 ; "message", message
                 ; "finish_reason", `String finish_reason
                 ] ] )
       ]
       @ usage count)
    |> Yojson.Safe.to_string
  in
  let tool_call_message index =
    `Assoc
      [ "role", `String "assistant"
      ; "content", `Null
      ; ( "tool_calls"
        , `List
            [ `Assoc
                [ "id", `String (Printf.sprintf "glm-call-%d" index)
                ; "type", `String "function"
                ; ( "function"
                  , `Assoc [ "name", `String "lookup"; "arguments", `String "{}" ] )
                ] ] )
      ]
  in
  let handler _connection _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:1_000_000 body |> take_all) in
    requests := body :: !requests;
    let index = !call_seq in
    incr call_seq;
    let step =
      match !steps with
      | head :: tail ->
        steps := tail;
        head
      | [] -> Non_rejecting_final (Some 1, "unexpected extra call")
    in
    let payload =
      match step with
      | Non_rejecting_tool_call count ->
        response_body ~index ~message:(tool_call_message index)
          ~finish_reason:"tool_calls" count
      | Non_rejecting_final (count, text) ->
        response_body ~index
          ~message:(`Assoc [ "role", `String "assistant"; "content", `String text ])
          ~finish_reason:"stop" count
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers:json_headers ~body:payload ()
  in
  let listener =
    Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run listener (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun _ -> ()));
  let toml =
    Printf.sprintf
      {|
[runtime]
default = "main"

[providers.glm]
display-name = "Loopback Non-Rejecting Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "glm", model = "glm-400k" }]

[runtime.orders.glm_lane]
steps = [{ service = "glm", model = "glm-400k" }]

[runtime.services.glm.models.glm-400k]
max-context = 400000
tools-support = true
streaming = false
|}
      port
  in
  let catalog =
    {|
[[models]]
model_id = "glm-400k"
provider_name = "glm"
base = "openai_chat"
max_context_tokens = 400000
max_output_tokens = 4096
supports_native_streaming = false
supports_tools = true
|}
  in
  let reset_timeouts = Masc.Keeper_runtime_resolved.reset_for_tests in
  with_model_catalog_content catalog (fun () ->
    Fun.protect ~finally:reset_timeouts (fun () ->
      with_runtime_config toml (fun () ->
        reset_timeouts ();
        f ~sw ~net:env#net ~root ~requests ~steps)))
;;

(* #58097: a message operation hitting a provider that accepts >400k tokens
   without rejecting by size (442,312 > 400,000) must stop at the tool
   boundary with zero subsequent over-limit requests in the same turn, close
   its checkpoint leaving the unread last round open, and shrink its carried
   window on the continuation turn to deliver the final answer intact. *)
let test_message_op_rolls_over_and_continues_on_non_rejecting_provider () =
  with_non_rejecting_400k_provider (fun ~sw ~net ~root ~requests ~steps ->
    let module Checkpoints = Masc.Keeper_turn_checkpoint in
    let session_id = "keeper-msg-limit-rollover" in
    let workspace = Masc.Workspace.default_config root in
    let keepers_dir = Masc.Workspace.keepers_runtime_dir workspace in
    Fs_compat.mkdir_p keepers_dir;
    let trace_id =
      match Keeper_id.Trace_id.of_string session_id with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail
    in
    let place : Masc.Keeper_turn_log_recorder.place =
      { keepers_dir
      ; base_path = root
      ; keeper_name = session_id
      ; session_dir = Filename.concat root "session"
      ; session_id
      }
    in
    let prior_checkpoint =
      { (checkpoint_with_session_id session_id) with
        messages =
          [ message ~role:Agent_core.Types.User [ Agent_core.Types.Text "earlier turn" ]
          ; message ~role:Agent_core.Types.Assistant [ Agent_core.Types.Text "earlier answer" ]
          ]
      }
    in
    let tool_calls = ref 0 in
    let tool = make_rollover_lookup_tool tool_calls in
    let turn1_window : Runtime_model_input_tail_window.window_observation option ref =
      ref None
    in
    steps :=
      [ Non_rejecting_tool_call (Some 442_312)
      ; Non_rejecting_tool_call (Some 455_000)
      ; Non_rejecting_final (Some 460_000, "should never be sent in turn 1")
      ];
    let ckpt1 =
      let turn1_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
      Masc.Keeper_turn_log_turn.around ~place ~turn_ref:turn1_ref ~runtime:"glm.glm-400k"
        ~task:Masc.Keeper_turn_log.No_task ~stimuli:[] ~succeeded:(fun _ -> true)
        (fun turn_log ->
           let checkpoints =
             Checkpoints.create ~base_path:root ~keeper_name:session_id
               ~session_dir:place.session_dir ~trace_id ~turn_id:1 ~turn_log
               ~source:Checkpoints.Native_continuation
               ~history:(Masc.Keeper_turn_history.Full prior_checkpoint)
               ~working_context:None ()
           in
           let result =
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
               ~raw_trace:None
               ~walk_owner:Keeper_walk_owner.One_shot_walk
               ~keeper_name:session_id
               ~keeper_turn_ref:turn1_ref
               ~runtime_id:"glm_lane"
               ~base_path:root
               ~media_store:(Agent_core.History.Memory_store.create ())
               ~goal:"please run lookup"
               ~system_prompt:"Use lookup to read values."
               ~agent_core_tools:[ tool ]
               ~initial_messages:prior_checkpoint.messages
               ~agent_core_checkpoint:prior_checkpoint
               ~hooks:(turn_context_hooks ())
               ~checkpoint_sink:(Checkpoints.sink checkpoints)
               ~checkpoint_progress:(Checkpoints.progress checkpoints)
               ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
               ~runtime_retry_deferral:
                 { Keeper_walk_deferral.continuation = resume_chat_operation; on_deferred = ignore }
               ~on_model_input_window_observation:(fun ~measurement:_ obs ->
                 turn1_window := Some obs)
               ~sw ~net ()
           in
           match result with
           | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
           | Ok selected ->
             (match selected.Keeper_turn_driver.run_result.stop_reason with
              | Runtime_agent.Rolled_over { peak_tokens; input_limit; _ } ->
                Alcotest.(check int) "turn 1 peak tokens" 442_312 peak_tokens;
                Alcotest.(check int) "turn 1 declared input limit" 400_000 input_limit
              | Runtime_agent.Completed _
              | Runtime_agent.Yielded_to_durable_stimulus _
              | Runtime_agent.InputRequired _ ->
                Alcotest.failf "expected Rolled_over, got %s"
                  (Masc.Keeper_execution_receipt_types.stop_reason_to_string
                     selected.Keeper_turn_driver.run_result.stop_reason));
             Alcotest.(check bool) "Rolled_over classifies as Continuation_checkpoint" true
               (Masc.Keeper_turn_outcome.equal
                  (Masc.Keeper_turn_outcome.of_result_surface ~response_text:""
                     selected.Keeper_turn_driver.run_result.stop_reason)
                  Masc.Keeper_turn_outcome.Continuation_checkpoint);
             Alcotest.(check int) "zero subsequent over-limit requests in turn 1" 1
               (List.length !requests);
             Alcotest.(check int) "tool ran once before rollover" 1 !tool_calls;
             (match !turn1_window with
              | Some
                  { Runtime_model_input_tail_window.transmitted_atoms = 3
                  ; model_input_front = Model_input_front.Stored.From_first_atom _
                  } -> ()
              | Some _ | None ->
                Alcotest.fail "turn 1 expected full 3-atom history from first atom");
             let ckpt =
               match selected.Keeper_turn_driver.run_result.checkpoint with
               | Some ckpt -> ckpt
               | None -> Alcotest.fail "turn 1 rollover must retain checkpoint"
             in
             (match
                Checkpoints.save_closing checkpoints
                  (Checkpoints.closing_of_stop_reason selected.Keeper_turn_driver.run_result.stop_reason)
                  ckpt
              with
              | Ok (Masc.Keeper_checkpoint_store.Saved _) ->
                Masc.Keeper_turn_log_turn.note_closing_save turn_log
                  Masc.Keeper_turn_log_turn.Saved_leaving_last_round_open
              | Ok (Masc.Keeper_checkpoint_store.Stale_noop _) ->
                Alcotest.fail "closing rollover checkpoint unexpectedly stale"
              | Error detail -> Alcotest.fail detail);
             ckpt)
    in
    requests := [];
    steps := [ Non_rejecting_final (Some 120_000, "completed after rollover") ];
    let turn2_window : Runtime_model_input_tail_window.window_observation option ref =
      ref None
    in
    let turn2_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:2 in
    let result2 =
      Keeper_turn_driver.run_named
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
        ~raw_trace:None
        ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~keeper_name:session_id
        ~keeper_turn_ref:turn2_ref
        ~runtime_id:"glm_lane"
        ~base_path:root
        ~media_store:(Agent_core.History.Memory_store.create ())
        ~goal:"please run lookup"
        ~system_prompt:"Use lookup to read values."
        ~agent_core_tools:[ tool ]
        ~initial_messages:ckpt1.messages
        ~agent_core_checkpoint:ckpt1
        ~continue_from_checkpoint:true
        ~hooks:(turn_context_hooks ())
        ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
        ~runtime_retry_deferral:
          { Keeper_walk_deferral.continuation = resume_chat_operation; on_deferred = ignore }
        ~on_model_input_window_observation:(fun ~measurement:_ obs ->
          turn2_window := Some obs)
        ~sw ~net ()
    in
    match result2 with
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
    | Ok selected2 ->
      (match selected2.Keeper_turn_driver.run_result.stop_reason with
       | Runtime_agent.Completed _ -> ()
       | Runtime_agent.Rolled_over _
       | Runtime_agent.Yielded_to_durable_stimulus _
       | Runtime_agent.InputRequired _ ->
         Alcotest.failf "expected Completed on turn 2, got %s"
           (Masc.Keeper_execution_receipt_types.stop_reason_to_string
              selected2.Keeper_turn_driver.run_result.stop_reason));
      Alcotest.(check string) "turn 2 final answer" "completed after rollover"
        (Llm_provider.Types.text_of_content selected2.Keeper_turn_driver.run_result.response.content);
      Alcotest.(check int) "turn 2 sent one shrunk request" 1 (List.length !requests);
      (match !turn2_window with
       | Some
           { Runtime_model_input_tail_window.transmitted_atoms = 1
           ; model_input_front = Model_input_front.Stored.At_atom { message = 3; digest = _ }
           } -> ()
       | Some _ | None ->
         Alcotest.fail "turn 2 must shrink carried window to the single unread round at msg 3");
      Alcotest.(check bool) "turn 2 keeps the unread tool result verbatim" true
        (contains ~needle:"saved-tool-value" (List.hd !requests)))
;;

(* #58097: message op crossing 400k mid-turn (380k -> 401,120) sends zero
   subsequent over-limit requests; heartbeat rollover is preserved; runs with
   no lane continuation still run to size refusal; unreported usage invents no
   counts. *)
let test_message_op_mid_turn_crossing_and_lane_policies () =
  with_non_rejecting_400k_provider (fun ~sw ~net ~root ~requests ~steps ->
    let run_case ~keeper_name ?runtime_retry_deferral case_steps =
      requests := [];
      steps := case_steps;
      let tool_calls = ref 0 in
      let tool = make_rollover_lookup_tool tool_calls in
      let result =
        Keeper_turn_driver.run_named
          ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
          ~raw_trace:None
          ~walk_owner:Keeper_walk_owner.One_shot_walk
          ~keeper_name
          ~runtime_id:"glm_lane"
          ~base_path:root
          ~media_store:(Agent_core.History.Memory_store.create ())
          ~goal:"run lookup"
          ~system_prompt:"Use lookup to read values."
          ~agent_core_tools:[ tool ]
          ~hooks:(turn_context_hooks ())
          ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
          ?runtime_retry_deferral
          ~sw ~net ()
      in
      result, List.length !requests, !tool_calls
    in
    let msg_deferral =
      { Keeper_walk_deferral.continuation = resume_chat_operation; on_deferred = ignore }
    in
    let hb_deferral =
      { Keeper_walk_deferral.continuation = Keeper_walk_deferral.Restart_cycle; on_deferred = ignore }
    in
    (match
       run_case ~keeper_name:"msg-op-mid-turn" ~runtime_retry_deferral:msg_deferral
         [ Non_rejecting_tool_call (Some 380_000)
         ; Non_rejecting_tool_call (Some 401_120)
         ; Non_rejecting_tool_call (Some 415_000)
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Rolled_over { peak_tokens; input_limit; _ }; _ }; _ }
     , call_count
     , tools_ran ->
       Alcotest.(check int) "mid-turn crossing stops with zero extra calls" 2 call_count;
       Alcotest.(check int) "mid-turn crossing keeps both tool results" 2 tools_ran;
       Alcotest.(check int) "mid-turn crossing peak" 401_120 peak_tokens;
       Alcotest.(check int) "mid-turn crossing limit" 400_000 input_limit
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "mid-turn crossing inside message operation must roll over");
    (match
       run_case ~keeper_name:"hb-rollover-preserved" ~runtime_retry_deferral:hb_deferral
         [ Non_rejecting_tool_call (Some 442_312)
         ; Non_rejecting_tool_call (Some 450_000)
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Rolled_over { peak_tokens = 442_312; input_limit = 400_000; _ }; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "heartbeat rollover preserved" 1 call_count
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "heartbeat rollover must remain preserved");
    (match
       run_case ~keeper_name:"no-lane-continuation"
         [ Non_rejecting_tool_call (Some 442_312)
         ; Non_rejecting_final (Some 450_000, "no-lane completed")
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Completed _; response; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "no-lane run does not roll over" 2 call_count;
       Alcotest.(check string) "no-lane final text" "no-lane completed"
         (Llm_provider.Types.text_of_content response.content)
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "run without lane continuation should complete without rollover");
    (match
       run_case ~keeper_name:"msg-op-uncounted-usage" ~runtime_retry_deferral:msg_deferral
         [ Non_rejecting_tool_call None
         ; Non_rejecting_final (None, "uncounted completed")
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Completed _; response; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "unreported usage does not fabricate counts" 2 call_count;
       Alcotest.(check string) "unreported usage final text" "uncounted completed"
         (Llm_provider.Types.text_of_content response.content)
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "unreported usage must continue without synthetic token counts"))
;;

let suites =
  [ ( "spare_lane"
    , [ Alcotest.test_case "an operator walk goes on into the spare lane" `Quick
            test_an_operator_walk_goes_on_into_the_spare_lane
      ; Alcotest.test_case "a full HTTP account passes only a turn with a spare" `Quick
            test_a_full_http_account_passes_only_a_turn_with_a_spare
      ; Alcotest.test_case "a short 429 on a lone candidate sends an operator turn to the spare"
            `Quick test_a_short_429_on_a_lone_candidate_sends_an_operator_turn_to_the_spare
      ; Alcotest.test_case "an order off the spare keeps its turns to itself" `Quick
          test_an_order_off_the_spare_keeps_its_turns_to_itself
      ; Alcotest.test_case "without a spare an operator walk keeps its lane" `Quick
            test_without_a_spare_an_operator_walk_keeps_its_lane
      ; Alcotest.test_case "an effect fence holds the walk before the spare" `Quick
            test_an_effect_fence_holds_the_walk_before_the_spare
      ; Alcotest.test_case "only an operator turn spills" `Quick test_only_an_operator_turn_spills
      ; Alcotest.test_case "run_named spills only for an operator turn" `Quick
            test_run_named_spills_only_for_an_operator_turn
      ; Alcotest.test_case "native isolation permits only an authorized alternative" `Quick
            test_native_isolation_in_run_named
      ; Alcotest.test_case "a spare candidate serves while every own candidate rests" `Quick
            test_a_spare_candidate_serves_while_every_own_candidate_rests
      ; Alcotest.test_case "a Gate retry cannot restore a removed spare"
            `Quick test_a_gate_retry_cannot_restore_a_removed_spare
      ; Alcotest.test_case "a Gate retry follows its Keeper's current assignment"
            `Quick test_a_gate_retry_follows_the_keepers_current_assignment
      ; Alcotest.test_case "a marked own candidate stays ahead of the spare" `Quick
            test_a_marked_own_candidate_stays_ahead_of_the_spare
      ; Alcotest.test_case "a resumed operator walk reaches the failed runtime after the spare"
            `Quick test_a_resumed_operator_walk_reaches_the_failed_runtime_after_the_spare
      ; Alcotest.test_case "an image turn does not lead with a spare behind an own candidate"
            `Quick test_an_image_turn_does_not_lead_with_a_spare_behind_an_own_candidate
      ; Alcotest.test_case "the dispatch snapshot holds the spare candidates" `Quick
            test_the_dispatch_snapshot_holds_the_spare_candidates
      ; Alcotest.test_case "a restored direct retry keeps its spare candidate" `Quick
            test_a_restored_direct_retry_keeps_its_spare_candidate
      ; Alcotest.test_case "a restored suffix keeps its spare candidates" `Quick
            test_a_restored_suffix_keeps_its_spare_candidates
      ] )
  ; ( "message_operation_input_limit_rollover"
    , [ Alcotest.test_case "past_input_limit_of_deferral enables rollover for heartbeat and message ops" `Quick
            test_past_input_limit_of_deferral
      ; Alcotest.test_case "message op rolls over at declared input limit and shrinks on turn 2" `Quick
            test_message_op_rolls_over_and_continues_on_non_rejecting_provider
      ; Alcotest.test_case "message op mid-turn crossing, heartbeat preservation, and unreported usage" `Quick
            test_message_op_mid_turn_crossing_and_lane_policies
      ] )
  ; ( "model_retry"
    , [ Alcotest.test_case "eligible runtime serves the replay and next round" `Quick
            (test_model_retry_uses_eligible_runtime Calls_a_tool)
      ; Alcotest.test_case "refusing model retry owns the wait without replaying the tool" `Quick
            (test_model_retry_uses_eligible_runtime Refuses)
      ; Alcotest.test_case "an answer cut short goes on with the model that gave it" `Quick
            (test_model_retry_uses_eligible_runtime Is_cut_short)
      ; Alcotest.test_case "requires the same endpoint and protocol" `Quick
            test_model_retry_requires_same_endpoint
      ] )
  ]
