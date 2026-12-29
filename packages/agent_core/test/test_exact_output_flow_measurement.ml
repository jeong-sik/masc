open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

let with_bound_anthropic ?headers ?max_context ?(model_window = Some 8192)
      ~base_url ~body_timeout_s f =
  let serving_constraint =
    match
      Serving_constraint.make
        ~source_kind:Serving_constraint.Declaration
        ~source_ref:"exact admission test boundary"
        ~checked_at_unix_s:1
        ~confidence:Serving_constraint.High
        ~accepted_through:8192
        ()
    with
    | Ok value -> value
    | Error _ -> fail "serving fixture should be valid"
  in
  let capabilities =
    { Capabilities.default_capabilities with
      max_context_tokens = model_window
    ; max_output_tokens = Some 1024
    ; supports_response_format_json = true
    ; supports_structured_output = true
    ; serving_constraint = Some serving_constraint
    }
  in
  let config =
    Provider_config.make
      ~kind:Provider_config.Anthropic
      ~provider_id:"deepseek-anthropic"
      ~model_id:"deepseek-v4-pro"
      ~base_url
      ~api_key:"anthropic-test-key"
      ?headers
      ?max_context
      ~request_path:"/v1/messages"
      ~model_capabilities_override:capabilities
      ~max_concurrent_requests:1
      ()
  in
  let target : EO.declared_target =
    { target_ref = "bound-measured"
    ; binding = config
    ; credential =
        EO.Credential_resolved (Secret.of_string "anthropic-test-key")
    ; body_timeout_s = Some body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in

  match
    EO.load_resolver_snapshot
      ~catalog:(EO.Embedded_with_targets [ target ])
      ()
  with
  | Ok snapshot -> f snapshot config
  | Error (EO.Target_catalog_invalid { detail; _ }) ->
    failf "bound measured target rejected: %s" detail
  | Error (EO.Target_binding_missing { target_ref; component }) ->
    failf
      "bound measured target %s has no catalog %s"
      target_ref
      (match component with
       | EO.Target_provider -> "provider"
       | EO.Target_model -> "model")
  | Error (EO.Catalog_parse_failed { detail; _ }) ->
    failf "bound measured catalog invalid: %s" detail
  | Error _ -> fail "bound measured target should resolve"
;;

let test_unmeasured_constraint_advances_only_after_durable_settlement () =
  let (result, transitions, bound), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"constrained-exact"
          ~base_url
          ~native:true
          ~json:true
          ~serving_constraint:true
          ()
      ; catalog_entry ~id:"unconstrained-exact" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let ready = frozen_flow snapshot [ "constrained-exact"; "unconstrained-exact" ] in
    let transitions = ref [] in
    let bound = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            let identity = EO.candidate_rejection_identity rejection in
            let accepted_through_tokens, rejected_from_tokens =
              match EO.candidate_rejection_disposition rejection with
              | EO.Input_capacity
                  (EO.Token_measurement_required
                     { accepted_through_tokens; rejected_from_tokens }) ->
                accepted_through_tokens, rejected_from_tokens
              | _ -> fail "capacity rejection lost its neutral disposition"
            in
            check
              string
              "settled rejected identity"
              "constrained-exact"
              identity.candidate_id;
            check int "settled constraint remains exact" 524298 accepted_through_tokens;
            check
              (option int)
              "settled rejected boundary remains exact"
              (Some 524299)
              rejected_from_tokens;
            check
              string
              "candidate rejection and successor share one flow"
              (EO.flow_id_to_string (EO.candidate_rejection_visit rejection).flow_id)
              (EO.flow_id_to_string next.flow_id);
            check
              bool
              "unsupported measurement starts no measurement wire"
              true
              (EO.candidate_rejection_measurement_dispatch_fact rejection
               = EO.No_measurement_dispatch);
            check
              bool
              "unsupported measurement remains typed"
              true
              (EO.candidate_rejection_measurement_outcome rejection
               = EO.Measurement_unsupported);
            transitions
            := (identity.candidate_id, next.identity.candidate_id) :: !transitions;
            Ok ()
          | _ -> fail "capacity rejection lost its typed durable transition")
        (start_flow ready)
    in
    result, List.rev !transitions, List.rev !bound
  in
  check int "only the admitted successor posts" 1 posts;
  check
    (list (pair string string))
    "capacity transition is explicit"
    [ "constrained-exact", "unconstrained-exact" ]
    transitions;
  check
    (list string)
    "only the admitted successor reaches before_dispatch"
    [ "unconstrained-exact" ]
    bound;
  match result with
  | Ok success ->
    check
      string
      "admitted successor succeeds"
      "unconstrained-exact"
      (candidate_id (EO.flow_success_candidate success));
    let evidence = EO.flow_success_evidence success in
    check int "only reached candidates are admitted" 2 (List.length evidence.admissions);
    check
      int
      "candidate visit count preserves ordered progress"
      2
      (EO.candidate_visit_count_to_int evidence.candidate_visit_count)
  | Error _ -> fail "durably settled admission rejection did not reach its successor"
;;

let test_measured_token_capacity_admits_and_rejects () =
  let large_input = String.make 65536 'x' in
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let cases =
    [ "low-token large-byte success", 2, `Success
    ; "token boundary rejection", 3, `Token_rejected
    ]
  in
  List.iter
    (fun (label, measured_tokens, expected) ->
       let (result, evidence), posts =
         with_counted_server
           ~measurement_reply:(Measurement_tokens measured_tokens)
           ~response
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~serving_constraint:true
               ~serving_accepted_through_tokens:2
               ~serving_rejected_from_tokens:3
               ~id:"measured-capacity"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow ~messages:[ msg large_input ] snapshot [ "measured-capacity" ])
         in
         let result =
           execute_with_accepting_test_validator
             ~clock
             ~net
             ~on_measurement_terminal:(fun _ -> Ok ())
             ~before_measurement_dispatch:(fun _ -> Ok ())
             ~before_dispatch:(fun _ -> Ok ())
             ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
             flow
         in
         result, EO.flow_attempt_evidence flow
       in
       match expected, result with
       | `Success, Ok _ ->
         check int (label ^ " measurement dispatches") 1 posts.measurement_posts;
         check int (label ^ " generation dispatches") 1 posts.generation_posts;
         check int (label ^ " owns one attempt") 1 (List.length evidence.attempts);
         (match evidence.admissions with
          | [ EO.Candidate_admitted candidate ] ->
            check
              bool
              (label ^ " records measurement dispatch")
              true
              (candidate.measurement.dispatch = EO.Measurement_dispatch_started);
            check
              bool
              (label ^ " records successful measurement")
              true
              (candidate.measurement.outcome = EO.Measurement_succeeded)
          | _ -> fail (label ^ " lost admitted measurement evidence"))
       | `Token_rejected, Error (EO.Flow_candidates_exhausted { rejection; _ } as terminal)
         ->
         check_rendered
           label
           ~affixes:
             [ "candidates_exhausted: slot=measured-capacity"
             ; "capacity input rejected (input=3 accepted_through=2 rejected_from=3)"
             ]
           terminal;
         (match EO.candidate_rejection_disposition rejection with
          | EO.Input_capacity
              (EO.Token_capacity_rejected
                 (EO.Capacity_input_rejected
                    { input_tokens = 3
                    ; accepted_through_tokens = 2
                    ; rejected_from_tokens = 3
                    })) -> ()
          | _ -> fail (label ^ " lost its typed token-capacity rejection"));
         check int (label ^ " measurement dispatches") 1 posts.measurement_posts;
         check int (label ^ " generation dispatches") 0 posts.generation_posts;
         check
           bool
           (label ^ " records measurement dispatch")
           true
           (EO.candidate_rejection_measurement_dispatch_fact rejection
            = EO.Measurement_dispatch_started);
         check
           bool
           (label ^ " records successful measurement")
           true
           (EO.candidate_rejection_measurement_outcome rejection
            = EO.Measurement_succeeded);
         check int (label ^ " fabricates no attempt") 0 (List.length evidence.attempts)
       | `Success, Error _ -> fail (label ^ " did not admit")
       | `Token_rejected, Ok _ -> fail (label ^ " dispatched")
       | `Token_rejected, Error _ -> fail (label ^ " returned the wrong terminal error"))
    cases
;;

let test_binding_window_is_frozen_with_the_target () =
  let resolve ?model_window ?max_context () =
    with_bound_anthropic ?model_window ?max_context
      ~base_url:"https://fixture.example" ~body_timeout_s:2.0
    @@ fun snapshot _ ->
    let id = "bound-measured" in
    let projection = EO.projection_target (admitted_target snapshot id) in
    let candidate = EO.flow_candidate_identity (flow_candidate snapshot id) in
    ( Provider_config.context_window projection.config
    , EO.target_identity_fingerprint candidate.target_identity )
  in
  let model, original = resolve () in
  check (option int) "no override keeps the frozen model window" (Some 8192) model;
  let capped, same = resolve ~max_context:9000 () in
  check (option int) "a larger declaration cannot enlarge it" model capped;
  check string "same effective binding" original same;
  let narrowed, changed = resolve ~max_context:2048 () in
  check (option int) "a smaller declaration narrows it" (Some 2048) narrowed;
  check bool "a different binding invalidates the old target" false
    (String.equal original changed);
  let declared, _ = resolve ~model_window:None ~max_context:2048 () in
  check (option int) "only the deployment names a window" (Some 2048) declared;
  let invalid, _ = resolve ~max_context:0 () in
  check (option int) "a nonpositive limit cannot fall back to the catalog" (Some 0) invalid
;;

let test_measurement_enforces_the_binding_window () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  (* The model allows 8192 tokens and reserves 1024 for the response.
     Only the deployment's smaller window makes the second request fail. *)
  let run measured =
    with_counted_server ~measurement_reply:(Measurement_tokens measured) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_anthropic ~max_context:1026 ~base_url ~body_timeout_s:2.0
    @@ fun snapshot _ ->
    execute_ok ~net ~clock (start_flow (frozen_flow snapshot [ "bound-measured" ]))
  in
  let accepted, posts = run 2 in
  check bool "an exact fit is admitted" true (Result.is_ok accepted);
  check int "measured before generation" 1 posts.measurement_posts;
  check int "one completion at the limit" 1 posts.generation_posts;
  let refused, posts = run 3 in
  (match refused with
   | Error (EO.Flow_candidates_exhausted { rejection; _ }) ->
     (match EO.candidate_rejection_disposition rejection with
      | EO.Input_capacity
          (EO.Context_window_exceeded
             { input_tokens = 3; reserved_output_tokens = 1024; max_context_tokens = 1026 }) -> ()
      | _ -> fail "lost the measured input, reservation or deployment window")
   | Error _ | Ok _ -> fail "the extra token must stop at context admission");
  check int "one measurement above the limit" 1 posts.measurement_posts;
  check int "no completion above the limit" 0 posts.generation_posts
;;

let test_measurement_receipt_codec () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (intent, terminal), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-receipt-codec"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-receipt-codec" ]) in
    let intent = ref None in
    let terminal = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          intent := Some (EO.flow_measurement_receipt_snapshot measurement);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          terminal := Some (EO.flow_measurement_receipt_snapshot measurement);
          Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    (match result with
     | Ok _ -> ()
     | Error _ -> fail "measurement receipt codec fixture did not complete");
    let require_snapshot label = function
      | Some snapshot -> snapshot
      | None -> fail (label ^ " snapshot was not published")
    in
    require_snapshot "intent" !intent, require_snapshot "terminal" !terminal
  in
  check int "codec fixture measures once" 1 posts.measurement_posts;
  check int "codec fixture generates once" 1 posts.generation_posts;
  let decode label encoded =
    match EO.measurement_receipt_snapshot_of_string encoded with
    | Ok snapshot -> snapshot
    | Error error ->
      failf
        "%s decode failed: %s"
        label
        (EO.measurement_receipt_snapshot_decode_error_to_string error)
  in
  let intent_encoded = EO.measurement_receipt_snapshot_to_string intent in
  let terminal_encoded = EO.measurement_receipt_snapshot_to_string terminal in
  let decoded_intent = decode "intent" intent_encoded in
  let decoded_terminal = decode "terminal" terminal_encoded in
  check
    string
    "intent codec is canonical"
    intent_encoded
    (EO.measurement_receipt_snapshot_to_string decoded_intent);
  check
    string
    "terminal codec is canonical"
    terminal_encoded
    (EO.measurement_receipt_snapshot_to_string decoded_terminal);
  check
    string
    "operation identity survives durable round trip"
    (EO.measurement_operation_id_to_string (EO.measurement_receipt_operation_id intent))
    (EO.measurement_operation_id_to_string
       (EO.measurement_receipt_operation_id decoded_terminal));
  check
    string
    "catalog generation survives durable round trip"
    (EO.measurement_receipt_catalog_generation_fingerprint intent)
    (EO.measurement_receipt_catalog_generation_fingerprint decoded_terminal);
  check
    string
    "catalog evidence survives durable round trip"
    (EO.measurement_receipt_catalog_evidence_sha256 intent)
    (EO.measurement_receipt_catalog_evidence_sha256 decoded_terminal);
  check
    bool
    "the first callback carries the committed dispatch intent"
    true
    (intent.phase = EO.Measurement_fence_committed
     && intent.dispatch = EO.Measurement_dispatch_unknown
     && Option.is_none intent.outcome);
  check
    bool
    "the second callback carries the terminal outcome"
    true
    (terminal.phase = EO.Measurement_terminal && Option.is_some terminal.outcome);
  let rewrite_field encoded name replacement =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (field, value) ->
              if String.equal field name then field, replacement else field, value)
           fields)
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let remove_field encoded name =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      `Assoc (List.filter (fun (field, _) -> not (String.equal field name)) fields)
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let add_field encoded name value =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields -> `Assoc (fields @ [ name, value ]) |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  (match EO.measurement_receipt_snapshot_of_string "{" with
   | Error (EO.Measurement_receipt_snapshot_malformed_json _) -> ()
   | Ok _ | Error _ -> fail "malformed receipt did not fail typed decode");
  (match
     remove_field intent_encoded "catalog_evidence_sha256"
     |> EO.measurement_receipt_snapshot_of_string
   with
   | Error EO.Measurement_receipt_snapshot_invalid_fields -> ()
   | Ok _ | Error _ -> fail "missing receipt field did not fail exact schema");
  (match
     add_field intent_encoded "unexpected" (`Bool true)
     |> EO.measurement_receipt_snapshot_of_string
   with
   | Error EO.Measurement_receipt_snapshot_invalid_fields -> ()
   | Ok _ | Error _ -> fail "extra receipt field did not fail exact schema");
  let tampered = rewrite_field terminal_encoded "outcome" (`String "cancelled") in
  (match EO.measurement_receipt_snapshot_of_string tampered with
   | Error EO.Measurement_receipt_snapshot_integrity_mismatch -> ()
   | Ok _ | Error _ -> fail "tampered receipt did not fail integrity");
  let future = rewrite_field terminal_encoded "version" (`Int 2) in
  (match EO.measurement_receipt_snapshot_of_string future with
   | Error (EO.Measurement_receipt_snapshot_unsupported_version 2) -> ()
   | Ok _ | Error _ -> fail "future receipt version did not fail closed");
  let rewrite_with_integrity encoded name replacement =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      let payload =
        fields
        |> List.filter (fun (field, _) -> not (String.equal field "integrity_sha256"))
        |> List.map (fun (field, value) ->
          if String.equal field name then field, replacement else field, value)
      in
      let integrity_sha256 =
        `Assoc payload
        |> Yojson.Safe.to_string
        |> Agent_core_sha256.digest_string
        |> Agent_core_sha256.to_hex
      in
      `Assoc (payload @ [ "integrity_sha256", `String integrity_sha256 ])
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let inconsistent =
    rewrite_with_integrity terminal_encoded "phase" (`String "fence_committed")
  in
  (match EO.measurement_receipt_snapshot_of_string inconsistent with
   | Error (EO.Measurement_receipt_snapshot_invalid_field "receipt_state") -> ()
   | Ok _ | Error _ -> fail "internally inconsistent receipt did not fail closed")
;;

let test_measurement_fence_rejection_is_terminal_without_wire () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, replay, evidence, intent_callbacks, terminal_callbacks, advances), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-fence-rejected"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:"measurement-fence-withheld"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "measurement-fence-rejected"; "measurement-fence-withheld" ])
    in
    let intent_callbacks = ref 0 in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "terminal callback observes terminal receipt"
            true
            (snapshot.phase = EO.Measurement_terminal);
          Ok ())
        ~before_measurement_dispatch:(fun measurement ->
          incr intent_callbacks;
          let live = EO.flow_attempt_evidence flow in
          check
            int
            "measurement receipt is registered before fence"
            1
            (List.length live.measurements);
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "callback observes committed intent"
            true
            (snapshot.phase = EO.Measurement_fence_committed);
          check
            bool
            "callback never receives a no-dispatch claim"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Error "measurement-fence-not-durable")
        ~before_dispatch:(fun _ -> fail "fence rejection reached generation dispatch")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !intent_callbacks
    , !terminal_callbacks
    , !advances )
  in
  check int "fence rejection starts no measurement POST" 0 posts.measurement_posts;
  check int "fence rejection starts no generation POST" 0 posts.generation_posts;
  check
    int
    "fence rejection creates no generation attempt"
    0
    (List.length evidence.attempts);
  check int "intent callback runs once" 1 intent_callbacks;
  check int "terminal callback runs once" 1 terminal_callbacks;
  check int "fence callback failure cannot advance" 0 advances;
  let measurement =
    match evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "fence rejection lost its sole measurement receipt"
  in
  let snapshot = measurement in
  check
    bool
    "fence rejection terminalizes receipt"
    true
    (snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "fence rejection records definitive zero dispatch"
    true
    (snapshot.dispatch = EO.No_measurement_dispatch);
  check
    (option bool)
    "fence rejection preserves typed outcome"
    (Some true)
    (Option.map (fun outcome -> outcome = EO.Measurement_fence_rejected) snapshot.outcome);
  check
    bool
    "measurement operation identity is nonempty"
    true
    (not (String.equal "" (EO.measurement_operation_id_to_string snapshot.operation_id)));
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "fence-rejected flow replayed");
  match result with
  | Error
      (EO.Flow_before_measurement_dispatch_callback_failed
         { measurement = failed
         ; cause = "measurement-fence-not-durable"
         ; evidence = terminal_evidence
         } as terminal) ->
    check_rendered
      "before measurement dispatch callback"
      ~affixes:
        [ "before_measurement_dispatch_callback_failed: slot="
        ; "cause=measurement-fence-not-durable"
        ; "; flow=["
        ]
      terminal;
    check
      string
      "terminal error retains the same operation"
      (EO.measurement_operation_id_to_string snapshot.operation_id)
      (EO.measurement_operation_id_to_string
         (EO.flow_measurement_receipt_snapshot failed).operation_id);
    check
      bool
      "fence rejection starts no generation dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch)
  | Ok _ | Error _ -> fail "fence rejection lost its typed terminal error"
;;

let test_measurement_fence_nested_http_does_not_mark_outer_dispatch () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-nested-journal"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-nested-journal" ]) in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          let before = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "durable callback starts from committed ambiguity"
            true
            (before.phase = EO.Measurement_fence_committed
             && before.dispatch = EO.Measurement_dispatch_unknown);
          (match
             Http_client.post_sync_once
               ~net
               ~url:(base_url ^ "/journal")
               ~headers:[ "content-type", "application/json" ]
               ~body:{|{"operation":"measurement-intent"}|}
               ()
           with
           | Error _ -> fail "nested journal HTTP failed"
           | Ok _ -> ());
          let during =
            match (EO.flow_attempt_evidence flow).measurements with
            | [ receipt ] -> receipt
            | _ -> fail "nested journal lost the outer measurement receipt"
          in
          check
            bool
            "nested journal HTTP cannot mark outer measurement dispatch"
            true
            (during.phase = EO.Measurement_fence_committed
             && during.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check int "nested journal dispatches once" 1 posts.journal_posts;
  check int "outer measurement dispatches once" 1 posts.measurement_posts;
  check int "generation dispatches once" 1 posts.generation_posts;
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "nested journal fixture did not complete");
  match evidence.measurements with
  | [ receipt ] ->
    check
      bool
      "outer measurement terminal records its own dispatch"
      true
      (receipt.phase = EO.Measurement_terminal
       && receipt.dispatch = EO.Measurement_dispatch_started
       && receipt.outcome = Some EO.Measurement_succeeded)
  | _ -> fail "nested journal fixture lost terminal measurement evidence"
;;

(* The guard a turn puts around its requests covers the count too. *)
let test_a_refusing_guard_stops_the_measurement () =
  let evidence, posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-guarded"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-guarded" ]) in
    (match
       Http_client.with_post_guard
         (fun () -> Error "the turn was stopped")
         (fun () -> execute_ok ~net ~clock flow)
     with
     | Error _ -> ()
     | Ok _ -> fail "a refused flow completed");
    EO.flow_attempt_evidence flow
  in
  check int "no count is sent" 0 posts.measurement_posts;
  check int "no generation is sent" 0 posts.generation_posts;
  match evidence.measurements with
  | [ receipt ] ->
    check bool "the receipt says so" true (receipt.dispatch = EO.No_measurement_dispatch)
  | [] | _ :: _ :: _ -> fail "the refused count lost its receipt"
;;

let test_measurement_terminal_callback_failure_blocks_generation () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, replay, evidence, terminal_callbacks, advances), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-terminal-rejected"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:"measurement-terminal-withheld"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "measurement-terminal-rejected"; "measurement-terminal-withheld" ])
    in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "intent callback receives committed ambiguity"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "terminal callback receives successful terminal outcome"
            true
            (snapshot.phase = EO.Measurement_terminal
             && snapshot.dispatch = EO.Measurement_dispatch_started
             && snapshot.outcome = Some EO.Measurement_succeeded);
          Error "measurement-terminal-not-durable")
        ~before_dispatch:(fun _ ->
          fail "terminal measurement callback failure allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !terminal_callbacks
    , !advances )
  in
  check int "terminal callback failure still measures once" 1 posts.measurement_posts;
  check int "terminal callback failure generates nothing" 0 posts.generation_posts;
  check int "terminal callback runs once" 1 terminal_callbacks;
  check int "terminal callback failure cannot advance" 0 advances;
  check
    int
    "terminal callback failure creates no generation attempt"
    0
    (List.length evidence.attempts);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "terminal callback failure left flow replayable");
  match result with
  | Error
      (EO.Flow_measurement_terminal_callback_failed
         { measurement
         ; cause = "measurement-terminal-not-durable"
         ; evidence = terminal_evidence
         } as terminal) ->
    check_rendered
      "measurement terminal callback"
      ~affixes:
        [ "measurement_terminal_callback_failed: slot="
        ; "cause=measurement-terminal-not-durable"
        ]
      terminal;
    let snapshot = EO.flow_measurement_receipt_snapshot measurement in
    check
      bool
      "terminal callback error is generation-zero"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    check
      bool
      "terminal callback error retains terminal receipt"
      true
      (snapshot.phase = EO.Measurement_terminal)
  | Ok _ | Error _ -> fail "terminal callback failure lost its typed terminal error"
;;

let test_measurement_predispatch_failure_records_zero_dispatch () =
  let result, replay, evidence, intent_callbacks, terminal_callbacks =
    Eio_main.run
    @@ fun env ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-predispatch-failure"
          ~base_url:dead_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-predispatch-failure" ]) in
    let intent_callbacks = ref 0 in
    let terminal_callbacks = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          incr intent_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "predispatch intent is committed"
            true
            (snapshot.phase = EO.Measurement_fence_committed);
          check
            bool
            "predispatch intent is ambiguous"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "predispatch failure terminalizes definitive zero dispatch"
            true
            (snapshot.phase = EO.Measurement_terminal
             && snapshot.dispatch = EO.No_measurement_dispatch);
          Ok ())
        ~before_dispatch:(fun _ ->
          fail "predispatch measurement failure allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "final predispatch measurement failure requested successor advance")
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !intent_callbacks
    , !terminal_callbacks )
  in
  check int "predispatch intent callback runs once" 1 intent_callbacks;
  check int "predispatch terminal callback runs once" 1 terminal_callbacks;
  check
    int
    "predispatch failure creates no generation attempt"
    0
    (List.length evidence.attempts);
  let snapshot =
    match evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "predispatch failure lost its sole measurement receipt"
  in
  check
    bool
    "predispatch failure records definitive zero dispatch"
    true
    (snapshot.dispatch = EO.No_measurement_dispatch);
  check
    bool
    "predispatch failure retains transport outcome"
    true
    (snapshot.outcome = Some EO.Measurement_transport_failed);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "predispatch measurement failure replayed");
  match result with
  | Error (EO.Flow_candidates_exhausted _) -> ()
  | Ok _ | Error _ -> fail "predispatch measurement failure lost typed exhaustion"
;;

let test_measurement_cancellation_terminalizes_receipt () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let run
        ~label
        ?measurement_delay_s
        ?(after_measurement_terminal = fun _ -> Ok ())
        before_measurement_dispatch
    =
    with_counted_server
      ?measurement_delay_s
      ~measurement_reply:(Measurement_tokens 1)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:label
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~id:(label ^ "-successor")
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let successor = label ^ "-successor" in
    let flow = start_flow (frozen_flow snapshot [ label; successor ]) in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let timed_out =
      try
        ignore
          (Eio.Time.with_timeout_exn clock 0.01 (fun () ->
             execute_with_accepting_test_validator
               ~clock
               ~net
               ~on_measurement_terminal:(fun measurement ->
                 incr terminal_callbacks;
                 let snapshot = EO.flow_measurement_receipt_snapshot measurement in
                 check
                   bool
                   "cancellation callback observes terminal receipt"
                   true
                   (snapshot.phase = EO.Measurement_terminal
                    && snapshot.outcome = Some EO.Measurement_cancelled);
                 after_measurement_terminal measurement)
               ~before_measurement_dispatch:(before_measurement_dispatch ~clock)
               ~before_dispatch:(fun _ ->
                 fail "measurement cancellation reached generation dispatch")
               ~before_advance:(fun ~failed:_ ~next:_ ->
                 incr advances;
                 Ok ())
               flow)
           : (EO.flow_success, _ EO.flow_execution_error) result);
        false
      with
      | Eio.Time.Timeout -> true
    in
    let replay = execute_ok ~net ~clock flow in
    timed_out, replay, EO.flow_attempt_evidence flow, !terminal_callbacks, !advances
  in
  let ( ( before_timed_out
        , before_replay
        , before_evidence
        , before_terminal_callbacks
        , before_advances )
      , before_posts )
    =
    run ~label:"measurement-cancel-before-fence" (fun ~clock _ ->
      Eio.Time.sleep clock 0.1;
      Ok ())
  in
  check bool "cancellation inside fence callback escapes" true before_timed_out;
  check int "pre-fence terminal callback runs once" 1 before_terminal_callbacks;
  check int "pre-fence cancellation does not advance" 0 before_advances;
  check
    int
    "pre-fence cancellation starts no measurement POST"
    0
    before_posts.measurement_posts;
  check
    int
    "pre-fence cancellation starts no generation POST"
    0
    before_posts.generation_posts;
  let before_snapshot =
    match before_evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "pre-fence cancellation lost its measurement receipt"
  in
  check
    bool
    "intent-callback cancellation terminalizes"
    true
    (before_snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "intent-callback cancellation remains ambiguous"
    true
    (before_snapshot.dispatch = EO.Measurement_dispatch_unknown);
  check
    (option bool)
    "pre-fence cancellation records terminal outcome"
    (Some true)
    (Option.map
       (fun outcome -> outcome = EO.Measurement_cancelled)
       before_snapshot.outcome);
  (match before_replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "pre-fence cancelled flow replayed");
  let ( ( callback_error_timed_out
        , _
        , callback_error_evidence
        , callback_error_terminal_callbacks
        , _ )
      , callback_error_posts )
    =
    run
      ~label:"measurement-cancel-callback-error"
      ~after_measurement_terminal:(fun _ -> failwith "terminal callback ordinary failure")
      (fun ~clock _ ->
         Eio.Time.sleep clock 0.1;
         Ok ())
  in
  check
    bool
    "terminal callback exception cannot replace cancellation"
    true
    callback_error_timed_out;
  check
    int
    "failing terminal callback is attempted once"
    1
    callback_error_terminal_callbacks;
  check
    int
    "callback-error cancellation starts no measurement POST"
    0
    callback_error_posts.measurement_posts;
  (match callback_error_evidence.measurements with
   | [ { phase = EO.Measurement_terminal; outcome = Some EO.Measurement_cancelled; _ } ]
     -> ()
   | _ -> fail "callback-error cancellation lost terminal receipt evidence");
  let ( ( after_timed_out
        , after_replay
        , after_evidence
        , after_terminal_callbacks
        , after_advances )
      , after_posts )
    =
    run
      ~label:"measurement-cancel-after-fence"
      ~measurement_delay_s:0.1
      (fun ~clock:_ _ -> Ok ())
  in
  check bool "cancellation after fence escapes" true after_timed_out;
  check int "post-fence terminal callback runs once" 1 after_terminal_callbacks;
  check int "post-dispatch cancellation forbids successor" 0 after_advances;
  check
    int
    "post-fence cancellation reaches one measurement POST"
    1
    after_posts.measurement_posts;
  check
    int
    "post-fence cancellation starts no generation POST"
    0
    after_posts.generation_posts;
  check
    int
    "measurement cancellation creates no generation attempt"
    0
    (List.length after_evidence.attempts);
  let after_snapshot =
    match after_evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "post-fence cancellation lost its measurement receipt"
  in
  check
    bool
    "post-fence cancellation terminalizes"
    true
    (after_snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "post-fence cancellation never claims zero dispatch"
    true
    (after_snapshot.dispatch = EO.Measurement_dispatch_started);
  check
    (option bool)
    "post-fence cancellation records terminal outcome"
    (Some true)
    (Option.map
       (fun outcome -> outcome = EO.Measurement_cancelled)
       after_snapshot.outcome);
  match after_replay with
  | Error (EO.Flow_attempt_already_started _) -> ()
  | Ok _ | Error _ -> fail "post-fence cancelled flow replayed"
;;

let test_predispatch_measurement_failure_advances_without_wire () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let (result, advances, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"predispatch-measurement-failure"
          ~base_url:dead_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~id:"predispatch-measurement-successor"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "predispatch-measurement-failure"; "predispatch-measurement-successor" ])
    in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          check
            string
            "only the zero-dispatch successor reaches generation"
            "predispatch-measurement-successor"
            (candidate_id candidate);
          Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          incr advances;
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            check
              bool
              "predispatch rejection records zero measurement dispatch"
              true
              (EO.candidate_rejection_measurement_dispatch_fact rejection
               = EO.No_measurement_dispatch);
            check
              bool
              "predispatch rejection preserves typed transport outcome"
              true
              (EO.candidate_rejection_measurement_outcome rejection
               = EO.Measurement_transport_failed);
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "predispatch measurement rejection became a generation failure")
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "predispatch failure performs no measurement POST" 0 posts.measurement_posts;
  check int "predispatch failure advances once" 1 advances;
  check int "only successor generates" 1 posts.generation_posts;
  check int "only successor owns an attempt" 1 (List.length evidence.attempts);
  match result with
  | Ok success ->
    check
      string
      "predispatch failure reaches successor"
      "predispatch-measurement-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "predispatch zero-dispatch failure did not advance"
;;

let test_postdispatch_measurement_failures_advance () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let cases =
    [ ( "measurement transport failure"
      , Measurement_transport_failure
      , EO.Measurement_transport_failed )
    ; ( "measurement invalid response"
      , Measurement_invalid_response
      , EO.Measurement_invalid_response )
    ]
  in
  List.iter
    (fun (label, measurement_reply, expected_outcome) ->
       let (result, replay, evidence, advances, terminal_callbacks), posts =
         with_counted_server ~measurement_reply ~response
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~serving_constraint:true
               ~id:"measured-failure"
               ~base_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~id:"measured-successor"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow (frozen_flow snapshot [ "measured-failure"; "measured-successor" ])
         in
         let advances = ref 0 in
         let terminal_callbacks = ref 0 in
         let result =
           execute_with_accepting_test_validator
             ~clock
             ~net
             ~on_measurement_terminal:(fun measurement ->
               incr terminal_callbacks;
               let snapshot = EO.flow_measurement_receipt_snapshot measurement in
               check
                 bool
                 (label ^ " terminal callback observes settled receipt")
                 true
                 (snapshot.phase = EO.Measurement_terminal
                  && snapshot.outcome = Some expected_outcome);
               Ok ())
             ~before_measurement_dispatch:(fun _ -> Ok ())
             ~before_dispatch:(fun candidate ->
               check
                 string
                 (label ^ " only the successor reaches generation")
                 "measured-successor"
                 (candidate_id candidate);
               Ok ())
             ~before_advance:(fun ~failed ~next:_ ->
               incr advances;
               match failed with
               | EO.Flow_candidate_rejected rejection ->
                 check
                   bool
                   (label ^ " records measurement wire")
                   true
                   (EO.candidate_rejection_measurement_dispatch_fact rejection
                    = EO.Measurement_dispatch_started);
                 check
                   bool
                   (label ^ " preserves typed outcome")
                   true
                   (EO.candidate_rejection_measurement_outcome rejection
                    = expected_outcome);
                 Ok ()
               | EO.Flow_candidate_execution_failed _ ->
                 failf "%s measurement rejection became a generation failure" label)
             flow
         in
         let replay = execute_ok ~net ~clock flow in
         result, replay, EO.flow_attempt_evidence flow, !advances, !terminal_callbacks
       in
       check int (label ^ " measurement posts") 1 posts.measurement_posts;
       check int (label ^ " successor advances") 1 advances;
       check int (label ^ " generation posts") 1 posts.generation_posts;
       check int (label ^ " terminal callback count") 1 terminal_callbacks;
       check
         int
         (label ^ " only the successor owns a generation attempt")
         1
         (List.length evidence.attempts);
       (match result with
        | Ok success ->
          check
            string
            (label ^ " reaches the successor")
            "measured-successor"
            (candidate_id (EO.flow_success_candidate success))
        | Error _ -> fail (label ^ " did not advance past the dispatched measurement"));
       match replay with
       | Error (EO.Flow_attempt_already_started _) -> ()
       | Ok _ | Error _ -> fail (label ^ " replayed a finished flow"))
    cases
;;

let test_bound_measurement_waits_for_shared_provider_permit () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let (blocked, result), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 2)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_anthropic ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow = start_flow (frozen_flow snapshot [ "bound-measured" ]) in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let measurement_started = Atomic.make false in
    let blocked = ref false in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         Eio.Fiber.both
           (fun () ->
              result :=
                Some
                  (execute_with_accepting_test_validator
                     ~net
                     ~clock
                     ~on_measurement_terminal:(fun _ -> Ok ())
                     ~before_measurement_dispatch:(fun _ ->
                       Atomic.set measurement_started true;
                       Ok ())
                     ~before_dispatch:(fun _ -> Ok ())
                     ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                     flow))
           (fun () ->
              Eio.Time.sleep clock 0.03;
              blocked := not (Atomic.get measurement_started);
              Eio.Promise.resolve release_resolver ()));
    let result =
      match !result with
      | Some result -> result
      | None -> fail "bound measured result was not collected"
    in
    !blocked, result
  in
  (match result with
   | Ok _ -> ()
   | Error error ->
     failf
       "bound measured flow failed: %s"
       (EO.flow_execution_error_to_string
          ~callback_error_to_string:Fun.id
          ~raw_response_to_string:EO.raw_response_sha256_to_string
          error));
  check bool "count-tokens callback waited behind shared permit" true blocked;
  check int "one count-tokens POST after release" 1 posts.measurement_posts;
  check int "one generation POST after measurement" 1 posts.generation_posts
;;

(* An Anthropic-wire endpoint reads [anthropic-version] on every route, so the
   count-tokens request needs the binding's headers as much as the generation
   request it measures. *)
let test_bound_measurement_carries_the_binding_headers () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let binding_headers =
    [ "anthropic-version", "2023-06-01"; "x-fixture-session", "fleet" ]
  in
  (* The two requests carry different bodies, so their entity headers differ. *)
  let follows_from_body name =
    match String.lowercase_ascii name with
    | "content-length" -> true
    | _ -> false
  in
  let seen = Atomic.make [] in
  let result, posts =
    with_counted_server
      ~check_request:(fun request _body ->
        atomic_prepend
          seen
          ( Uri.path (Cohttp.Request.uri request)
          , Cohttp.Request.headers request
            |> Cohttp.Header.to_list
            |> List.filter (fun (name, _) -> not (follows_from_body name)) ))
      ~measurement_reply:(Measurement_tokens 2)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_anthropic ~headers:binding_headers ~base_url ~body_timeout_s:2.0
    @@ fun snapshot _config ->
    execute_ok ~net ~clock (start_flow (frozen_flow snapshot [ "bound-measured" ]))
  in
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "bound measured flow with binding headers should succeed");
  check int "one count-tokens POST" 1 posts.measurement_posts;
  check int "one generation POST" 1 posts.generation_posts;
  let headers_of path =
    match List.filter (fun (seen_path, _) -> String.equal seen_path path) (Atomic.get seen) with
    | [ _, headers ] -> headers
    | _ -> failf "fixture server saw %s other than once" path
  in
  let measurement = headers_of "/v1/messages/count_tokens" in
  let generation = headers_of "/v1/messages" in
  List.iter
    (fun (name, value) ->
       check
         (option string)
         (name ^ " reaches the count-tokens request")
         (Some value)
         (List.assoc_opt name measurement))
    binding_headers;
  check
    (list (pair string string))
    "count-tokens request carries the generation request's headers"
    generation
    measurement
;;

let suites =
  [ ( "token measurement"
    , [ test_case
            "unmeasured constraint advances after durable settlement"
            `Quick
            test_unmeasured_constraint_advances_only_after_durable_settlement
      ; test_case
            "measured token capacity admits and rejects"
            `Quick
            test_measured_token_capacity_admits_and_rejects
      ; test_case "an effective window belongs to the target"
            `Quick test_binding_window_is_frozen_with_the_target
      ; test_case "measured admission respects the deployment window"
            `Quick test_measurement_enforces_the_binding_window
      ; test_case
            "measurement receipt codec"
            `Quick
            test_measurement_receipt_codec
      ; test_case
            "measurement fence rejection is terminal without wire"
            `Quick
            test_measurement_fence_rejection_is_terminal_without_wire
      ; test_case
            "nested journal HTTP cannot mark measurement dispatch"
            `Quick
            test_measurement_fence_nested_http_does_not_mark_outer_dispatch
      ; test_case
            "a refusing guard stops the measurement"
            `Quick
            test_a_refusing_guard_stops_the_measurement
      ; test_case
            "measurement terminal callback blocks generation"
            `Quick
            test_measurement_terminal_callback_failure_blocks_generation
      ; test_case
            "measurement predispatch failure records zero dispatch"
            `Quick
            test_measurement_predispatch_failure_records_zero_dispatch
      ; test_case
            "measurement cancellation terminalizes receipt"
            `Quick
            test_measurement_cancellation_terminalizes_receipt
      ; test_case
            "predispatch measurement failure advances without wire"
            `Quick
            test_predispatch_measurement_failure_advances_without_wire
      ; test_case
            "postdispatch measurement failure advances to successor"
            `Quick
            test_postdispatch_measurement_failures_advance
      ; test_case
            "bound count-tokens request carries the binding headers"
            `Quick
            test_bound_measurement_carries_the_binding_headers
      ; test_case
            "bound count-tokens waits for shared provider permit"
            `Quick
            test_bound_measurement_waits_for_shared_provider_permit
      ] )
  ]
