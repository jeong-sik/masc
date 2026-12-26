module Schema = Keeper_structured_output_schema

let system_prompt ~tells_place ~tells_instructions =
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
  Prompt_registry.render_prompt_template
    Prompt_names.judge_effect
    [ "input_speaker", input_speaker
    ; "destination", destination
    ; "keeper_instructions", keeper_instructions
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

let named_first names fields =
  List.filter_map
    (fun name -> Option.map (fun value -> name, value) (List.assoc_opt name fields))
    names
  @ List.filter (fun (name, _) -> not (List.mem name names)) fields
;;

(* A provider whose cache goes by the start of a text reads there what the question before
   began with, at a small part of the price. The questions of one turn share most of what
   they hold: the instructions, the start of the turn and the calls that ended earlier. *)
let question_text (context_bundle : Yojson.Safe.t) =
  let turn = "request_context" in
  let shared_first name value =
    match (value : Yojson.Safe.t) with
    | `Assoc fields when String.equal name turn ->
      `Assoc (named_first [ "initial"; "completed_tool_calls" ] fields)
    | other -> other
  in
  Yojson.Safe.to_string
    (match context_bundle with
     | `Assoc fields ->
       `Assoc
         (List.map (fun (name, value) -> name, shared_first name value) fields
          |> named_first [ "keeper_name"; Hitl_summary_request.instructions_key; turn ])
     | other -> other)
;;

(* Exact-output requests go straight to a provider: no history, no media. *)
let message role text = Llm_provider.Types.text_message role text

let messages_of ~system_prompt ~output_contract ~context_bundle =
  [ message Llm_provider.Types.System system_prompt
  ; message Llm_provider.Types.User output_contract
  ; message Llm_provider.Types.User (question_text context_bundle)
  ]
;;
