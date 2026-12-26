module Schema = Keeper_structured_output_schema

let system_prompt ~tells_place ~tells_instructions ~tells_results =
  let open Result.Syntax in
  let* input_speaker =
    Prompt_registry.render_prompt_template Prompt_names.judge_input_speaker []
  in
  let* destination =
    Judge_field.explained ~told:tells_place Prompt_names.judge_destination
  in
  let* keeper_instructions =
    Judge_field.explained ~told:tells_instructions Prompt_names.judge_keeper_instructions
  in
  let* results =
    Judge_field.either
      ~told:tells_results
      Prompt_names.judge_effect_results
      ~untold:Prompt_names.judge_effect_results_unseen
  in
  let* read_text =
    Judge_field.either
      ~told:tells_results
      Prompt_names.judge_effect_read_text
      ~untold:Prompt_names.judge_effect_read_text_unseen
  in
  Prompt_registry.render_prompt_template
    Prompt_names.judge_effect
    [ "input_speaker", input_speaker
    ; "destination", destination
    ; "keeper_instructions", keeper_instructions
    ; "results", results
    ; "read_text", read_text
    ]
;;

(* The contract sentence lives in the keeper.hitl_summary.output_contract
   template; this function only supplies the canonical schema as data. A
   template that does not render is logged and falls back to the bare schema
   JSON, never to instruction prose written here. *)
let canonical_output_contract () =
  let schema_json = Yojson.Safe.to_string Schema.hitl_context_summary_schema in
  match
    Prompt_registry.render_prompt_template
      Prompt_names.judge_effect_output_contract
      [ "schema_json", schema_json ]
  with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.error
      "hitl summary output-contract prompt %s did not render, falling back to the bare \
       schema: %s"
      Prompt_names.judge_effect_output_contract
      detail;
    schema_json
;;

(* Exact-output requests go straight to a provider: no history, no media. *)
let message role text = Llm_provider.Types.text_message role text

let messages_of ~system_prompt ~output_contract ~context_bundle =
  [ message Llm_provider.Types.System system_prompt
  ; message Llm_provider.Types.User output_contract
  ; message Llm_provider.Types.User (Yojson.Safe.to_string context_bundle)
  ]
;;
