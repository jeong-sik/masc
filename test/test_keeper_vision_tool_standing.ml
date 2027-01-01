open Test_keeper_vision_tool_fixture

module Vt = Masc.Keeper_vision_tool

(* Only [p1] reads images. No seat names it, and its order is no Keeper's. *)
let unnamed_vision_runtime_toml =
  no_image_runtime_toml ^ {|
[providers.p1]
protocol = "ollama-http"
endpoint = "https://p1.example/v1"

[runtime.orders.pictures]
steps = [{ service = "p1", model = "vision-a" }]

[runtime.services.p1.models.vision-a]
max-context = 4096
tools-support = false

[runtime.services.p1.models.vision-a.capabilities]
supports-image-input = true
|}

(* A candidate whose account answered a hard quota rejection moves
   behind the live ones; a success on that account clears the observation. *)
let test_vision_candidates_follow_quota_window () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let now = Unix.gettimeofday () in
      let scope id =
        match Runtime.get_runtime_by_id id with
        | Some rt -> Runtime_instance.quota_scope_of_runtime rt
        | None -> failwith ("missing runtime " ^ id)
      in
      assert (Vt.vision_runtime_ids ~now = [ "p1.vision-a"; "p2.vision-b" ]);
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(scope "p1.vision-a");
      assert (Vt.vision_runtime_ids ~now = [ "p2.vision-b"; "p1.vision-a" ]);
      Runtime_quota_window.note_succeeded ~scope:(scope "p1.vision-a");
      assert (Vt.vision_runtime_ids ~now = [ "p1.vision-a"; "p2.vision-b" ])))

let vision_has_rate (runtime : Runtime_instance.t) =
  match Runtime_candidate_backpressure.candidate_backpressure
    ~now:(Time_compat.now ()) ~candidate:runtime.candidate_backpressure with
  | Some {rate_limit=Some _; _} -> true
  | Some {rate_limit=None; _} | None -> false

let with_vision_standing ?(runtime_text=vision_failover_runtime_toml) f =
  with_temp_runtime_toml runtime_text (fun () ->
    Runtime_quota_window.reset_for_testing ();
    let a = vision_standing_runtime "p1.vision-a" in
    let b = vision_standing_runtime "p2.vision-b" in
    List.iter (fun (rt : Runtime_instance.t) ->
      Runtime_candidate_backpressure.For_testing.reset ~candidate:rt.candidate_backpressure) [a;b];
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let run ?runtime_id ?exclude_runtime_ids complete =
          Vt.run_vision ?runtime_id ?exclude_runtime_ids ~complete ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
            ~image:(readable "\x89PNG\r\n\x1a\nraw") () in
        f ~a ~b ~run))))

let vision_rate_error = Llm_provider.Http_error.HttpError
  {code=429; body=Received {|{"error":{"retry_after":180}}|}; retry_after_header=Some 360.0}

let test_vision_dispatch_reads_existing_candidate_rate () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    Runtime_candidate_backpressure.note_rate_limit ~candidate:a.candidate_backpressure
      ~retry_after:(Some 180.0);
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      Ok (ok_response "available candidate answered") in
    ignore (run complete);
    Alcotest.(check (list string)) "actual dispatch skips the rate-limited head"
      ["vision-b"] (List.rev !calls);
    Alcotest.(check bool) "a different candidate's answer preserves head evidence" true (vision_has_rate a))

let test_vision_typed_quota_and_candidate_rate_have_distinct_scope () =
  let credentials = {|
[providers.p1.credentials]
type = "env"
key = "VISION_SHARED_TEST_KEY"
[providers.p2.credentials]
type = "env"
key = "VISION_SHARED_TEST_KEY"
|} in
  with_env "VISION_SHARED_TEST_KEY" "synthetic-no-network" (fun () ->
    with_vision_standing ~runtime_text:(vision_failover_runtime_toml ^ credentials)
      (fun ~a ~b ~run ->
        let scope = Runtime_instance.quota_scope_of_runtime a in
        Alcotest.(check bool) "fixture siblings share the quota owner" true
          (Runtime_quota_window.scope_equal scope (Runtime_instance.quota_scope_of_runtime b));
        let refusal error ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () = Error error in
        ignore (run ~runtime_id:a.id (refusal vision_rate_error));
        Alcotest.(check bool) "coarse 429 leaves shared account quota available" false
          (Runtime_quota_window.is_exhausted ~scope ~now:(Time_compat.now ()));
        Alcotest.(check bool) "coarse 429 affects only attempted candidate" false (vision_has_rate b);
        (* The 429's Retry-After holds [a] until it ends: choosing it by id
           does not call it. The typed quota cases below have to reach it, so the
           hold is cleared after that is checked. *)
        let must_not_call ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          Alcotest.fail "a runtime held by its Retry-After was called" in
        (* The response belongs to this reader, but it could have been
           sent before the 429. Its arrival cannot release the reader. *)
        Runtime_candidate_standing.observe
          ~candidate:(Some a.candidate_backpressure)
          ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime a))
          (Runtime_candidate_standing.Answered { started_at = Some Float.infinity });
        (match run ~runtime_id:a.id must_not_call with
         | Vt.Vo_runtimes_held _ -> ()
         | _ -> Alcotest.fail "a runtime held by its Retry-After was not answered as held");
        Runtime_candidate_backpressure.For_testing.reset ~candidate:a.candidate_backpressure;
        List.iter (fun retry_after ->
          Runtime_quota_window.reset_for_testing ();
          let before = Time_compat.now () in
          ignore (run ~runtime_id:a.id (refusal (Llm_provider.Http_error.ProviderFailure
            {kind=Hard_quota {retry_after}; message="typed provider account refusal"})));
          let after = Time_compat.now () in
          Alcotest.(check bool) "typed quota reaches shared account" true
            (Runtime_quota_window.is_exhausted ~scope:(Runtime_instance.quota_scope_of_runtime b) ~now:after);
          match retry_after, Runtime_quota_window.active_until ~scope ~now:after with
          | None,None -> ()
          | Some seconds,Some reset ->
            Alcotest.(check bool) "typed provider duration is preserved as an absolute reset" true
              (reset >= before +. seconds && reset <= after +. seconds)
          | None,Some _ | Some _,None -> Alcotest.fail "typed quota reset was invented or lost")
          [None;Some 180.0]))

(* The image is not sent without the key of the account: the next account reads
   it. When the seat names that account alone, or no order and no seat names it
   and no other account reads images, the answer says why nobody does. So does
   the answer to a request for that account by its id. *)
let test_vision_goes_past_an_account_without_its_key () =
  with_vision_standing (fun ~a:_ ~b:_ ~run ->
    let path = match !runtime_config_stack with
      | path::_ -> path | [] -> Alcotest.fail "missing fixture config" in
    let called = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      called := config.Llm_provider.Provider_config.model_id :: !called;
      Ok (ok_response "the next account answered") in
    let without_its_key = {|
[providers.p1.credentials]
type = "file"
path = "/nowhere/no-such-key"
|} in
    let run_on settings =
      write_file path settings;
      (match Runtime.init_default_degraded_report ~config_path:path with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      run complete in
    (match run_on (vision_failover_runtime_toml ^ without_its_key) with
     | Vt.Vo_ok _ -> ()
     | _ -> Alcotest.fail "the next account did not read the image");
    List.iter (fun (settings, said) ->
      match run_on settings with
      | Vt.Vo_no_runtime why ->
        Alcotest.(check bool) ("the answer says why: " ^ why) true
          (String_util.contains_substring why said)
      | _ -> Alcotest.fail "the account without its key was asked to read the image")
      [ ( vision_failover_runtime_toml ^ without_its_key
          ^ "[runtime.media]\nvision_reader = { service = \"p1\", model = \"vision-a\" }\n"
        , "cannot: the API key file is missing" )
      ; ( unnamed_vision_runtime_toml ^ without_its_key
        , "can be called: p1.vision-a: the API key file is missing" ) ];
    (match run ~runtime_id:"p1.vision-a" complete with
     | Vt.Vo_invalid_request why ->
       Alcotest.(check string) "the account asked for by its id"
         "requested runtime cannot be called: the API key file is missing" why
     | _ -> Alcotest.fail "the account asked for by its id was not refused");
    Alcotest.(check (list string)) "nobody is asked without a key" ["vision-b"] !called)

let test_vision_inflight_rate_stays_on_frozen_candidate () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    let rebound = ref None in
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      let model = config.Llm_provider.Provider_config.model_id in
      calls := model :: !calls;
      if String.equal model "vision-a" then (
        let path = match !runtime_config_stack with
          | path::_ -> path | [] -> Alcotest.fail "missing fixture config" in
        let updated = String.concat "https://rebound.example/v1"
          (Str.split_delim (Str.regexp_string "https://p1.example/v1") vision_failover_runtime_toml) in
        (match Runtime_config_commit.save_config_text ~runtime_config_path:path updated with
         | Ok _ -> () | Error detail -> Alcotest.fail detail);
        rebound := Some (vision_standing_runtime a.id);
        Error vision_rate_error)
      else Ok (ok_response "fallback answered old request") in
    ignore (run complete);
    Alcotest.(check (list string)) "frozen walk completes through its fallback" ["vision-a";"vision-b"] (List.rev !calls);
    let replacement = match !rebound with Some rt -> rt | None -> Alcotest.fail "catalog was not rebound" in
    Alcotest.(check bool) "rebound runtime owns a new candidate" false
      (a.candidate_backpressure == replacement.candidate_backpressure);
    Alcotest.(check bool) "old response records the actual old candidate" true (vision_has_rate a);
    Alcotest.(check bool) "old response does not mark replacement candidate" false (vision_has_rate replacement))

(* An image runtime whose provider stated a reset is not called before it. When
   every one waits, the tool names the earliest time instead of answering
   "no runtime". *)
let test_vision_every_runtime_held_answers_held () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        let now = Unix.gettimeofday () in
        let hold id resets_at =
          Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime (vision_standing_runtime id))
            ~resets_at in
        let earliest = now +. 1800.0 in
        hold "p1.vision-a" (now +. 3600.0);
        hold "p2.vision-b" earliest;
        Alcotest.(check (list string)) "held runtimes are not walked" []
          (Vt.vision_runtime_ids ~now);
        let meta = make_meta "vision-every-runtime-held" in
        let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          Ok (ok_response "a held runtime answered") in
        let outcome, raw =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
              let outcome =
                Vt.run_vision ~complete ~sw ~clock ~net ~query:"read the screenshot"
                  ~image:(readable "\x89PNG\r\n\x1a\nraw") () in
              outcome, Vt.handle ~complete ~sw ~clock ~net ~meta ~args:(artifact_args handle) ()))
        in
        Alcotest.(check int) "no held runtime is called" 0 !calls;
        (match outcome with
         | Vt.Vo_runtimes_held { until } ->
           Alcotest.(check (float 0.0)) "the earliest stated reset" earliest until
         | _ -> Alcotest.fail "every runtime held was not answered as held");
        let json = json_of_output raw in
        Alcotest.(check string) "tool error names the hold" "runtimes_held"
          (assoc_string "error" json);
        Alcotest.(check string) "a hold is a dependency wait" "dependency_unavailable"
          (assoc_string "failure_class" json))))

(* A held runtime is not called by any path. Chosen by id, or left alone after
   the turn's spent runtimes, it answers the hold. A walk whose callable runtime
   fails ends on that runtime's failure: the held runtime gave no verdict to
   stand in for it, and a hold answered there would tell the reader to wait for
   days after one timeout. *)
let test_vision_held_runtime_is_not_called_by_any_path () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    let a_reset = Unix.gettimeofday () +. 3600.0 in
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Runtime_instance.quota_scope_of_runtime a) ~resets_at:a_reset;
    let calls = ref [] in
    let refuse ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      Error (Llm_provider.Http_error.HttpError
        { code = 400
        ; body = Received {|{"error":{"code":"1210","message":"max_tokens illegal"}}|}
        ; retry_after_header = None }) in
    let held label outcome =
      match outcome with
      | Vt.Vo_runtimes_held { until } -> Alcotest.(check (float 0.0)) label a_reset until
      | _ -> Alcotest.fail (label ^ ": the held runtime was not answered as held") in
    held "chosen by id" (run ~runtime_id:a.id refuse);
    held "left after the spent runtime" (run ~exclude_runtime_ids:[ "p2.vision-b" ] refuse);
    Alcotest.(check (list string)) "neither path calls the held runtime" [] !calls;
    (match run refuse with
     | Vt.Vo_provider _ -> ()
     | Vt.Vo_runtimes_held _ ->
       Alcotest.fail "a held runtime hid the callable runtime's failure"
     | _ -> Alcotest.fail "a failed walk did not end on the callable runtime's failure");
    Alcotest.(check (list string)) "only the callable runtime is called" [ "vision-b" ]
      (List.rev !calls))

let test_vision_402_marks_the_account_exhausted_and_moves_on () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        let meta = make_meta "vision-402-failover" in
        let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
        let scope id =
          match Runtime.get_runtime_by_id id with
          | Some rt -> Runtime_instance.quota_scope_of_runtime rt
          | None -> failwith ("missing runtime " ^ id)
        in
        let calls = ref 0 in
        let models = ref [] in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
          incr calls;
          models := config.Llm_provider.Provider_config.model_id :: !models;
          if !calls = 1 then
            Error
              (Llm_provider.Http_error.HttpError
                 { code = 402
                 ; body = Llm_provider.Http_error.Received "{\"error\":{\"message\":\"Insufficient Balance\"}}"
                 ; retry_after_header = None
                 })
          else Ok (ok_response "second account answered")
        in
        let raw =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.handle
                ~complete
                ~sw
                ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env)
                ~meta
                ~args:(artifact_args handle)
                ()))
        in
        let json = json_of_output raw in
        assert (!calls = 2);
        assert (List.rev !models = [ "vision-a"; "vision-b" ]);
        assert (String.equal (assoc_string "text" json) "second account answered");
        let now = Unix.gettimeofday () in
        assert (Runtime_quota_window.is_exhausted ~scope:(scope "p1.vision-a") ~now);
        assert (not (Runtime_quota_window.is_exhausted ~scope:(scope "p2.vision-b") ~now));
        assert (Vt.vision_runtime_ids ~now = [ "p2.vision-b"; "p1.vision-a" ]))))

let suites =
  [ ( "accounts and rates"
    , [ Alcotest.test_case "vision candidates follow quota window" `Quick test_vision_candidates_follow_quota_window
      ; Alcotest.test_case "vision 402 marks the account exhausted and moves on" `Quick test_vision_402_marks_the_account_exhausted_and_moves_on
      ; Alcotest.test_case "vision dispatch reads existing candidate rate" `Quick test_vision_dispatch_reads_existing_candidate_rate
      ; Alcotest.test_case "vision typed quota and candidate rate have distinct scope" `Quick test_vision_typed_quota_and_candidate_rate_have_distinct_scope
      ; Alcotest.test_case "vision inflight rate stays on frozen candidate" `Quick test_vision_inflight_rate_stays_on_frozen_candidate
      ; Alcotest.test_case "vision goes past an account without its key" `Quick test_vision_goes_past_an_account_without_its_key
      ; Alcotest.test_case "vision every runtime held answers held" `Quick test_vision_every_runtime_held_answers_held
      ; Alcotest.test_case "vision held runtime is not called by any path" `Quick test_vision_held_runtime_is_not_called_by_any_path
      ] )
  ]
