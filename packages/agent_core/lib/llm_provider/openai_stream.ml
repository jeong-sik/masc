(* See openai_stream.mli for module rationale. *)

open Types
open Openai_wire
open Result.Syntax
module Blocks = Block_events
module State = Openai_stream_state

(* The pair belongs to one chunk. It is never put together from two partial
   headers, and the requested model never stands in for the reported one. *)
let prelude (chunk : openai_chunk) (t : State.t) =
  match t.prelude with
  | Awaiting_reported_metadata
    when not
           (Api_common.string_is_blank chunk.chunk_id
            || Api_common.string_is_blank chunk.chunk_model) ->
    { t with prelude = Reported_prelude_published }
    |> State.emit
         (MessageStart { id = chunk.chunk_id; model = chunk.chunk_model; usage = None })
  | Awaiting_reported_metadata | Reported_prelude_published | Output_without_prelude -> t
;;

(* A start that came after output would be read as the start of another answer,
   so the first output closes the time for one. *)
let without_prelude (t : State.t) =
  match t.prelude with
  | Awaiting_reported_metadata -> { t with prelude = Output_without_prelude }
  | Reported_prelude_published | Output_without_prelude -> t
;;

let reasoning (chunk : openai_chunk) t =
  match chunk.delta_reasoning with
  | None -> t
  | Some "" -> State.stop_thinking t
  | Some piece -> State.start_thinking t |> State.with_blocks (Blocks.thinking piece)
;;

let reasoning_details (chunk : openai_chunk) t =
  match chunk.delta_reasoning_details with
  | None -> t
  | Some { delta_reasoning_content = reasoning_content; delta_details = details } ->
    State.start_thinking t
    |> State.with_blocks
         (Blocks.reasoning_details (ReasoningDetailsDelta { reasoning_content; details }))
;;

let content (chunk : openai_chunk) t =
  Option.fold chunk.delta_content ~none:t ~some:(fun piece ->
    State.with_blocks (Blocks.content piece) t)
;;

(* An image arrives whole, in the [images] of the delta or as a content part. *)
let image blocks (media_type, source) =
  let blocks, index =
    Blocks.add_block ~content_type:"image" (MediaDelta { media_type; source }) blocks
  in
  Blocks.stop index blocks
;;

let images (chunk : openai_chunk) =
  State.with_blocks (fun blocks -> List.fold_left image blocks chunk.delta_images)
;;

let tool_call (delta : openai_tool_call_delta) (t : State.t) =
  let+ blocks, call =
    Blocks.tool_call
      ~protocol:"openai"
      ~wire_index:delta.tc_index
      ~id:delta.tc_id
      ~name:delta.tc_name
      ~unnamed:Continues_its_index
      t.blocks
  in
  { t with blocks = Blocks.tool_arguments call delta.tc_arguments blocks }
;;

let finish (chunk : openai_chunk) (t : State.t) =
  match chunk.finish_reason, chunk.chunk_usage with
  | Some reason, usage ->
    (* A "tool_calls" finish is provisional here. The accumulator settles it
       against the calls it put together ([Stop_reason_wire.reconcile]). *)
    let stop_reason =
      Stop_reason_wire.provisional_of_string reason
      |> Stop_reason_wire.with_refusal ~has_refusal:t.refusal_seen
    in
    State.with_blocks Blocks.finish t
    |> State.with_blocks Blocks.replay_inline_content
    |> State.emit (MessageDelta { stop_reason = Some stop_reason; usage })
  (* With [stream_options.include_usage] the totals come alone, in a chunk
     after the one that finished. *)
  | None, (Some _ as usage) -> State.emit (MessageDelta { stop_reason = None; usage }) t
  | None, None -> t
;;

let read_chunk (chunk : openai_chunk) (t : State.t) =
  let+ t =
    { t with refusal_seen = t.refusal_seen || chunk.delta_refusal }
    |> prelude chunk
    |> reasoning chunk
    |> reasoning_details chunk
    |> content chunk
    |> images chunk
    |> State.each tool_call chunk.delta_tool_calls
  in
  let t = finish chunk t in
  if Blocks.has_events t.blocks then without_prelude t else t
;;

let openai_chunk_to_events stream chunk = State.advance stream (read_chunk chunk)

let openai_sse_parse_result_to_events stream = function
  | Openai_chunk chunk -> openai_chunk_to_events stream chunk
  | Openai_done ->
    State.advance stream (fun t -> Ok (without_prelude t |> State.emit MessageStop))
  | Openai_empty -> [], None
  | Openai_provider_error { message; error_type; provider_status; report; raw } ->
    [ SSEError { message; error_type; provider_status; report; raw } ], None
  | Openai_parse_failed { reason; raw } -> [ SSEParseFailed { reason; raw } ], None
  | Openai_undeclared_reasoning_member { declared; member; raw } ->
    (* The stream fails on the chunk that exposed the row. The event keeps
       both members typed so the consumer can name the setting to correct;
       the raw payload is the evidence. *)
    [ SSEUndeclaredReasoningMember { declared; member; raw } ], None
;;
