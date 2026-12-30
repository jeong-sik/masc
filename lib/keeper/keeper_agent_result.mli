(** Keeper Agent.run result surface helpers. *)

type tool_call_detail =
  { tool_name : string
  ; provider : string
  ; execution_outcome : Tool_result.tool_call_outcome
      (** Typed [Tool_result.Ok]/[Error] truth captured at the AGENT_CORE hook boundary.
          Durable tool-call audit uses [Keeper_tool_call_log].

          [tool_call_detail_to_json] renders this into the receipt's ["outcome"]
          string via [Tool_result.string_of_tool_call_outcome]. That string used
          to be a second field derived from the same success bool, and it was
          the one every reader consulted. *)
  ; command_result : Keeper_command_result.t option
      (** Only a command fact observed at the handler. [execution_outcome]
          remains the outcome of the call, independent of any child process. *)
  ; typed_outcome : Keeper_tool_outcome.t option
  ; latency_ms : float
  ; task_id : string option
  ; route_evidence : Yojson.Safe.t option
  ; input_fingerprint : Agent_core_sha256.t option
  ; output_fingerprint : Agent_core_sha256.t option
  }

type operator_disposition =
  { disposition : Keeper_execution_receipt.operator_disposition_kind
  ; reason : Keeper_execution_receipt.operator_disposition_reason
  }

(** Prompt tokens a local runtime (llama-server, Ollama) reports in its wire
   timings: [cache_n] reused from the KV cache, [prompt_n] freshly
   prefilled. Summed over the turn's provider responses that reported both;
   [None] when none did. Cloud providers report cache use as usage instead. *)
type wire_prompt_tokens =
  { cache_n : int
  ; prompt_n : int
  }

(** Result of a single Agent.run() keeper turn. *)
type run_result =
  { response_text : string
  ; turn_outcome : Keeper_turn_outcome.t
  ; terminal_effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
  ; model_used : string
  ; runtime_id : string
  ; max_context : int
  ; prompt_metrics : Keeper_agent_prompt_metrics.prompt_metrics
  ; ctx_composition : Keeper_agent_prompt_metrics.ctx_composition_metrics
  ; runtime_observation : Runtime_observation.runtime_observation option
  ; turn_count : int
  ; final_agent_core_turn_ordinal : int option
    (** [None] for a typed input pause before the first AfterTurn hook. This
        does not fabricate a provider turn ordinal for that control exit. *)
  ; usage : Agent_core.Types.api_usage
  ; usage_reported : bool
      (** Both token counters were reported for the terminal response.
          Independent of the amount settled from streaming observations. *)
  ; usage_scope : Runtime_usage_scope.t
  ; tool_calls : tool_call_detail list
  ; completion_contract_result : Keeper_execution_receipt.completion_contract_result
  ; operator_disposition : operator_disposition option
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; history : Keeper_turn_history.t option
      (** The Agent Core checkpoint the closing save stored, as the turn's
          history: a tail turn's holds only the messages from its base on,
          with the closing save's written proof its reference is made from. *)
  ; cooperative_boundary : Agent_core.Agent.Advanced.tool_boundary option
      (** Exact SDK yield witness retained through finalization. This can be
          present when [history] is absent (for example a stale save no-op);
          it does not claim that finalization published checkpoint bytes. *)
  ; trace_ref : Agent_core.Raw_trace.run_ref option
  ; run_validation : Agent_core.Raw_trace.run_validation option
  ; stop_reason : Runtime_agent.stop_reason
  ; inference_telemetry : Agent_core.Types.inference_telemetry option
  ; wire_prompt_tokens : wire_prompt_tokens option
  ; tool_surface : Keeper_agent_tool_surface.tool_surface_metrics
  }

val recorded_usage : run_result -> Turn_record.usage * int option
(** The newest request or context observation and, separately, a reported
    turn output if the runtime supplied one alongside it. When no context
    observation exists, retain the response counts under their own scope.
    A missing request output stays unknown. *)

(** What a turn settled: its result, and the two degraded-retry lanes that
    describe it.

    The lanes sit beside the result rather than inside it so an errored turn
    carries them too. That is not symmetry for its own sake — after #37375 gave
    the receipt two typed lanes, the failure path was where the old reading
    ("a lane is pending, so a retry ran") still lived, because a verdict on a
    success value never reaches a turn that failed.

    Both are decided once, in [Keeper_agent_run_receipt.finalize], beside the
    runtime observation that says whether a provider answered. A caller reports
    them; it does not compute them. *)
type turn_settlement =
  { result : (run_result, Agent_core.Error.t) result
  ; reply_capture : Keeper_reply_capture.t option
        (** The finalized visible reply's archive status, before any chat row is written. *)
  ; degraded_retry_applied : Keeper_error_classify.degraded_retry option
        (** The lane an earlier turn deferred to, when this turn ran it. *)
  ; degraded_retry_deferred : Keeper_error_classify.degraded_retry option
        (** The lane this turn leaves for a later one. *)
  ; spend : Keeper_turn_spend.attempt list
        (** What each dispatched attempt reported about its spend, on either
            outcome: a failed turn and a lost attempt spent too. *)
  ; settled_start : Keeper_unsettled_spend.settled_start option
        (** Present when the turn started with nothing of its Keeper left to
            settle in the ledger. The commit of [spend] hands it to
            {!Keeper_unsettled_spend.record_committed} once every resolved
            row is in the file. *)
  }

(** The settlement of a turn that ended before
    [Keeper_agent_run_receipt.finalize] ran: it wrote no receipt, so it took up
    no deferred lane and left none behind. Both lanes empty here means nothing
    happened, not that the answer is unknown — the distinction the receipt's own
    [unreadable] marker draws on the other side. *)
val not_dispatched : Agent_core.Error.t -> turn_settlement

val tool_call_detail_to_json : tool_call_detail -> Yojson.Safe.t
(** Serialize a tool call detail to JSON. Reached via the
    [include Keeper_agent_result] chain in [Keeper_agent_run], where
    the public surface is exposed under [Keeper_agent_run.mli]. *)

val tool_names_of_calls : tool_call_detail list -> string list
val tool_names : run_result -> string list
val tool_call_count : run_result -> int
