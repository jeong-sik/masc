open Result.Syntax
module Wire = Keeper_process_wire
module Blocks = Llm_provider.Api_common

let projection_to_wire : Tool_output.model_projection -> Wire.result_projection = function
  | Store_above { threshold_bytes } -> Store_above threshold_bytes
  | Inline_up_to { maximum_bytes } -> Inline_up_to maximum_bytes
;;

let projection_of_wire : Wire.result_projection -> Tool_output.model_projection = function
  | Store_above threshold_bytes -> Store_above { threshold_bytes }
  | Inline_up_to maximum_bytes -> Inline_up_to { maximum_bytes }
;;

let output_to_wire (output : Tool_result.output_payload) : Wire.tool_output =
  { data = output.data
  ; retained_artifacts =
      List.map Tool_output.normalized_artifact_ref_to_json output.retained_artifacts
  ; content_blocks = Option.map (List.map Blocks.content_block_to_json) output.content_blocks
  ; metadata = output.metadata
  ; tool_name = output.tool_name
  ; duration_ms = output.duration_ms
  }
;;

let result_to_wire : Tool_result.result -> Wire.tool_result = function
  | Completed output -> Tool_completed (output_to_wire output)
  | Deferred output -> Tool_deferred (output_to_wire output)
  | Failed failure ->
    Tool_failed
      { effect_disposition =
          Tool_result.failure_effect_disposition_to_string failure.effect_disposition
      ; class_ = Tool_result.tool_failure_class_to_string failure.class_
      ; message = failure.message
      ; explicit_data =
          (match failure.data_source with
           | Message_as_data -> None
           | Explicit_data data -> Some data)
      ; metadata = failure.metadata
      ; tool_name = failure.tool_name
      ; duration_ms = failure.duration_ms
      }
;;

let rec all decode = function
  | [] -> Ok []
  | item :: rest ->
    let* item = decode item in
    let* rest = all decode rest in
    Ok (item :: rest)
;;

let artifact_of_wire json =
  match Tool_output.normalized_artifact_ref_of_json json with
  | Decoded_normalized_artifact_ref artifact -> Ok artifact
  | Not_normalized_artifact_ref -> Error "a retained artifact is not an artifact reference"
  | Invalid_normalized_artifact_ref { detail } -> Error detail
;;

let output_of_wire (output : Wire.tool_output) =
  let* retained_artifacts = all artifact_of_wire output.retained_artifacts in
  let+ content_blocks =
    match output.content_blocks with
    | None -> Ok None
    | Some blocks ->
      all
        (fun block ->
          Blocks.content_block_of_json_result block
          |> Result.map_error Blocks.content_block_decode_error_to_string)
        blocks
      |> Result.map Option.some
  in
  ({ data = output.data
   ; retained_artifacts
   ; content_blocks
   ; metadata = output.metadata
   ; tool_name = output.tool_name
   ; duration_ms = output.duration_ms
   }
   : Tool_result.output_payload)
;;

let failure_of_wire (failure : Wire.tool_failure) =
  let* effect_disposition =
    Tool_result.failure_effect_disposition_of_string failure.effect_disposition
    |> Option.to_result ~none:("unknown effect disposition " ^ failure.effect_disposition)
  in
  let+ class_ =
    Tool_result.tool_failure_class_of_string failure.class_
    |> Option.to_result ~none:("unknown failure class " ^ failure.class_)
  in
  ({ effect_disposition
   ; class_
   ; message = failure.message
   ; data_source =
       (match failure.explicit_data with
        | None -> Message_as_data
        | Some data -> Explicit_data data)
   ; metadata = failure.metadata
   ; tool_name = failure.tool_name
   ; duration_ms = failure.duration_ms
   }
   : Tool_result.failure_payload)
;;

let result_of_wire : Wire.tool_result -> (Tool_result.result, string) result = function
  | Tool_completed output -> Result.map (fun output -> Tool_result.Completed output) (output_of_wire output)
  | Tool_deferred output -> Result.map (fun output -> Tool_result.Deferred output) (output_of_wire output)
  | Tool_failed failure -> Result.map (fun failure -> Tool_result.Failed failure) (failure_of_wire failure)
;;

let result_of_answer ~tool_name answer =
  let failed effect_disposition message =
    Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure
      ~start_time:(Tool_timing.start ()) ~effect_disposition message
  in
  match (answer : Wire.call_answer) with
  | Answered result ->
    (match result_of_wire result with
     | Ok result -> result
     | Error detail ->
       failed Tool_result.Effect_outcome_unknown
         ("The server ran the tool, and its result did not decode: " ^ detail))
  | Call_refused detail -> failed Tool_result.Proven_pre_effect detail
  | Outcome_unknown ->
    failed Tool_result.Effect_outcome_unknown
      "The server restarted while it ran this tool. Read the current state before asking again."
;;
