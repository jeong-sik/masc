open Alcotest
open Masc

let schema_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let schema_property key schema =
  match schema_member "properties" schema with
  | Some (`Assoc properties) ->
    (match List.assoc_opt key properties with
     | Some value -> value
     | None -> failf "missing schema property %S" key)
  | _ -> failf "schema has no object properties while looking for %S" key
;;

let schema_items schema =
  match schema_member "items" schema with
  | Some value -> value
  | None -> fail "schema has no items member"
;;

let enum_strings schema =
  match schema_member "enum" schema with
  | Some (`List values) ->
    values
    |> List.filter_map (function
      | `String value -> Some value
      | _ -> None)
    |> List.sort String.compare
  | _ -> fail "schema has no enum member"
;;

let required_strings schema =
  match schema_member "required" schema with
  | Some (`List values) ->
    values
    |> List.filter_map (function
      | `String value -> Some value
      | _ -> None)
    |> List.sort String.compare
  | _ -> fail "schema has no required member"
;;

let type_strings schema =
  match schema_member "type" schema with
  | Some (`List values) ->
    values
    |> List.filter_map (function
      | `String value -> Some value
      | _ -> None)
    |> List.sort String.compare
  | Some (`String value) -> [ value ]
  | _ -> fail "schema has no type member"
;;

let allows_additional_properties schema =
  match schema_member "additionalProperties" schema with
  | Some (`Bool value) -> value
  | _ -> false
;;

let has_no_response_format provider_cfg =
  match provider_cfg.Llm_provider.Provider_config.response_format with
  | Agent_core.Types.Off -> true
  | Agent_core.Types.JsonMode | Agent_core.Types.JsonSchema _ -> false
;;
let test_operator_remote_tool_name_ssot_matches_remote_schemas () =
  let schema_names =
    Operator_tool.remote_schemas
    |> List.map (fun (schema : Masc_domain.tool_schema) -> schema.name)
    |> List.sort String.compare
  in
  (* remote_tool_names is derived from remote_schemas, so their agreement is
     structural and not worth asserting. What is worth pinning is the policy
     those two express: which operator tools the remote profile advertises.
     Operator_tool.remote_schema decides it constructor by constructor, and
     masc_operator_judgment_write is deliberately absent. *)
  check
    (list string)
    "operator remote profile advertises exactly these"
    [ "masc_operator_action"
    ; "masc_operator_board_attention_quarantine_requeue"
    ; "masc_operator_confirm"
    ; "masc_operator_digest"
    ; "masc_operator_snapshot"
    ; "masc_operator_task_recovery_resolve"
    ]
    schema_names;
  check
    bool
    "judgment_write stays off the remote profile"
    false
    (List.mem "masc_operator_judgment_write" Operator_tool.remote_tool_names);
  check bool "Board quarantine recovery cannot bypass operator profile" false
    (Tool_catalog.allow_direct_call
       "masc_operator_board_attention_quarantine_requeue")
  ;
  check bool "task recovery cannot bypass operator profile" false
    (Tool_catalog.allow_direct_call "masc_operator_task_recovery_resolve")
;;

let test_fusion_judge_schema_uses_parser_wire_contract () =
  let schema = Keeper_structured_output_schema.fusion_judge_output_schema in
  (* The conclusion constraint depends on the decision: Answer/Recommend
     require content, while Insufficient may leave resolved_answer empty.
     Inspect each complete synthesis branch, preserving the consumer checks. *)
  let branches =
    match schema_member "oneOf" schema with
    | Some (`List branches) -> branches
    | _ -> fail "fusion synthesis schema has no oneOf branches"
  in
  let branch_kind branch =
    branch
    |> schema_property Fusion_judge_parse.wire_field_decision
    |> schema_property Fusion_judge_parse.wire_field_decision_kind
    |> enum_strings
  in
  check (list string) "fusion decision variants"
    (List.sort String.compare
       [ Fusion_judge_parse.wire_decision_answer
       ; Fusion_judge_parse.wire_decision_insufficient
       ; Fusion_judge_parse.wire_decision_recommend ])
    (List.concat_map branch_kind branches |> List.sort String.compare);
  let check_nonblank field =
    check (list string) "nonblank conclusion requires a string" ["string"]
      (type_strings field);
    match schema_member "pattern" field with
    | Some (`String pattern) ->
      check string "conclusion excludes Unicode White_Space"
        "[^\t\n\011\012\r \u{0085}\u{00a0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}]" pattern
    | _ -> fail "conclusion has no nonblank constraint"
  in
  List.iter (fun branch ->
    check (list string) "fusion judge required fields"
      (List.sort String.compare
         [ Fusion_judge_parse.wire_field_decision
         ; Fusion_judge_parse.wire_field_resolved_answer ])
      (required_strings branch);
    check bool "synthesis branch explicitly forbids additional properties" true
      (schema_member "additionalProperties" branch = Some (`Bool false));
    let decision = schema_property Fusion_judge_parse.wire_field_decision branch in
    let resolved = schema_property Fusion_judge_parse.wire_field_resolved_answer branch in
    (match branch_kind branch with
     | ["answer"] ->
       check_nonblank resolved;
       check_nonblank (schema_property Fusion_judge_parse.wire_field_answer decision)
     | ["recommend"] ->
       check_nonblank resolved;
       check_nonblank (schema_property Fusion_judge_parse.wire_field_recommend_action decision);
       check_nonblank (schema_property Fusion_judge_parse.wire_field_recommend_rationale decision)
     | ["insufficient"] ->
       check (list string) "insufficient conclusion remains a string" ["string"]
         (type_strings resolved);
       check bool "insufficient need not invent an answer" true
         (schema_member "pattern" resolved = None)
     | _ -> fail "synthesis branch does not name exactly one known decision");
    let consensus_text_schema =
      branch
      |> schema_property Fusion_judge_parse.wire_field_consensus
      |> schema_items
      |> schema_property Fusion_judge_parse.wire_field_consensus_text
    in
    let position_stance_schema =
      branch
      |> schema_property Fusion_judge_parse.wire_field_contradictions
      |> schema_items
      |> schema_property Fusion_judge_parse.wire_field_positions
      |> schema_items
      |> schema_property Fusion_judge_parse.wire_field_stance
    in
    check (list string) "consensus text remains a string" ["string"]
      (type_strings consensus_text_schema);
    check (list string) "position stance remains a string" ["string"]
      (type_strings position_stance_schema)) branches
;;

let test_librarian_source_requirement_matches_the_domain () =
  let module Context = Keeper_librarian_context in
  let source : Context.source = { reference = "event:new"; content = `Null } in
  let pocket references = `Assoc
    [ "merge_contexts", `List []; "sources", `List (List.map (fun s -> `String s) references)
    ; "context", `String "Pending input"; "next_steps", `List [] ] in
  List.iter (fun (label, sources, pockets, accepted) ->
    let working_contexts = `List pockets in
    let output = `Assoc
      [ Keeper_librarian.wire_field_working_contexts, working_contexts ] in
    let schema_result = Tool_input_validation.validate
      ~schema:Keeper_structured_output_schema.librarian_working_context_output_schema
      ~name:"librarian_output" ~args:output () in
    check bool (label ^ ": declared JSON schema") accepted (Result.is_ok schema_result);
    let input = { Context.empty with sources } in
    check bool (label ^ ": domain selection") accepted
      (Result.is_ok (Context.select input working_contexts)))
    [ "no current input needs no pocket", [], [], true
    ; "a pocket without any input is invalid", [], [pocket []], false
    ; "a current input cannot be replaced by an empty source list", [source], [pocket []], false
    ; "a source-backed pocket is accepted", [source], [pocket ["s1"]], true ]
;;

(* The reviewer config must reach json_object-only providers. Counterfactual
   first: a native schema request on a Glm-kind config is rejected by the AGENT_CORE
   contract — that rejection is exactly what left every task nonterminal
   fleet-wide on a Glm evaluator runtime (2026-07-21). The reviewer transform
   must therefore request no wire format at all and validate on Glm. *)
let glm_provider_config () =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.Glm
    ~model_id:"glm-5-turbo"
    ~base_url:"https://glm.invalid/api/paas/v4"
    ()
;;

let test_anti_rationalization_reviewer_config_reaches_glm () =
  let reviewer =
    Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config
      (glm_provider_config ())
  in
  check bool "reviewer config carries no wire response format" true
    (has_no_response_format reviewer)
;;

(* The reviewer's requests join the verifier lane's admission queue. Its copy
   of the config carries that lane's class whatever class the incoming
   runtime config has, so a verdict never inherits an interactive turn's
   [Priority]. Three incoming classes are tried so that at least two differ
   from the lane's. *)
let test_anti_rationalization_reviewer_config_takes_the_verifier_lane_class () =
  let lane_class =
    Llm_provider.Admission_class.to_string
      (Standalone_lane.admission_class Standalone_lane.Verifier)
  in
  List.iter
    (fun incoming_class ->
       let incoming =
         { (glm_provider_config ()) with
           Llm_provider.Provider_config.admission_class = incoming_class
         }
       in
       let reviewer =
         Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config
           incoming
       in
       check string
         (Printf.sprintf "an incoming %s config becomes the verifier lane's class"
            (Llm_provider.Admission_class.to_string incoming_class))
         lane_class
         (Llm_provider.Admission_class.to_string
            reviewer.Llm_provider.Provider_config.admission_class))
    Llm_provider.Admission_class.[ Priority; Standard; Background ]
;;

let test_anti_rationalization_reviewer_config_clears_preset_response_format () =
  let preset =
    { (glm_provider_config ()) with
      response_format = Agent_core.Types.JsonMode
    }
  in
  let reviewer =
    Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config preset
  in
  check
    bool
    "a pre-set response format on the incoming config is cleared, not inherited"
    true
    (has_no_response_format reviewer)
;;


let test_board_attention_batch_schema_uses_contract_ssot () =
  let schema =
    Keeper_structured_output_schema.board_attention_judgment_batch_output_schema
  in
  check
    (list string)
    "Board attention batch required fields"
    [ "verdicts" ]
    (required_strings schema);
  let item = schema |> schema_property "verdicts" |> schema_items in
  check
    (list string)
    "Board attention batch item required fields"
    [ "candidate_id"; "decision"; "rationale" ]
    (required_strings item);
  check
    (list string)
    "Board attention batch decision enum"
    (List.sort String.compare Keeper_board_attention_judgment.decision_tokens)
    (item |> schema_property "decision" |> enum_strings);
  check bool "Board attention batch item is closed" false
    (allows_additional_properties item);
  check bool "Board attention batch envelope is closed" false
    (allows_additional_properties schema)
;;


(* Regression guard for #25494. The deterministic subcall shape used to be
   hand-copied at each site; the second site's comment read "Mirror the
   librarian tuning". Thinking suppression is the load-bearing part —
   reasoning-capable providers otherwise spend the whole output budget on
   thinking and return empty visible text (consolidation logged 256
   consecutive Empty_response outcomes that way on 2026-07-20). These pin
   the fields so removing the suppression from the shared helper fails here
   instead of silently at one call site. *)

let base_provider_cfg () =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.Anthropic
    ~model_id:"fake"
    ~base_url:"http://localhost"
    ()
;;

let test_deterministic_subcall_suppresses_thinking () =
  let cfg =
    Keeper_structured_output_schema.for_deterministic_subcall
      ~max_tokens:(Some 512)
      (base_provider_cfg ())
  in
  check
    (option bool)
    "enable_thinking must be explicitly false"
    (Some false)
    cfg.Llm_provider.Provider_config.enable_thinking;
  check
    (option bool)
    "preserve_thinking must be explicitly false"
    (Some false)
    cfg.Llm_provider.Provider_config.preserve_thinking
;;

let test_deterministic_subcall_disables_tool_surface () =
  let cfg =
    Keeper_structured_output_schema.for_deterministic_subcall
      ~max_tokens:None
      (base_provider_cfg ())
  in
  check
    bool
    "tool_choice must be cleared"
    true
    (cfg.Llm_provider.Provider_config.tool_choice = None);
  check
    bool
    "parallel tool use must be disabled"
    true
    cfg.Llm_provider.Provider_config.disable_parallel_tool_use
;;

let test_deterministic_subcall_passes_max_tokens_through () =
  let cfg =
    Keeper_structured_output_schema.for_deterministic_subcall
      ~max_tokens:(Some 8192)
      (base_provider_cfg ())
  in
  check
    (option int)
    "max_tokens is the caller's, not the helper's"
    (Some 8192)
    cfg.Llm_provider.Provider_config.max_tokens
;;

let () =
  run
    "keeper-structured-output-schema"
    [ ( "dashboard schemas"
      , [ test_case
            "operator remote tool-name SSOT matches remote schemas"
            `Quick
            test_operator_remote_tool_name_ssot_matches_remote_schemas
        ] )
    ; ( "fusion schemas"
      , [ test_case
            "fusion judge schema uses parser wire contract"
            `Quick
            test_fusion_judge_schema_uses_parser_wire_contract
        ] )
    ; ( "librarian schemas"
      , [ test_case
            "working contexts require a source in both schema and domain"
            `Quick
            test_librarian_source_requirement_matches_the_domain
        ] )
    ; ( "verdict schemas"
      , [ test_case
            "anti-rationalization reviewer config reaches a Glm provider"
            `Quick
            test_anti_rationalization_reviewer_config_reaches_glm
        ; test_case
            "anti-rationalization reviewer config clears a pre-set response format"
            `Quick
            test_anti_rationalization_reviewer_config_clears_preset_response_format
        ; test_case
            "anti-rationalization reviewer config takes the verifier lane's class"
            `Quick
            test_anti_rationalization_reviewer_config_takes_the_verifier_lane_class
        ; test_case
            "Board attention batch schema uses contract SSOT"
            `Quick
            test_board_attention_batch_schema_uses_contract_ssot
        ] )
    ; ( "deterministic_subcall_shape"
      , [ test_case
            "thinking is suppressed"
            `Quick
            test_deterministic_subcall_suppresses_thinking
        ; test_case
            "tool surface is disabled"
            `Quick
            test_deterministic_subcall_disables_tool_surface
        ; test_case
            "max_tokens passes through"
            `Quick
            test_deterministic_subcall_passes_max_tokens_through
        ] )
    ]
;;
