(* See ollama_stream.mli for module rationale. *)

open Types
open Result.Syntax
open Ollama_wire
module Blocks = Block_events
module State = Openai_stream_state

let thinking (chunk : ollama_chunk) t =
  match chunk.oll_delta_thinking with
  | None | Some "" -> State.stop_thinking t
  | Some piece -> State.start_thinking t |> State.with_blocks (Blocks.thinking piece)
;;

let content (chunk : ollama_chunk) t =
  Option.fold chunk.oll_delta_content ~none:t ~some:(fun piece ->
    State.with_blocks (Blocks.content piece) t)
;;

(* Ollama sends whole calls, in one chunk or in several, and counts from 0
   again in each chunk. A whole call without an id is therefore a new one, even
   at an index that an earlier chunk used. *)
let tool_call (delta : ollama_tool_call_delta) (t : State.t) =
  let unnamed : Stream_tool_calls.unnamed =
    match delta.oll_tc_arguments with
    | Some (Openai_wire.Args_complete _) -> Is_a_new_call
    | Some (Openai_wire.Args_fragment _) | None -> Continues_its_index
  in
  let+ blocks, call =
    Blocks.tool_call
      ~protocol:"ollama"
      ~wire_index:delta.oll_tc_index
      ~id:delta.oll_tc_id
      ~name:delta.oll_tc_name
      ~unnamed
      t.blocks
  in
  { t with blocks = Blocks.tool_arguments call delta.oll_tc_arguments blocks }
;;

let delta_usage (chunk : ollama_chunk) : Types.delta_usage option =
  Option.map
    (fun (usage : Types.api_usage) ->
       { Types.empty_delta_usage with
         input_tokens = Some usage.input_tokens
       ; output_tokens = Some usage.output_tokens
       ; cache_read_input_tokens =
           Option.bind chunk.oll_timings (fun (timings : Types.inference_timings) ->
             timings.cache_n)
       ; cost_usd = usage.cost_usd
       })
    chunk.oll_usage
;;

(* The deltas before it may be on screen already. So a last chunk without a
   reason is not refused: the accumulator reports the answer as incomplete. *)
let finish (chunk : ollama_chunk) (t : State.t) =
  if not chunk.oll_is_done
  then t
  else (
    let has_tool_blocks = not (Stream_tool_calls.is_empty (Blocks.tool_calls t.blocks)) in
    let stop_reason =
      Option.map
        (fun reason ->
           Stop_reason_wire.of_finish
             (Stop_reason_wire.wire_finish_of_string reason)
             ~has_tool_blocks)
        chunk.oll_done_reason
    in
    State.with_blocks Blocks.finish t
    |> State.emit (MessageDelta { stop_reason; usage = delta_usage chunk })
    |> State.emit MessageStop)
;;

let read_chunk (chunk : ollama_chunk) t =
  let+ t =
    thinking chunk t |> content chunk |> State.each tool_call chunk.oll_tool_calls
  in
  finish chunk t
;;

let ollama_chunk_to_events stream chunk = State.advance stream (read_chunk chunk)
