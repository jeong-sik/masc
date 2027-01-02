(* See gemini_stream.mli for module rationale. *)

open Types
open Result.Syntax
module Blocks = Block_events
module State = Openai_stream_state

(* A chunk that contradicts the ones before it. *)
exception Contradicts of string

let contradicts reason = raise (Contradicts reason)

let message_start (chunk : Gemini_wire.gemini_chunk) (t : State.t) =
  match chunk.gem_model with
  | None -> t
  | Some raw_model ->
    (match Model_id.of_string raw_model, t.gemini_model with
     | Error reason, _ ->
       contradicts (Printf.sprintf "gemini.modelVersion invalid: %s" reason)
     | Ok model, None ->
       let start =
         MessageStart { id = ""; model = Model_id.to_string model; usage = None }
       in
       State.emit start { t with gemini_model = Some model }
     | Ok model, Some first when Model_id.equal first model -> t
     | Ok _, Some _ ->
       contradicts "gemini.modelVersion changed within one streamed response")
;;

(* {1 Parts} *)

let is_spoken_thought (part : Gemini_part.t) =
  match part.payload with
  | Text { thought; text } -> thought && not (String.equal text "")
  | Function_call _ | Inline_data _ -> false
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

let media_part (media : Gemini_part.media) delta signature blocks =
  let target, content_type =
    match media with
    | Image -> Backend_gemini.Gemini_image_part, "image"
    | Audio -> Backend_gemini.Gemini_audio_part, "audio"
    | Document -> Backend_gemini.Gemini_document_part, "document"
  in
  match signature with
  | Some signature -> signed_part ~target ~content_type delta signature blocks
  | None -> fst (Blocks.add_block ~content_type delta blocks)
;;

let function_call ~part_index ~id ~name ~args signature blocks =
  let carrier =
    Option.map
      (fun thought_signature tool_use_id ->
         Backend_gemini.gemini_thought_signature_payload ~tool_use_id ~thought_signature)
      signature
  in
  let+ blocks, call =
    Blocks.tool_call
      ?carrier
      ~protocol:"gemini"
      ~wire_index:part_index
      ~id
      ~name:(Some name)
      ~unnamed:Is_a_new_call
      blocks
  in
  let arguments = Openai_wire.Args_complete (Tool_call_input.to_text args) in
  Blocks.tool_arguments call (Some arguments) blocks
;;

let read_part (part_index, ({ payload; signature } : Gemini_part.t)) (t : State.t) =
  let+ blocks =
    match payload with
    | Text { thought; text } -> Ok (text_part ~thought text signature t.blocks)
    | Function_call { id; name; args } ->
      function_call ~part_index ~id ~name ~args signature t.blocks
    | Inline_data { media; media_type; data } ->
      let delta = MediaDelta { media_type; source = Base64 data } in
      Ok (media_part media delta signature t.blocks)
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

type gemini_chunk_to_events_error = { reason : string }

let gemini_chunk_to_events stream chunk =
  match State.advance stream (read_chunk chunk) with
  | events -> Ok events
  | exception Contradicts reason ->
    Error { reason = "gemini_sse_chunk_decode_failure: " ^ reason }
;;
