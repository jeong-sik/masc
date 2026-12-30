open Test_keeper_vision_tool_fixture

module Vt = Masc.Keeper_vision_tool

let test_failed_vision_candidates_keep_private_response_evidence () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun base_path ->
      let replies = ["~private-first-response~"; {|{"text":42,"private":"~second-response~"}|}] in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        let raw = List.nth replies !calls in
        incr calls;
        Ok (text_response raw)
      in
      let outcome = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        Vt.run_vision ~base_path ~complete ~tool_use_id:"original-image-call"
          ~trace_id:"original-image-trace" ~sw ~clock:env#clock ~net:env#net
          ~query:"describe" ~image:(readable "\x89PNG\r\n\x1a\nraw") ())) in
      let detail = match outcome with
        | Vt.Vo_invalid_structured_response detail -> detail
        | _ -> failwith "both invalid candidate responses must remain failures" in
      assert (!calls=2);
      assert (not (String.contains detail '~'));
      let directory = Masc.Structured_response_evidence.record_path ~base_path
          (Masc.Structured_response_evidence.invocation_id ()) |> Filename.dirname in
      let rows = Sys.readdir directory |> Array.to_list
        |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
        |> List.map (fun name -> Fs_compat.load_file (Filename.concat directory name)
          |> Yojson.Safe.from_string) in
      assert (List.length rows=2);
      let rows = List.sort (fun a b ->
        Int.compare Yojson.Safe.Util.(member "attempt_index" a |> to_int)
          Yojson.Safe.Util.(member "attempt_index" b |> to_int)) rows in
      let first_invocation = assoc_string "invocation_id" (List.hd rows) in
      List.iteri (fun index row ->
        assert (assoc_string "raw_preview" row = List.nth replies index);
        assert (assoc_string "invocation_id" row = first_invocation);
        assert (assoc_string "runtime_id" row = List.nth ["p1.vision-a";"p2.vision-b"] index);
        assert (assoc_string "tool_use_id" row = "original-image-call");
        assert (assoc_string "trace_id" row = "original-image-trace")) rows;
      assert (String_util.contains_substring detail
        (assoc_string "evidence_id" (List.nth rows 1)))))
;;

let test_explicit_vision_runtime_selection () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-selected" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let run selected response =
          let calls = ref [] in
          let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
            calls := config.Llm_provider.Provider_config.model_id :: !calls;
            response
          in
          let args = match artifact_args handle with
            | `Assoc fields -> `Assoc (("runtime_id", selected) :: fields)
            | _ -> failwith "artifact fixture must be an object"
          in
          let raw = Vt.handle ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~meta ~args () in
          json_of_output raw, List.rev !calls
        in
        let json, calls = run (`String "p2.vision-b") (Ok (ok_response "selected reader")) in
        assert (calls = ["vision-b"]);
        assert (assoc_string "runtime_id" json = "p2.vision-b");
        assert (assoc_string "text" json = "selected reader");
        let json, calls = run (`String "p2.vision-b")
          (Error (Llm_provider.Http_error.HttpError
            { code = 500; body = Llm_provider.Http_error.Received "selected unavailable"; retry_after_header = None })) in
        assert (calls = ["vision-b"]);
        assert (assoc_string "error" json = "provider_error");
        List.iter (fun (selected, code) ->
          let json, calls = run selected (Ok (ok_response "must not run")) in
          assert (calls = []);
          assert (assoc_string "error" json = code))
          [`String "missing.vision", "invalid_request";
           `String "", "invalid_args"; `Int 1, "invalid_args"; `Null, "invalid_args"]))))

let test_retryable_provider_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let transient_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "transient_provider_error"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_transient =
        metric_value Keeper_metrics.VisionCandidateAttempts
          ~labels:transient_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
        else Ok (ok_response "second runtime answered")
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
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate transient_provider_error"
        before_transient
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:transient_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels)))

(* 2026-09-12, msx-retro-mania: one candidate answered malformed JSON under
   json_object (unescaped quotes inside the string value) and the walk
   returned that reply as its final verdict -- the terminal composition
   above it killed the whole turn. A broken structured reply is as
   candidate-local as a length stop: which backends break JSON escaping
   differs per model, and the walk exists to move on. *)
let test_invalid_structured_response_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-invalid-json-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let invalid_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "invalid_structured_output"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_invalid =
        metric_value Keeper_metrics.VisionCandidateAttempts
          ~labels:invalid_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        if !calls = 1 then Ok (text_response "not-json")
        else Ok (ok_response "second runtime answered")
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
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert_metric_increment
        "vision_candidate invalid_structured_output"
        before_invalid
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:invalid_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:ok_labels)))

(* 2026-09-07: glm-coding.glm-4.6v answered HTTP 400 (max_tokens out of its
   range) and the walk stopped there, never reaching the local runtime behind
   it that takes the same pixels. A 400 is one binding's verdict, so the walk
   must advance -- and without the transient backoff, which is for outages. *)
let test_candidate_policy_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let policy_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "candidate_policy_error"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_policy =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 400
               ; body = Llm_provider.Http_error.Received "{\"error\":{\"code\":\"1210\",\"message\":\"max_tokens illegal\"}}"
               ; retry_after_header = None
               })
        else Ok (ok_response "second runtime answered")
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
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate candidate_policy_error"
        before_policy
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels)))

(* When every candidate answers 400 the walk still ends as a policy rejection
   carrying the last verdict, so a keeper learns the field, not "no runtime". *)
let test_policy_error_on_every_candidate_is_reported () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-exhausted" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        Error
          (Llm_provider.Http_error.HttpError
             { code = 400; body = Llm_provider.Http_error.Received "field refused"; retry_after_header = None })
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
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "policy_rejection");
      assert (String_util.contains_substring (assoc_string "detail" json) "field refused")))

(* Mixed order: a 400 the walk moved past, then a 500 on the last candidate.
   The outcome is the last candidate's -- what ended the walk -- and the 400
   verdict lives on the candidate counter, not in the tool result. *)
let test_policy_error_then_transient_reports_the_last_candidate () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-then-transient" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 400; body = Llm_provider.Http_error.Received "field refused"; retry_after_header = None })
        else
          Error
            (Llm_provider.Http_error.HttpError
               { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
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
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "dependency_unavailable");
      assert (String_util.contains_substring (assoc_string "detail" json) "down")))

let test_capacity_failover_preserves_image () =
  let errors =
    [ Llm_provider.Http_error.ProviderFailure
        { kind = Llm_provider.Http_error.Context_overflow { limit = Some 4096 }
        ; message = "image context exceeds this candidate"
        }
    ; Llm_provider.Http_error.HttpError
        { code = 413; body = Llm_provider.Http_error.Received "payload refused"; retry_after_header = None }
    ]
  in
  List.iter
    (fun error ->
      with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
        let calls = ref [] in
        let first_messages = ref None in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages ?tools:_ () =
          calls := config.Llm_provider.Provider_config.model_id :: !calls;
          match !first_messages with
          | None ->
            first_messages := Some messages;
            Error error
          | Some original ->
            assert (messages = original);
            assert
              (List.exists
                 (fun (message : Llm_provider.Types.message) ->
                   List.exists
                     (function Llm_provider.Types.Image _ -> true | _ -> false)
                     message.content)
                 messages);
            Ok (ok_response "image read on the next runtime")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw
                ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
                ~query:"read the screenshot" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
        (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "image read on the next runtime");
             assert (reading.runtime_id = "p2.vision-b");
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading")))
    errors

let test_capacity_exhaustion_retains_size_failure () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    let calls = ref 0 in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      Error
        (Llm_provider.Http_error.HttpError
           { code = 413; body = Llm_provider.Http_error.Received "payload refused"; retry_after_header = None })
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw
            ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~query:"read the screenshot" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (!calls = 2);
    match outcome with
    | Vt.Vo_provider { failure_class = Tool_result.Runtime_failure; detail } ->
      assert (String_util.contains_substring detail "413")
    | _ -> failwith "exhausted image capacity must remain a visible runtime failure")

let test_candidate_failover_is_not_cut_off_by_local_deadline () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-deadline-provider-error" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        Error
          (Llm_provider.Http_error.HttpError
             { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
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
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "dependency_unavailable")))

(* A 401 is one binding's key being refused; the next candidate carries its
   own key. It used to end the walk after one call. *)
let test_credential_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-credential-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let policy_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "candidate_policy_error"
        ]
      in
      let before_policy =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 401; body = Llm_provider.Http_error.Received "bad credentials"; retry_after_header = None })
        else Ok (ok_response "second runtime answered")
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
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate candidate_policy_error (401)"
        before_policy
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels)))

let test_accept_rejected_advances_to_the_next_candidate () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-accept-rejected" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        Error
          (Llm_provider.Http_error.AcceptRejected
             { reason = "provider rejected the image" })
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
      (* A refusal made before any call is this candidate's verdict, so the
         walk visits the next one; when every candidate refuses, the last
         refusal is the outcome. *)
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "policy_rejection")))

let test_accept_rejected_first_candidate_lets_the_second_answer () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-accept-rejected-then-answer" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        let model = config.Llm_provider.Provider_config.model_id in
        models := model :: !models;
        if String.equal model "vision-a"
        then
          Error
            (Llm_provider.Http_error.AcceptRejected
               { reason = "reasoning effort is not accepted by this candidate" })
        else Ok (ok_response "the second candidate answered")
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
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "text" json) "the second candidate answered")))

let test_vision_candidate_cancellation_does_not_failover () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    let calls = ref 0 in
    let cancelled = Eio.Cancel.Cancelled (Failure "cancel vision candidate") in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      raise cancelled
    in
    (try
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           ignore (Vt.run_vision ~complete ~sw ~clock:env#clock ~net:env#net
                     ~query:"inspect" ~image:(readable "\x89PNG\r\n\x1a\nprovider-cancel") ())));
       failwith "provider cancellation was swallowed"
     with
     | Eio.Cancel.Cancelled _ as observed -> assert (observed == cancelled));
    assert (!calls = 1))

(* Verdict vrf-5378dc2e (2026-09-14): the join must be readable from the
   ledger itself, not from the caller's narrative. Every candidate arm opens
   with a start row and closes with its attempt row, both carrying the
   parent call's tool_use_id/trace_id. *)
let vision_candidate_rows () =
  match Masc.Keeper_tool_call_log.read_recent ~keeper_name:"system" ~n:50 () with
  | Ok rows ->
    List.filter_map
      (fun row ->
        match Yojson.Safe.Util.member "tool" row with
        | `String "vision_candidate" -> Some row
        | _ -> None)
      rows
  | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) ->
    failwith ("tool call index unavailable: " ^ detail)

let row_input_fields row =
  match Yojson.Safe.Util.member "input" row with
  | `Assoc fields -> fields
  | other ->
    failwith ("vision_candidate input is not an object: " ^ Yojson.Safe.to_string other)

let row_string_field key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> s
  | _ -> failwith ("vision_candidate input missing string field: " ^ key)

let row_int_field key fields =
  match List.assoc_opt key fields with
  | Some (`Int i) -> i
  | _ -> failwith ("vision_candidate input missing int field: " ^ key)

let row_top_string row key =
  match Yojson.Safe.Util.member key row with
  | `String s -> s
  | _ -> failwith ("vision_candidate row missing " ^ key)

let row_duration_ms row =
  Yojson.Safe.Util.(member "duration_ms" row |> to_number)

let with_candidate_row_ledger f =
  with_temp_base (fun base ->
    Masc.Keeper_tool_call_log.reset_for_testing ();
    Masc.Keeper_tool_call_log.init ~base_path:base ();
    Fun.protect
      ~finally:(fun () -> Masc.Keeper_tool_call_log.reset_for_testing ())
      f)

let test_candidate_rows_join_parent_tool_call () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_candidate_row_ledger (fun () ->
      with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "0" (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          if !calls = 1 then
            Error
              (Llm_provider.Http_error.HttpError
                 { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
          else Ok (ok_response "second runtime answered")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~tool_use_id:"call-vision-join"
                ~trace_id:"trace-vision-join" ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        (match outcome with
         | Vt.Vo_ok reading -> assert (reading.runtime_id = "p2.vision-b")
         | _ -> failwith "expected the walk to reach the second candidate");
        let rows = vision_candidate_rows () in
        assert (List.length rows = 4);
        let events =
          List.map
            (fun row -> row_input_fields row |> row_string_field "result")
            rows
        in
        assert (events = [ "started"; "error"; "started"; "ok" ]);
        List.iter
          (fun row ->
            assert (row_top_string row "tool_use_id" = "call-vision-join");
            assert (row_top_string row "trace_id" = "trace-vision-join"))
          rows;
        match rows with
        | [ start_a; error_a; start_b; ok_b ] ->
          assert (row_top_string start_a "record_kind" = "lifecycle_event");
          assert (row_top_string error_a "record_kind" = "lifecycle_event");
          assert (row_top_string error_a "wire_outcome" = "error");
          assert (row_top_string start_b "record_kind" = "lifecycle_event");
          assert (row_top_string ok_b "record_kind" = "lifecycle_event");
          assert (row_top_string ok_b "wire_outcome" = "ok");
          assert
            (row_string_field "runtime_id" (row_input_fields start_a)
             = "p1.vision-a");
          assert (row_int_field "attempt_index" (row_input_fields start_a) = 0);
          assert
            (row_int_field "candidate_count" (row_input_fields start_a) = 2);
          assert
            (row_string_field "reason" (row_input_fields error_a)
             = "transient_provider_error");
          assert
            (row_string_field "runtime_id" (row_input_fields start_b)
             = "p2.vision-b");
          assert (row_int_field "attempt_index" (row_input_fields start_b) = 1);
          assert
            (row_string_field "runtime_id" (row_input_fields ok_b)
             = "p2.vision-b");
          (* The row that ends an arm says how long the arm took. *)
          assert (row_duration_ms error_a > 0.0);
          assert (row_duration_ms ok_b > 0.0)
        | _ -> failwith "unexpected vision_candidate row shape")))

(* The repro's exact shape: the parent cancels the in-flight provider call.
   Before this the walk re-raised with no row at all; now the arm leaves the
   start row and a cancelled row, both joined to the parent call. *)
let test_cancelled_candidate_leaves_start_and_cancelled_rows () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_candidate_row_ledger (fun () ->
      let calls = ref 0 in
      (* A real cancellation, not a [Cancelled] value raised by hand:
         [complete] cancels the context the walk runs in, so the cancelled
         row is written from a fiber whose context is cancelled. The append
         guard yields before each ledger write, standing in for the store's
         mutex held by another writer -- the one place that write suspends.
         Written without protection, the row is lost at that yield. *)
      (try
         Eio_main.run (fun env ->
           Dated_jsonl.set_append_guard (fun append ->
             Eio.Fiber.yield ();
             append ());
           Fun.protect
             ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
             (fun () ->
               Eio.Switch.run (fun sw ->
                 Eio.Cancel.sub (fun walk ->
                   let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
                     incr calls;
                     Eio.Cancel.cancel walk (Failure "cancel vision candidate");
                     Eio.Fiber.check ();
                     failwith "a cancelled context did not raise at its check"
                   in
                   ignore (Vt.run_vision ~complete ~sw ~clock:env#clock ~net:env#net
                             ~tool_use_id:"call-vision-cancel"
                             ~query:"inspect" ~image:(readable "\x89PNG\r\n\x1a\nprovider-cancel") ())))));
         failwith "provider cancellation was swallowed"
       with
       | Eio.Cancel.Cancelled _ -> ());
      assert (!calls = 1);
      let rows = vision_candidate_rows () in
      assert (List.length rows = 2);
      let events =
        List.map
          (fun row -> row_input_fields row |> row_string_field "result")
          rows
      in
      assert (events = [ "started"; "cancelled" ]);
      assert (row_top_string (List.hd rows) "record_kind" = "lifecycle_event");
      let cancelled_row = List.nth rows 1 in
      assert (row_top_string cancelled_row "record_kind" = "lifecycle_event");
      assert (row_top_string cancelled_row "wire_outcome" = "error");
      let fields = row_input_fields cancelled_row in
      assert (row_string_field "runtime_id" fields = "p1.vision-a");
      assert (row_string_field "reason" fields = "parent_cancelled");
      assert (row_duration_ms cancelled_row > 0.0);
      assert (row_top_string cancelled_row "tool_use_id" = "call-vision-cancel")))

let vision_output_limit_runtime_toml =
  {|
[runtime]
default = "main"
[providers.p1]
protocol = "openai-compatible-http"
endpoint = "https://p1.example/v1"
[providers.p2]
protocol = "openai-compatible-http"
endpoint = "https://p2.example/v1"
[runtime.orders.main]
steps = [{ service = "p1", model = "vision-a", max-tokens = 65536 }]
[runtime.orders.vision-b]
steps = [{ service = "p2", model = "vision-b", max-tokens = 60000 }]
[runtime.services.p1.models.vision-a]
max-context = 131072
tools-support = false
[runtime.services.p1.models.vision-a.capabilities]
max-output-tokens = 32768
supports-image-input = true
supports-multimodal-inputs = true
[runtime.services.p2.models.vision-b]
max-context = 131072
tools-support = false
[runtime.services.p2.models.vision-b.capabilities]
max-output-tokens = 49152
supports-image-input = true
supports-multimodal-inputs = true
|}

let limited_vision_a = "p1.vision-a-max-tokens-65536"

let limited_vision_b = "p2.vision-b-max-tokens-60000"

let test_max_tokens_failover_preserves_image_and_candidate_wire_limits () =
  let well_formed_cut =
    { (ok_response "partial answer") with stop_reason = Agent_core.Types.MaxTokens }
  in
  List.iter
    (fun cut ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        let calls = ref [] in
        let first_messages = ref None in
        let limit_labels =
          [ "runtime_id", limited_vision_a; "result", "error"; "reason", "output_token_limit" ]
        in
        let before_limit =
          metric_value Keeper_metrics.VisionCandidateAttempts ~labels:limit_labels
        in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages ?tools:_ () =
          let requested, ceiling =
            match config.Llm_provider.Provider_config.model_id with
            | "vision-a" -> 65536, 32768
            | "vision-b" -> 60000, 49152
            | _ -> failwith "unexpected vision candidate"
          in
          assert (config.max_tokens = Some requested);
          let wire =
            Llm_provider.Backend_openai.build_request_assoc ~config ~messages ()
          in
          assert (Yojson.Safe.Util.member "max_tokens" wire = `Int ceiling);
          calls := config.model_id :: !calls;
          match !first_messages with
          | None -> first_messages := Some messages; Ok cut
          | Some original ->
            assert (messages = original);
            assert
              (List.exists
                 (fun (message : Llm_provider.Types.message) ->
                   List.exists
                     (function Llm_provider.Types.Image _ -> true | _ -> false)
                     message.content)
                 messages);
            Ok (ok_response "complete screenshot reading")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
        assert_metric_increment "one output limit despite duplicate configured candidate"
          before_limit
          (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:limit_labels);
        (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "complete screenshot reading");
             assert (reading.runtime_id = limited_vision_b);
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading")))
    [ truncated_json_response ~stop_reason:Agent_core.Types.MaxTokens; well_formed_cut ]

let test_max_tokens_exhaustion_remains_visible_tool_failure () =
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-output-exhausted" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        calls := config.Llm_provider.Provider_config.model_id :: !calls;
        Ok (truncated_json_response ~stop_reason:Agent_core.Types.MaxTokens)
      in
      let raw =
        Eio_main.run (fun env ->
          Eio.Switch.run (fun sw ->
            Vt.handle ~complete ~sw ~clock:(Eio.Stdenv.clock env)
              ~net:(Eio.Stdenv.net env) ~meta ~args:(artifact_args handle) ()))
      in
      let json = json_of_output raw in
      assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
      assert (assoc_string "error" json = "truncated_extraction");
      assert (assoc_string "failure_class" json = "runtime_failure")))

let test_non_length_response_does_not_trigger_vision_failover () =
  (* A Refusal or ContentFilter stop is the model answering "no"; re-rolling
     the same pixels on the next candidate cannot change that verdict. *)
  List.iter
    (fun stop_reason ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          Ok { (ok_response "must not be accepted after refusal") with stop_reason }
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (!calls = 1);
        match outcome with
        | Vt.Vo_provider { failure_class = Tool_result.Policy_rejection; _ } -> ()
        | _ -> failwith "provider refusal must retain its terminal policy classification"))
    [ Agent_core.Types.Refusal; Agent_core.Types.ContentFilter ]

(* A finished reply (EndTurn) whose JSON broke mid-string is the json_object
   flake, not a verdict: the walk advances, and when every candidate breaks
   the same way the exhausted walk still reports the typed failure. *)
let test_end_turn_broken_json_walks_and_exhaustion_reports_typed_failure () =
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    let calls = ref 0 in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      Ok (truncated_json_response ~stop_reason:Agent_core.Types.EndTurn)
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
            ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (!calls = 2);
    match outcome with
    | Vt.Vo_invalid_structured_response detail ->
      (* the exhausted walk reports the LAST candidate that answered *)
      assert (String_util.contains_substring detail limited_vision_b)
    | _ -> failwith "exhausted broken-json walk must report the typed failure")

let test_length_failover_preserves_candidate_http_recovery () =
  List.iter
    (fun code ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "0" (fun () ->
          let calls = ref 0 in
          let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
            incr calls;
            if !calls = 1 then
              Error (Llm_provider.Http_error.HttpError
                { code
                ; body = Llm_provider.Http_error.Received "max_tokens request rejected"
                ; retry_after_header = None
                })
            else Ok (ok_response "candidate HTTP fallback")
          in
          let outcome =
            Eio_main.run (fun env ->
              Eio.Switch.run (fun sw ->
                Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                  ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                  ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
          in
          assert (!calls = 2);
          (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "candidate HTTP fallback");
             assert (reading.runtime_id = limited_vision_b);
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading"))))
    [ 400; 422; 429 ]

let test_acp_failure_advances_timeout_standing_and_exception_handling () =
  let module F = Masc.Official_client_oneshot in
  let can_advance = Vt.For_testing.official_failure_can_advance in
  (* P1 #9a: retryable ACP failures advance to the next vision candidate *)
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Spawn_refused (Process_eio.Executable_not_found "kimi"))));
  let invalid_config_failures =
    [ F.Acp_failure (Runtime_acp_error.Invalid_config "image_input_unsupported")
    ; F.Codex_failure (Runtime_codex_error.Invalid_config "native posture refused")
    ; F.Claude_admission_failure (Runtime_claude_error.Invalid_config "native posture refused")
    ; F.Claude_failure (Runtime_claude_error.Invalid_config "native posture refused")
    ]
  in
  List.iter
    (fun failure ->
       assert (can_advance failure);
       let json =
         json_of_output
           (Vt.For_testing.execution_of_vision_outcome
              (Vt.Vo_official_failure { runtime_id = "rt"; failure })).raw_output
       in
       assert (String.equal (assoc_string "failure_class" json) "runtime_failure");
       assert (String.equal (assoc_string "error" json) "provider_error"))
    invalid_config_failures;
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Protocol_error { stage = "prompt"; detail = "eof" })));
  assert
    (can_advance
       (F.Acp_failure
          (Runtime_acp_error.Timeout (Runtime_timeout_payload.of_acp ~stage:"prompt" ~timeout_s:30.0))));
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Process_exited { detail = "exited 1"; stderr_tail = ""; last_activity = None })));
  assert (can_advance (F.Acp_failure Runtime_acp_error.Client_closed));
  let acp ?(code = -32000) ?data message =
    F.Acp_failure (Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code ~message ~data)
  in
  List.iter (fun status -> assert (can_advance (acp ~code:status "provider refused request")))
    [ 429; 401; 403; 503 ];
  List.iter (fun code ->
    assert (can_advance (acp ~data:(`Assoc [ "code", `String code ]) "provider refused request"));
    assert (not (can_advance (acp ~code:(-32602) ("prior error: " ^ code)))))
    [ "exceeded_current_quota_error"; "context_length_exceeded" ];
  assert (not (can_advance (acp "permission denied")));
  (* P1 #9b: TimeoutError observes uniform standing & advances; ordinary exceptions log/format Printexc; Sys.Break re-raises *)
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      if String.equal config.model_id "vision-a"
      then Error (Llm_provider.Http_error.TimeoutError { message = "gateway timed out"; phase = Llm_provider.Http_error.Wall_clock })
      else Ok (ok_response "recovered after timeout")
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
    (match outcome with
     | Vt.Vo_ok r -> assert (String.equal r.runtime_id limited_vision_b)
     | _ -> failwith "expected failover after TimeoutError");
    (* Ordinary exception surfaces Printexc.to_string *)
    let outcome_fail =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision
            ~complete:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () ->
              failwith "synthetic_vision_boom")
            ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    (match outcome_fail with
     | Vt.Vo_provider { detail; _ } ->
       assert (String_util.contains_substring detail "synthetic_vision_boom")
     | _ -> failwith "expected Vo_provider carrying exception text");
    (* Reserved Sys.Break must NOT be swallowed *)
    let reraised =
      try
        ignore
          (Eio_main.run (fun env ->
             Eio.Switch.run (fun sw ->
               Vt.run_vision
                 ~complete:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () ->
                   raise Sys.Break)
                 ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
                 ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ())));
        false
      with
      | Sys.Break -> true
    in
    assert reraised)
;;

let suites =
  [ ( "trying the next runtime"
    , [ Alcotest.test_case "failed vision candidates keep private response evidence" `Quick test_failed_vision_candidates_keep_private_response_evidence
      ; Alcotest.test_case "explicit vision runtime selection" `Quick test_explicit_vision_runtime_selection
      ; Alcotest.test_case "retryable provider error tries next runtime" `Quick test_retryable_provider_error_tries_next_runtime
      ; Alcotest.test_case "invalid structured response tries next runtime" `Quick test_invalid_structured_response_tries_next_runtime
      ; Alcotest.test_case "end turn broken json walks and exhaustion reports typed failure" `Quick test_end_turn_broken_json_walks_and_exhaustion_reports_typed_failure
      ; Alcotest.test_case "candidate policy error tries next runtime" `Quick test_candidate_policy_error_tries_next_runtime
      ; Alcotest.test_case "policy error on every candidate is reported" `Quick test_policy_error_on_every_candidate_is_reported
      ; Alcotest.test_case "policy error then transient reports the last candidate" `Quick test_policy_error_then_transient_reports_the_last_candidate
      ; Alcotest.test_case "capacity failover preserves image" `Quick test_capacity_failover_preserves_image
      ; Alcotest.test_case "capacity exhaustion retains size failure" `Quick test_capacity_exhaustion_retains_size_failure
      ; Alcotest.test_case "candidate failover is not cut off by local deadline" `Quick test_candidate_failover_is_not_cut_off_by_local_deadline
      ; Alcotest.test_case "credential error tries next runtime" `Quick test_credential_error_tries_next_runtime
      ; Alcotest.test_case "accept rejected advances to the next candidate" `Quick test_accept_rejected_advances_to_the_next_candidate
      ; Alcotest.test_case "accept rejected first candidate lets the second answer" `Quick test_accept_rejected_first_candidate_lets_the_second_answer
      ; Alcotest.test_case "max tokens failover preserves image and candidate wire limits" `Quick test_max_tokens_failover_preserves_image_and_candidate_wire_limits
      ; Alcotest.test_case "max tokens exhaustion remains visible tool failure" `Quick test_max_tokens_exhaustion_remains_visible_tool_failure
      ; Alcotest.test_case "non length response does not trigger vision failover" `Quick test_non_length_response_does_not_trigger_vision_failover
      ; Alcotest.test_case "length failover preserves candidate http recovery" `Quick test_length_failover_preserves_candidate_http_recovery
      ; Alcotest.test_case "vision candidate cancellation does not failover" `Quick test_vision_candidate_cancellation_does_not_failover
      ; Alcotest.test_case "candidate rows join parent tool call" `Quick test_candidate_rows_join_parent_tool_call
      ; Alcotest.test_case "cancelled candidate leaves start and cancelled rows" `Quick test_cancelled_candidate_leaves_start_and_cancelled_rows
      ; Alcotest.test_case "acp failure advances timeout standing and exception handling" `Quick test_acp_failure_advances_timeout_standing_and_exception_handling
      ] )
  ]
