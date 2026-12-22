(** Typed telemetry events for the AGENT_CORE inference layer. *)

type timeout_type =
  | No_response
  | Ttft_exceeded
  | Non_streaming_body
  | Stream_body
  | Stream_idle of Http_client.stream_production
  | Provider_step
  | Unknown_timeout
[@@deriving yojson, show]

val stream_gap_capacity : int
(** Maximum number of measured inter-chunk gaps retained by a stream.
    The maximum gap is exact even when percentiles use a sample. *)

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
        (** Agent Core contract: milliseconds from request submission to the
            first parsed chunk that carried a non-empty user-visible
            delta (text, reasoning, or tool-call). Distinct from
            [ttfrc_ms] on [Streaming_first_chunk] which fires on the
            first chunk regardless of payload. [None] when the
            completion never delivered a non-empty delta or elapsed
            latency was unavailable. *)
      ; prefill_ms : float option
        (** Agent Core contract: milliseconds from request submission to the
            first SSE event of any kind. [Some] when the provider
            exposes a separable prefill marker
            (e.g. Anthropic [MessageStart] arrives before the first
            [ContentBlockDelta]); [None] for providers that do not
            (e.g. OpenAI-compat first chunk is a content delta). *)
      ; total_ms : float option
        (** Monotonic elapsed milliseconds for the full stream. [None]
            when the monotonic latency counter was unavailable. *)
      ; inter_chunk_population : gap_population option [@default None]
        (** [None] for older summaries. [measured] counts valid adjacent
            intervals. When [retained] is smaller the two percentiles are
            sample estimates. The maximum still spans all measured gaps. *)
      ; inter_chunk_ms_p50 : float option
        (** Upper median of measured gaps. Above {!stream_gap_capacity},
            both percentiles use the same uniform sample. *)
      ; inter_chunk_ms_p95 : float option
        (** First observation strictly above the 95% cumulative fraction. *)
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
          (** [Some false] requires a measured zero. *)
      }
  | Wire_observer_failure of Wire_observer.failure
[@@deriving yojson, show]
