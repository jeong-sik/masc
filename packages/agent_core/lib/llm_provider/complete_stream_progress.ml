module Gaps = Measured_samples.Reservoir

(* Where a stream stands for the timeout that may end it. Before the first
   output it holds a label: waiting for the first frame, waiting for a delta
   after a frame that carried none, or a production a frame named before any
   output (a heartbeat, a block opening). After the first output it holds only
   the production the last named frame left it in. A stall before the first
   output is a [First_token] timeout whatever the label; a stall after it is
   [Stream_idle production]. The first output is also what the reader is told
   through [Http_stream_reader.Continue], so the budget that ran out and the
   knob in the message come from one fact. Every event
   [Streaming.sse_event_is_first_token_signal] accepts is one [chunk_of_event]
   names, so the move to [After_first_output] always has a production to
   carry. *)
type position =
  | Before_first_output of Http_error.stream_idle_state
  | After_first_output of Http_error.stream_production

type t =
  { provider : string
  ; model : string
  ; latency : Complete_common.latency_counter
  ; on_event : Types.sse_event -> unit
  ; on_telemetry : Telemetry_event.t -> unit
  ; on_gap : chunk_index:int -> inter_chunk_ms:float -> unit
  ; requested_at : float
  ; gaps : Gaps.t
  ; mutable position : position
  ; mutable produced : bool
  ; mutable kinds : Telemetry_event.streaming_kind_breakdown
  ; mutable chunks : int
  ; mutable first_chunk_ms : float option
  ; mutable last_chunk_ms : float option
  ; mutable first_token_ms : float option
    (** The first parsed frame and the first generated delta are distinct
        events. Either may lack a usable clock sample. *)
  ; mutable finished : bool
  }

let create ~provider ~model ~latency ~on_event ~on_telemetry ~on_gap =
  { provider
  ; model
  ; latency
  ; on_event
  ; on_telemetry
  ; on_gap
  ; requested_at = Unix.gettimeofday ()
  ; gaps = Gaps.create ~capacity:Telemetry_event.stream_gap_capacity ()
  ; position = Before_first_output Http_error.Awaiting_first_event
  ; produced = false
  ; kinds =
      { thinking = 0
      ; answer = 0
      ; tool_call_start = 0
      ; tool_call_arg_delta = 0
      ; tool_call_complete = 0
      ; substrate = 0
      ; heartbeat = 0
      ; done_ = 0
      }
  ; chunks = 0
  ; first_chunk_ms = None
  ; last_chunk_ms = None
  ; first_token_ms = None
  ; finished = false
  }
;;

type chunk =
  | Thinking
  | Answer
  | Tool_call_start
  | Tool_call_arg_delta
  | Tool_call_complete
  | Substrate
  | Heartbeat
  | Done

(* [None] leaves the stream where it was: a frame that names no production (a
   usage-only chunk, a message delta) is followed by the same wait. A failure
   is [None] too. It ends the read, so nothing waits after it, and the summary
   takes its label from the error the attempt returns. *)
let chunk_of_event ~block_kind_at (event : Types.sse_event) =
  match event with
  | ContentBlockStart { content_type = "tool_use"; _ } -> Some Tool_call_start
  | ContentBlockStart _ -> Some Substrate
  | ContentBlockDelta { delta; _ } ->
    (match delta with
     | TextDelta _ | TextSnapshot _ | MediaDelta _ -> Some Answer
     | ThinkingDelta _ | ThinkingSnapshot _ | ReasoningDetailsDelta _ -> Some Thinking
     | ThinkingSignatureDelta _ | RedactedThinkingSnapshot _ -> Some Substrate
     | InputJsonDelta _ | InputJsonSnapshot _ -> Some Tool_call_arg_delta)
  (* Closing a tool_use block is a tool call completing; closing any other
     block is that block ending. Every Anthropic turn ends with a
     content_block_stop, so a stall after a text block's stop is an idle gap in
     streaming_answer, not one while streaming a tool call. *)
  | ContentBlockStop { index } ->
    (match block_kind_at index with
     | Some Complete_stream_state.Tool_use_block -> Some Tool_call_complete
     | Some
         ( Complete_stream_state.Text_block | Thinking_block | Reasoning_details_block
         | Redacted_thinking_block | Tool_result_block _ | Image_block | Document_block
         | Audio_block | Unknown_block _ )
     | None -> None)
  | MessageStop -> Some Done
  | Ping -> Some Heartbeat
  | MessageStart _
  | MessageDelta _
  | InlineContentReplay _
  | ResponsesOutputItems _
  | PromptProgress _
  | Connected
  | Timeout _
  | StreamIncomplete _
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | NDJSONParseFailed _ -> None
;;

let production_of_chunk = function
  | Thinking -> Http_error.Streaming_thinking
  | Answer -> Http_error.Streaming_answer
  | Tool_call_start | Tool_call_arg_delta | Tool_call_complete ->
    Http_error.Streaming_tool_call
  | Substrate -> Http_error.Streaming_substrate
  | Heartbeat -> Http_error.Streaming_heartbeat
  | Done -> Http_error.Streaming_done
;;

(* What an inter-token gap measures between. A heartbeat is the provider saying
   the socket is alive, not the model saying anything, and [Done] ends the
   stream rather than continuing it. *)
let is_production = function
  | Thinking | Answer | Tool_call_start | Tool_call_arg_delta | Tool_call_complete -> true
  | Substrate | Heartbeat | Done -> false
;;

let count (kinds : Telemetry_event.streaming_kind_breakdown) = function
  | Thinking -> { kinds with thinking = kinds.thinking + 1 }
  | Answer -> { kinds with answer = kinds.answer + 1 }
  | Tool_call_start -> { kinds with tool_call_start = kinds.tool_call_start + 1 }
  | Tool_call_arg_delta -> { kinds with tool_call_arg_delta = kinds.tool_call_arg_delta + 1 }
  | Tool_call_complete -> { kinds with tool_call_complete = kinds.tool_call_complete + 1 }
  | Substrate -> { kinds with substrate = kinds.substrate + 1 }
  | Heartbeat -> { kinds with heartbeat = kinds.heartbeat + 1 }
  | Done -> { kinds with done_ = kinds.done_ + 1 }
;;

let has_output t =
  match t.position with
  | Before_first_output _ -> false
  | After_first_output _ -> true
;;

let show t ~at ~block_kind_at event =
  let first_token = Streaming.sse_event_is_first_token_signal event in
  (* An unavailable first-token time must stay unavailable even if a later
     token has a valid timestamp. *)
  if first_token && not (has_output t) then t.first_token_ms <- at;
  t.on_event event;
  match chunk_of_event ~block_kind_at event with
  | None -> ()
  | Some chunk ->
    if first_token || (has_output t && is_production chunk) then t.produced <- true;
    let production = production_of_chunk chunk in
    t.kinds <- count t.kinds chunk;
    t.position
    <- (if first_token || has_output t
        then After_first_output production
        else Before_first_output (Http_error.Producing production))
;;

let open_chunk t ~at =
  if t.chunks = 0 then t.first_chunk_ms <- at;
  match t.position with
  | Before_first_output _ ->
    t.position <- Before_first_output Http_error.Awaiting_first_delta
  | After_first_output _ -> ()
;;

let close_chunk t ~at =
  (if t.chunks = 0
   then
     t.on_telemetry
       (Telemetry_event.Streaming_first_chunk
          { provider = t.provider
          ; model = t.model
          ; ttfrc_ms = t.first_chunk_ms
          ; requested_at = t.requested_at
          })
   else (
     (* The raw pair is kept for diagnostics; only usable intervals enter the
        distribution. A missing endpoint never makes a gap across frames that
        were not adjacent. *)
     match at, t.last_chunk_ms with
     | Some now, Some last ->
       let inter_chunk_ms = now -. last in
       t.on_gap ~chunk_index:t.chunks ~inter_chunk_ms;
       Gaps.add t.gaps inter_chunk_ms
     | Some _, None | None, _ -> ()));
  t.last_chunk_ms <- at;
  t.chunks <- t.chunks + 1
;;

let frame t ~block_kind_at ~empty deliver =
  let at = Complete_common.latency_ms_float t.latency in
  if not empty then open_chunk t ~at;
  deliver (show t ~at ~block_kind_at);
  if not empty then close_chunk t ~at
;;

let take_output t =
  let produced = t.produced in
  t.produced <- false;
  if produced then Http_stream_reader.Output else Http_stream_reader.Prelude
;;

let budget_phase t =
  if has_output t
  then Http_stream_reader.After_first_output
  else Http_stream_reader.Before_first_output
;;

let first_chunk_ms t = t.first_chunk_ms

let waiting_label t =
  match t.position with
  | Before_first_output state -> Http_error.stream_idle_state_to_label state
  | After_first_output production -> Http_error.stream_production_to_label production
;;

let finish t terminal =
  if not t.finished
  then (
    t.finished <- true;
    let p50, p95, longest =
      match Gaps.summary_in_place Strict_coverage ~tail:P95 t.gaps with
      | Some gap -> Some gap.median, Some gap.tail, Some gap.maximum
      | None -> None, None, None
    in
    let prefill_ms =
      match t.first_chunk_ms, t.first_token_ms with
      | Some first, Some token when token > first -> Some first
      | None, _ | Some _, (None | Some _) -> None
    in
    t.on_telemetry
      (Telemetry_event.Streaming_summary
         { provider = t.provider
         ; model = t.model
         ; chunk_count = t.chunks
         ; kind_breakdown = t.kinds
         ; ttft_ms = t.first_token_ms
         ; prefill_ms
         ; total_ms = Complete_common.latency_ms_float t.latency
         ; inter_chunk_population =
             Some { measured = Gaps.seen t.gaps; retained = Gaps.retained t.gaps }
         ; inter_chunk_ms_p50 = p50
         ; inter_chunk_ms_p95 = p95
         ; inter_chunk_ms_max = longest
         ; terminal
         }))
;;

let timed_out t ~knob message =
  let phase, timeout_type =
    match t.position with
    | Before_first_output _ -> Http_error.First_token, Telemetry_event.Ttft_exceeded
    | After_first_output production ->
      Http_error.Stream_idle production, Telemetry_event.Stream_idle production
  in
  t.on_event (Types.Timeout message);
  t.on_telemetry
    (Telemetry_event.Timeout { provider = t.provider; model = t.model; timeout_type });
  finish
    t
    (Telemetry_event.Terminal_error
       (Printf.sprintf
          "%s_exceeded:%s"
          (Http_stream_reader.timeout_knob_to_param knob)
          (waiting_label t)));
  Http_error.TimeoutError { message; phase }
;;
