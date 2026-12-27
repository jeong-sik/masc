(* The typed detail of a failure is written as JSON objects and read back
   strictly: an unknown kind, a missing field or an extra one is refused. *)

open Test_keeper_terminal_reason_typed_fixture

let core_of message =
  Keeper_request_failure_core.of_core_error (Agent_core.Error.Internal message)
;;

let test_terminal_effect_detail () =
  let module D = Keeper_terminal_effect_detail in
  let samples =
    [ D.Tool_failed
        { internal_tool_name = "keeper_surface_post"; message = "dashboard append failed" }
    ; D.Terminal_tool_receipt_missing { internal_tool_name = "keeper_surface_post" }
    ; D.Output_artifact_unstored { message = "artifact store unavailable" }
    ; D.Output_over_inline_budget
        { message = "inline tool output exceeds descriptor budget (9 > 8 bytes)" }
    ; D.Result_delivery_failed { model_tool_name = "keeper_surface_post"; message = "image refused" }
    ; D.Tool_result_retention_failed { model_tool_name = "keeper_surface_post"; message = "disk full" }
    ; D.Boundary_observation_failed
        { model_tool_name = "keeper_surface_post"
        ; cause =
            Keeper_request_failure_core.of_core_error
              (Agent_core.Error.Internal "repetition snapshot invalid")
        }
    ; D.Agent_core_terminal_effect { detail = "terminal tool effect failed" }
    ]
  in
  (* No wildcard: a new constructor is a compile error here until it has a
     sample above. *)
  let constructor = function
    | D.Tool_failed _ -> 0
    | D.Terminal_tool_receipt_missing _ -> 1
    | D.Output_artifact_unstored _ -> 2
    | D.Output_over_inline_budget _ -> 3
    | D.Result_delivery_failed _ -> 4
    | D.Boundary_observation_failed _ -> 5
    | D.Agent_core_terminal_effect _ -> 6
    | D.Tool_result_retention_failed _ -> 7
  in
  check
    "terminal effect detail samples cover every constructor"
    (List.sort_uniq Int.compare (List.map constructor samples)
     = List.init 8 Fun.id);
  List.iter
    (fun detail ->
       let label = D.summary detail in
       check
         ("terminal effect detail round-trips through its codec: " ^ label)
         (D.of_yojson (Yojson.Safe.from_string (Yojson.Safe.to_string (D.to_yojson detail)))
          = Ok detail);
       let internal =
         Keeper_internal_error.Terminal_effect_failed
           { failure_class = Tool_result.Runtime_failure
           ; effect_disposition = Tool_result.Effect_outcome_unknown
           ; detail
           }
       in
       let json = Keeper_internal_error.masc_internal_error_to_json internal in
       check
         ("terminal_effect_failed carries its detail as an object: " ^ label)
         (match json with
          | `Assoc fields ->
            (match List.assoc_opt "detail" fields with
             | Some (`Assoc _) -> true
             | Some _ | None -> false)
          | _ -> false);
       check
         ("terminal_effect_failed round-trips through the internal error codec: " ^ label)
         (Keeper_internal_error.parse_masc_internal_error_json json = Some internal);
       check
         ("terminal_effect_failed has a one-line operator summary: " ^ label)
         (match Keeper_internal_error.summary_of_masc_internal_error internal with
          | Some text -> not (String.contains text '\n' || String.contains text '\r')
          | None -> false))
    samples;
  check
    "a summary stays on one line when a leaf message spans lines"
    (D.summary
       (D.Tool_failed { internal_tool_name = "keeper_surface_post"; message = "first\nsecond\rthird" })
     = "keeper_surface_post failed: first second third");
  let rejects label json =
    check label (match D.of_yojson json with Error _ -> true | Ok _ -> false)
  in
  rejects
    "terminal effect detail refuses an unknown kind"
    (`Assoc [ "kind", `String "tool_exploded"; "message", `String "boom" ]);
  rejects
    "terminal effect detail refuses a missing field"
    (`Assoc [ "kind", `String "tool_failed"; "message", `String "boom" ]);
  rejects
    "terminal effect detail refuses a field it does not know"
    (`Assoc
        [ "kind", `String "output_artifact_unstored"
        ; "message", `String "boom"
        ; "severity", `String "high"
        ]);
  List.iter (fun fields -> rejects "retention failure detail has a strict schema" (`Assoc fields))
    [ ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute"]
    ; ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute";
       "message", `String "disk full"; "unexpected", `Bool true]
    ; ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute";
       "message", `String "disk full"; "message", `String "replacement"] ];
  rejects
    "terminal effect detail refuses a value that is not an object"
    (`String "tool output artifact storage failed");
  rejects
    "terminal effect detail refuses a message that is not a string"
    (`Assoc
        [ "kind", `String "tool_failed"
        ; "internal_tool_name", `String "keeper_surface_post"
        ; "message", `Int 7
        ]);
  check
    "terminal_effect_failed with an unreadable detail does not decode"
    (Keeper_internal_error.parse_masc_internal_error_json
       (`Assoc
           [ "kind", `String "terminal_effect_failed"
           ; "failure_class", `String "runtime_failure"
           ; "effect_disposition", `String "effect_outcome_unknown"
           ; "detail", `String "tool output artifact storage failed"
           ])
     = None)
;;

(* A fenced provider attempt names what failed it as a value. The 2026-09-15
   incident nested a MASC error inside a MASC error; written as a string that
   put a JSON document inside a JSON string, and every wrap added a layer of
   backslashes. *)
let test_fence_cause () =
  let module D = Keeper_terminal_effect_detail in
  let incident_detail =
    D.Tool_failed
      { internal_tool_name = "masc_msx_press"
      ; message = "no MSX machine is loaded: call masc_msx_load first"
      }
  in
  let nested_masc =
    Keeper_internal_error.Terminal_effect_failed
      { failure_class = Tool_result.Runtime_failure
      ; effect_disposition = Tool_result.Effect_outcome_unknown
      ; detail = incident_detail
      }
  in
  let causes =
    [ Keeper_internal_error.Fenced_masc nested_masc
    ; Keeper_internal_error.Fenced_core
        (core_of "Provider 'codex_app_server' unavailable: stdout closed")
    ; Keeper_internal_error.Fenced_core
        (Keeper_request_failure_core.of_core_error
           (Agent_core.Error.Api (Llm_provider.Retry.PaymentRequired
                                    { status = 402; retry_after = None; message = "Insufficient Balance" })))
    ]
  in
  (* No wildcard: a new cause arm is a compile error here until it has a
     sample above. *)
  let cause_index = function
    | Keeper_internal_error.Fenced_masc _ -> 0
    | Keeper_internal_error.Fenced_core _ -> 1
  in
  check
    "fence cause samples cover every arm"
    (List.sort_uniq Int.compare (List.map cause_index causes) = List.init 2 Fun.id);
  let envelopes =
    List.concat_map
      (fun cause ->
         [ Keeper_internal_error.Provider_attempt_effect_fenced
             { runtime_id = "claude_code.claude-sonnet-5"
             ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
             ; cause
             }
         ; Keeper_internal_error.Tool_correction_lost
             { runtime_id = "claude_code.claude-sonnet-5"
             ; effect_disposition =
                 Keeper_provider_attempt_effect_core.Observation_unavailable
             ; reject_count = 2
             ; cause
             }
         ])
      causes
  in
  List.iter
    (fun envelope ->
       let json = Keeper_internal_error.masc_internal_error_to_json envelope in
       check
         "a fence writes its cause as an object, never a string"
         (match json with
          | `Assoc fields ->
            (match List.assoc_opt "cause" fields with
             | Some (`Assoc _) -> true
             | Some _ | None -> false)
          | _ -> false);
       check
         "a fence round-trips through the internal error codec"
         (Keeper_internal_error.parse_masc_internal_error_json json = Some envelope);
       check
         "a fence survives the carried-error string boundary"
         (Keeper_internal_error.classify_masc_internal_error
            (Keeper_internal_error.core_error_of_masc_internal_error envelope)
          = Some envelope))
    envelopes;
  (* The incident: a fence whose cause is a MASC terminal effect failure.
     Serialized, it must contain no escaped quote --
     that byte pair is what buried the one sentence a person needed. *)
  let incident =
    Keeper_internal_error.Provider_attempt_effect_fenced
      { runtime_id = "claude_code.claude-sonnet-5"
      ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
      ; cause = Keeper_internal_error.Fenced_masc nested_masc
      }
  in
  let serialized =
    Yojson.Safe.to_string (Keeper_internal_error.masc_internal_error_to_json incident)
  in
  let contains_escaped_quote text =
    let rec loop i =
      if i + 1 >= String.length text then false
      else if text.[i] = '\\' && text.[i + 1] = '"' then true
      else loop (i + 1)
    in
    loop 0
  in
  check
    "the incident fence serializes with no escaped JSON document inside it"
    (not (contains_escaped_quote serialized));
  let contains ~needle text =
    let n = String.length needle and t = String.length text in
    let rec loop i = i + n <= t && (String.sub text i n = needle || loop (i + 1)) in
    n = 0 || loop 0
  in
  check
    "the incident sentence survives as its own leaf"
    (contains ~needle:"no MSX machine is loaded: call masc_msx_load first" serialized);
  check
    "the incident fence round-trips whole"
    (Keeper_internal_error.parse_masc_internal_error_json
       (Yojson.Safe.from_string serialized)
     = Some incident);
  let fence_rejects label cause =
    check
      label
      (Keeper_internal_error.parse_masc_internal_error_json
         (`Assoc
             [ "kind", `String Keeper_internal_error.provider_attempt_effect_fenced_kind
             ; "runtime_id", `String "claude_code.claude-sonnet-5"
             ; "effect_disposition", `String "effect_attempted"
             ; "cause", cause
             ])
       = None)
  in
  fence_rejects
    "a fence refuses a cause written as a string"
    (`String "Provider 'codex_app_server' unavailable: stdout closed");
  fence_rejects
    "a fence refuses a cause of an unknown kind"
    (`Assoc [ "kind", `String "fenced_prose"; "core", `Assoc [] ]);
  fence_rejects
    "a fence refuses a cause with a field it does not know"
    (`Assoc
        [ "kind", `String "fenced_core"
        ; "core", `Assoc [ "category", `String "io"; "message", `String "boom" ]
        ; "severity", `String "high"
        ]);
  fence_rejects
    "a fence refuses a core cause with an unknown category"
    (`Assoc
        [ "kind", `String "fenced_core"
        ; "core"
        , `Assoc [ "category", `String "vibes"; "message", `String "boom" ]
        ]);
  fence_rejects
    "a fence refuses a core cause missing its message"
    (`Assoc [ "kind", `String "fenced_core"; "core", `Assoc [ "category", `String "io" ] ]);
  check
    "a fence refuses a missing cause"
    (Keeper_internal_error.parse_masc_internal_error_json
       (`Assoc
           [ "kind", `String Keeper_internal_error.provider_attempt_effect_fenced_kind
           ; "runtime_id", `String "claude_code.claude-sonnet-5"
           ; "effect_disposition", `String "effect_attempted"
           ])
     = None)
;;

let test_failure_core () =
  (* Every agent-core category has a wire spelling this module parses back. *)
  let category_index : Agent_core.Error.category -> int = function
    | Agent_core.Error.Api_category -> 0
    | Agent_core.Error.Provider_category -> 1
    | Agent_core.Error.Agent_category -> 2
    | Agent_core.Error.Mcp_category -> 3
    | Agent_core.Error.Config_category -> 4
    | Agent_core.Error.Serialization_category -> 5
    | Agent_core.Error.Io_category -> 6
    | Agent_core.Error.Orchestration_category -> 7
    | Agent_core.Error.Internal_category -> 8
    | Agent_core.Error.Media_category -> 9
  in
  let categories =
    [ Agent_core.Error.Api_category
    ; Agent_core.Error.Provider_category
    ; Agent_core.Error.Agent_category
    ; Agent_core.Error.Mcp_category
    ; Agent_core.Error.Config_category
    ; Agent_core.Error.Serialization_category
    ; Agent_core.Error.Io_category
    ; Agent_core.Error.Orchestration_category
    ; Agent_core.Error.Internal_category
    ; Agent_core.Error.Media_category
    ]
  in
  check
    "the category samples cover every agent-core category"
    (List.sort_uniq Int.compare (List.map category_index categories)
     = List.init 10 Fun.id);
  List.iter
    (fun category ->
       let core = { Keeper_request_failure_core.category; message = "boom" } in
       check
         "a core failure round-trips through its codec"
         (Keeper_request_failure_core.of_yojson
            (Keeper_request_failure_core.to_yojson core)
          = Ok core))
    categories;
  check
    "a core failure summary stays on one line"
    (Keeper_request_failure_core.summary (core_of "first\nsecond\rthird")
     = "internal: first second third");
  (* The category says "internal" once. Agent-core renders an [Internal] error
     as "Internal error: <payload>", so keeping that rendering would say it
     twice. *)
  check
    "an internal failure's message is its payload, not agent-core's rendering"
    ((core_of "snapshot fingerprint invalid").Keeper_request_failure_core.message
     = "snapshot fingerprint invalid");
  (* The other families name the specific failure, which the coarse category
     does not carry, so their rendering is kept whole. *)
  check
    "a rate limit keeps what agent-core wrote"
    ((Keeper_request_failure_core.of_core_error
        (Agent_core.Error.Api
           (Llm_provider.Retry.RateLimited
              { retry_after = None; message = "slow down" })))
       .Keeper_request_failure_core.message
     = "Rate limited: slow down (retry_after: none)")
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "typed failure details"
    , [ case "a terminal effect's detail" test_terminal_effect_detail
      ; case "a fence's cause" test_fence_cause
      ; case "an agent-core failure" test_failure_core
      ] )
  ]
;;
