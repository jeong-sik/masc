(** Metrics hooks for LLM completion observability. *)

type error_reason =
  | Rate_limit
  | Timeout
  | Unknown

let error_reason_to_string = function
  | Rate_limit -> "rate_limit"
  | Timeout -> "timeout"
  | Unknown -> "unknown"
;;

module Duration = struct
  type t = Measured_samples.measurement
  type error = Measured_samples.error = Negative | Not_finite

  let of_ms = Measured_samples.classify
  let seconds (ms : t) = (ms :> float) /. 1000.
  let error_label = function Negative -> "negative" | Not_finite -> "not_finite"
end

type streaming_chunk_observer =
  provider:string -> model_id:string -> chunk_index:int -> inter_chunk_ms:float -> unit

type token_usage =
  { provider : string
  ; model_id : string
  ; response_model : string option
  ; request_stream : bool option
  ; input_tokens : int option
  ; output_tokens : int option
  }

type t =
  { on_cache_hit : model_id:string -> unit
  ; on_cache_miss : model_id:string -> unit
  ; on_request_start : provider:string -> model_id:string -> unit
  ; on_request_end : provider:string -> model_id:string -> latency_ms:int option -> unit
  ; on_error :
      provider:string -> model_id:string -> message:string -> reason:error_reason -> unit
  ; on_http_status : provider:string -> model_id:string -> status:int -> unit
  ; on_capability_drop : model_id:string -> field:string -> unit
    (** Fired when a request parameter is silently dropped because the
      model's capability record reports it as unsupported.
      Consumers can use this to increment a Prometheus counter or emit
      a structured log event for alerting on misconfigured agents.

      @since 0.184.0 *)
  ; on_retry : provider:string -> model_id:string -> attempt:int -> unit
    (** Fired when a request is retried due to a retryable error.
      @since 0.185.0 *)
  ; on_token_usage : token_usage -> unit
    (** Fired when a response carries usage tokens.
      @since 0.185.0 *)
  ; on_tool_calls : provider:string -> model_id:string -> count:int -> unit
  ; on_streaming_first_chunk :
      provider:string -> model_id:string -> ttfrc_ms:float -> unit
  ; on_streaming_chunk : streaming_chunk_observer
  }

let[@inline] deliver f =
  try f () with
  | exn ->
    Reserved_exn.reraise_if_reserved exn;
    Diag.warn "metrics" "metric callback failed (%s)" (Printexc.exn_slot_name exn)
;;

let report_token_usage
      ?response_model
      ?request_stream
      metrics
      ~provider
      ~model_id
      ~input_tokens
      ~output_tokens
  =
  deliver (fun () ->
    metrics.on_token_usage
      { provider; model_id; response_model; request_stream; input_tokens; output_tokens })
;;

let noop =
  { on_cache_hit = (fun ~model_id:_ -> ())
  ; on_cache_miss = (fun ~model_id:_ -> ())
  ; on_request_start = (fun ~provider:_ ~model_id:_ -> ())
  ; on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> ())
  ; on_error = (fun ~provider:_ ~model_id:_ ~message:_ ~reason:_ -> ())
  ; on_http_status = (fun ~provider:_ ~model_id:_ ~status:_ -> ())
  ; on_capability_drop = (fun ~model_id:_ ~field:_ -> ())
  ; on_retry = (fun ~provider:_ ~model_id:_ ~attempt:_ -> ())
  ; on_token_usage = ignore
  ; on_tool_calls = (fun ~provider:_ ~model_id:_ ~count:_ -> ())
  ; on_streaming_first_chunk = (fun ~provider:_ ~model_id:_ ~ttfrc_ms:_ -> ())
  ; on_streaming_chunk =
      (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms:_ -> ())
  }
;;

(* ── Global registry ────────────────────────────────── *)

(** Process-wide metrics sink used when a caller does not pass [~metrics]
    explicitly.  Initialised to [noop].  Consumers can install their
    own instance once at startup via [set_global].

    Access is guarded by an atomic so reads from a fiber holding the
    cached reference race-cleanly with a concurrent [set_global]; the
    reference itself is immutable once published. *)
let _global : t Atomic.t = Atomic.make noop

let set_global (m : t) : unit = Atomic.set _global m
let get_global () : t = Atomic.get _global
