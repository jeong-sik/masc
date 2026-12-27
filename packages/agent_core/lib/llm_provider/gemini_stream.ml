(* See gemini_stream.mli for module rationale. *)

open Types
open Result.Syntax
module Blocks = Block_events
module State = Openai_stream_state

let member = Yojson.Safe.Util.member
let malformed reason = raise (Backend_gemini.Gemini_api_error reason)

let message_start (chunk : Gemini_wire.gemini_chunk) (t : State.t) =
  match chunk.gem_model with
  | None -> t
  | Some raw_model ->
    (match Model_id.of_string raw_model, t.gemini_model with
     | Error reason, _ ->
       malformed (Printf.sprintf "gemini.modelVersion invalid: %s" reason)
     | Ok model, None ->
       let start =
         MessageStart { id = ""; model = Model_id.to_string model; usage = None }
       in
       State.emit start { t with gemini_model = Some model }
     | Ok model, Some first when Model_id.equal first model -> t
     | Ok _, Some _ ->
       malformed "gemini.modelVersion changed within one streamed response")
;;

(* {1 Parts} *)

let is_thought = Cli_common_json.member_bool "thought"

let is_spoken_thought part =
  is_thought part && not (String.equal (Cli_common_json.member_str "text" part) "")
;;

let clock (chunk : Gemini_wire.gemini_chunk) t =
  if List.exists is_spoken_thought chunk.gem_parts
  then State.resume_thinking t
  else State.stop_thinking t
;;

(* A signature goes into a sealed block right before the block it signs. That
   block is the part and nothing else, so what follows starts a new one. *)
let signed_part ~target ~content_type delta thought_signature blocks =
  let blocks =
    match (target : Backend_gemini.gemini_part_signature_target) with
    | Gemini_text_part -> Blocks.end_text blocks
    | Gemini_thought_part -> Blocks.end_thinking blocks
    | Gemini_image_part | Gemini_audio_part | Gemini_document_part -> blocks
  in
  let sealed =
    Backend_gemini.gemini_part_thought_signature_payload ~target ~thought_signature
  in
  let blocks, _ =
    Blocks.open_block ~tool_id:sealed ~content_type:"redacted_thinking" blocks
  in
  fst (Blocks.add_block ~content_type delta blocks)
;;

let text_part ~thought text signature blocks =
  match thought, signature with
  | true, Some signature ->
    signed_part
      ~target:Gemini_thought_part
      ~content_type:"thinking"
      (ThinkingDelta text)
      signature
      blocks
  | false, Some signature ->
    signed_part
      ~target:Gemini_text_part
      ~content_type:"text"
      (TextDelta text)
      signature
      blocks
  | _, None when String.equal text "" -> blocks
  | true, None -> Blocks.thinking text blocks
  | false, None -> Blocks.text text blocks
;;

let media_part inline_data signature blocks =
  let target, block = Backend_gemini.media_content_block_of_inline_data inline_data in
  let content_type, delta =
    match block with
    | Image { media_type; source } -> "image", MediaDelta { media_type; source }
    | Audio { media_type; source } -> "audio", MediaDelta { media_type; source }
    | Document { media_type; source } -> "document", MediaDelta { media_type; source }
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | ToolResult _ ->
      malformed "Gemini inlineData decoder produced a non-media content block"
  in
  match signature with
  | Some signature -> signed_part ~target ~content_type delta signature blocks
  | None -> fst (Blocks.add_block ~content_type delta blocks)
;;

let function_call part_index call signature blocks =
  let args =
    match member "args" call with
    | `Null -> `Assoc []
    | args -> args
  in
  let carrier =
    Option.map
      (fun thought_signature tool_use_id ->
         Backend_gemini.gemini_thought_signature_payload ~tool_use_id ~thought_signature)
      signature
  in
  let+ blocks, tool_call =
    Blocks.tool_call
      ?carrier
      ~protocol:"gemini"
      ~wire_index:part_index
      ~id:(Yojson.Safe.Util.to_string_option (member "id" call))
      ~name:(Some (Cli_common_json.member_str "name" call))
      ~unnamed:Is_a_new_call
      blocks
  in
  let arguments = Openai_wire.Args_complete (Yojson.Safe.to_string args) in
  Blocks.tool_arguments tool_call (Some arguments) blocks
;;

(* [validate_gemini_part] lets a part through that holds exactly one thing:
   text, a call or media. *)
let read_part (part_index, part) (t : State.t) =
  let signature = Backend_gemini.thought_signature_of_part part in
  let+ blocks =
    match member "text" part, member "functionCall" part with
    | `String text, _ -> Ok (text_part ~thought:(is_thought part) text signature t.blocks)
    | _, (`Assoc _ as call) -> function_call part_index call signature t.blocks
    | _, _ -> Ok (media_part (member "inlineData" part) signature t.blocks)
  in
  { t with blocks }
;;

(* {1 The end of a chunk} *)

let finish (chunk : Gemini_wire.gemini_chunk) (t : State.t) =
  let usage =
    Option.map
      (fun usage ->
         { (Types.delta_usage_of_api_usage usage) with
           reasoning_tokens = chunk.gem_reasoning_tokens
         })
      chunk.gem_usage
  in
  let stop stop_reason =
    State.emit (MessageDelta { stop_reason = Some stop_reason; usage }) t
    |> State.emit MessageStop
  in
  match chunk.gem_finish_reason, usage with
  | Some (Gemini_candidate_finish_reason reason), _ ->
    let has_tool_use = not (Stream_tool_calls.is_empty (Blocks.tool_calls t.blocks)) in
    stop (Backend_gemini.stop_reason_of_finish_reason ~has_tool_use reason)
  | Some (Gemini_prompt_block_reason _), _ -> stop Refusal
  | None, Some _ -> State.emit (MessageDelta { stop_reason = None; usage }) t
  | None, None -> t
;;

let read_chunk (chunk : Gemini_wire.gemini_chunk) t =
  let parts = List.mapi (fun part_index part -> part_index, part) chunk.gem_parts in
  let+ t = message_start chunk t |> clock chunk |> State.each read_part parts in
  finish chunk t
;;

let rec validate_gemini_parts position = function
  | [] -> Ok ()
  | part :: rest ->
    let* () = Gemini_wire.validate_gemini_part ~position part in
    validate_gemini_parts (position + 1) rest
;;

type gemini_chunk_to_events_error = { reason : string }

let gemini_chunk_to_events stream (chunk : Gemini_wire.gemini_chunk) =
  match validate_gemini_parts 0 chunk.gem_parts with
  | Error reason -> Error { reason = "gemini_sse_chunk_shape_failure: " ^ reason }
  | Ok () ->
    (try Ok (State.advance stream (read_chunk chunk)) with
     | Backend_gemini.Gemini_api_error reason ->
       Error { reason = "gemini_sse_chunk_decode_failure: " ^ reason }
     | Yojson.Safe.Util.Type_error (reason, _) ->
       Error { reason = "gemini_sse_chunk_decode_type_error: " ^ reason }
     | Yojson.Safe.Util.Undefined (reason, _) ->
       Error { reason = "gemini_sse_chunk_decode_undefined: " ^ reason }
     | Invalid_argument reason ->
       Error { reason = "gemini_sse_chunk_decode_invalid_argument: " ^ reason })
;;
