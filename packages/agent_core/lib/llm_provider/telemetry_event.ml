(** Per-turn telemetry signals emitted by the AGENT_CORE inference layer.

    Closed variant — every constructor has a defined consumer
    in the telemetry feedback loop. No catch-all matching.

    @since 0.43.0 *)

type timeout_type =
  | No_response
  | Ttft_exceeded
  | Non_streaming_body
  | Stream_body
  | Stream_idle of Http_client.stream_production
  | Provider_step
  | Unknown_timeout
[@@deriving yojson, show]

(* Per-request storage limit for inter-chunk percentiles. *)
let stream_gap_capacity = 4096

(* Agent Core contract §4.1 — typed kind breakdown for [Streaming_summary].
   Counts of SSE-level deltas observed during a stream lifecycle, used
   by downstream operators to triage what a stream actually did without
   having to re-aggregate raw chunks. [done_] uses a trailing underscore
   because [done] is reserved (for loop syntax). *)
type streaming_kind_breakdown =
  { thinking : int
  ; answer : int
  ; tool_call_start : int
  ; tool_call_arg_delta : int
  ; tool_call_complete : int
  ; substrate : int
  ; heartbeat : int
  ; done_ : int
  }
[@@deriving yojson, show]

(* Agent Core contract §4.4 — terminal classification for [Streaming_summary].
   Nominal variant rather than polymorphic — yojson serialisation is
   stable across compiler versions and ppx changes. *)
type streaming_terminal =
  | Terminal_done
  | Terminal_cancelled
  | Terminal_error of string
[@@deriving yojson, show]

type gap_population =
  { measured : int
  ; retained : int
  }
[@@deriving yojson, show]

type t =
  | Streaming_first_chunk of
      { provider : string
      ; model : string
      ; ttfrc_ms : float option
      ; requested_at : float
      }
  | Streaming_summary of
      { provider : string
      ; model : string
      ; chunk_count : int
      ; kind_breakdown : streaming_kind_breakdown
      ; ttft_ms : float option
      ; prefill_ms : float option
      ; total_ms : float option
      ; inter_chunk_population : gap_population option [@default None]
      ; inter_chunk_ms_p50 : float option
      ; inter_chunk_ms_p95 : float option
      ; inter_chunk_ms_max : float option
      ; terminal : streaming_terminal
      }
  | Thinking_complete of
      { provider : string
      ; model : string
      ; thinking_duration_ms : float
      }
  | Timeout of
      { provider : string
      ; model : string
      ; timeout_type : timeout_type
      }
  | Prefill_complete of
      { provider : string
      ; model : string
      ; prompt_eval_tokens : int
      ; prompt_eval_ms : float
      ; cache_hit : bool option
      }
  | Wire_observer_failure of Wire_observer.failure
[@@deriving yojson, show]

(* The writer's sample limit can change between versions. Check the
   population against its own dispatches and observations on replay. *)
let of_yojson json =
  match of_yojson json with
  | Ok (Streaming_summary
          { chunk_count; inter_chunk_population = Some { measured; retained }
          ; inter_chunk_ms_p50; inter_chunk_ms_p95; inter_chunk_ms_max; _ }) as decoded ->
    let valid_gaps =
      match inter_chunk_ms_p50, inter_chunk_ms_p95, inter_chunk_ms_max with
      | None, None, None -> measured = 0 && retained = 0
      | Some p50, Some p95, Some peak ->
        retained > 0 && Measured_samples.valid p50 && p50 <= p95 && p95 <= peak
        && Float.is_finite peak
        && (let last = retained - 1 in
            let middle = Tool_rank_laws.strict_coverage P50 last
            and tail = Tool_rank_laws.strict_coverage P95 last in
            (middle <> tail || p50 = p95)
            && (measured > retained || tail <> last || p95 = peak))
      | _ -> false
    in
    if valid_gaps && retained <= measured && chunk_count >= 0 &&
       measured <= max 0 (chunk_count - 1)
    then decoded
    else Error "Streaming_summary: inconsistent inter-chunk observations"
  | (Error _
    | Ok (Streaming_summary { inter_chunk_population = None; _ }
         | Streaming_first_chunk _ | Thinking_complete _ | Timeout _
         | Prefill_complete _ | Wire_observer_failure _)) as decoded -> decoded
;;
