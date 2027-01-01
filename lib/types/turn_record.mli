(** One record per keeper turn. A turn that returns writes it at the point
    that writes the execution receipt. A turn left by any exception before that
    point (an operator interrupt, a restart's stop, any other cancellation or
    failure) writes it too, before the exception leaves the turn, whether or
    not its receipt was written. That record keeps what
    the turn observed before the cut -- the request windows, the accepted start
    in [response_observed_model_input], a refusal -- so the next turn starts
    from that accepted start even after a restart. Its selected model, stop
    reason, usage, latency, context window, raw-trace reference, tool surface
    and input components are absent. How the turn ended is the turn log's record.

    Block *text* is never duplicated into the record; [digest] (sha256
    of the raw block text) joins against the existing prompt/receipt
    stores. Diffing two consecutive records by [(block, digest)] answers
    "which instruction blocks entered, left, or changed between turns".

    The assembly chain re-runs once per agent-core turn inside one keeper turn.
    When a request reached the wire boundary, [blocks] and
    [input_components] describe that same latest serialized request. If no
    request reached the boundary, [blocks] records the last assembly and
    [input_components] is [None]. *)

type prompt_block =
  { block : Prompt_block_id.t
  ; bytes : int
  ; digest : string (* sha256 hex of the raw block text *)
  }

type input_component_id =
  | Prompt_block of Prompt_block_id.t
  | Tool_schemas
  | Message_user
  | Message_system
  | Message_assistant_text
  | Message_thinking
  | Message_redacted_thinking
  | Message_tool_use
  | Message_tool_result
  | Message_image
  | Message_document
  | Message_audio

type input_component =
  { component : input_component_id
  ; bytes : int
  }

type sampling =
  { temperature : float option
  ; top_p : float option
  ; max_tokens : int option
  ; enable_thinking : bool option
  }

type usage =
  { input_tokens : int option
  ; output_tokens : int option
  ; cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
    (* The provider reports these alongside [input_tokens]
       (Agent_core.Types.api_usage) and this record used to drop them, so a reader
       could not tell whether a large [input_tokens] was mostly cache reads. That
       matters against [context_window] below: the fill percentage it denominates is
       read as request-window pressure, and cache-heavy turns and
       genuinely large prompts are different situations with the same numerator.
       [None] when the provider reported no cache usage. *)
  ; scope : Runtime_usage_scope.t
  ; input_provenance : Turn_input_provenance.t option
      (** What [input_tokens] counted when the runtime knew: a dispatched
          request, or an estimate of the whole context after a compaction
          ({!Turn_input_provenance.Context_estimate} -- no request exists at
          that size). [None] for a total, an unreported input, or a record
          predating provenance. *)
  }

val usable_counts : usage -> usage
(** Ignore negative token counts independently. A negative cache component
    invalidates the split, so it cannot become an apparent read-only hit.
    The source and scope are never inferred from the remaining counts. *)

val usage_unavailable : usage
(** Nothing was reported. *)

val usage_of_reported_counts
  :  scope:Runtime_usage_scope.t
  -> usage:Llm_provider.Types.api_usage option
  -> telemetry:Llm_provider.Types.inference_telemetry option
  -> usage
(** A decoder's independent counts take precedence over a complete typed
    fallback. A rejected cache partition withholds both cache counters
    independently of the input and output. Only a reported per-request input establishes a measured
    request. Turn totals, session counters and unknown scopes do not. *)

type request_wire_observation =
  { runtime_profile : string
  ; body_bytes : int
  }

type model_input_measurement =
  | Wire_shape
      (** Agent Core composed the request from the keeper's checkpoint
          history: the atoms are positions in that history, and the wire's
          reasoning projection ran over the carried range before the body was
          serialized. *)
  | Durable_shape
      (** An official client assembled the request itself from the list masc
          handed over, so the atoms are positions in that list, not in the
          checkpoint history; a resumed client session already holds the
          earlier turns. *)

type model_input_window =
  { transmitted_atoms : int
  ; measurement : model_input_measurement
  ; model_input_front : Model_input_front.Stored.t
        (** Where the carried range starts, named by the message number of the
            message that opens it. Missing observation remains [None] on the
            outer window. *)
  }
(** How much of the keeper's own history the dispatched request carried, in
    atoms — one organic user message, or one assistant message together with
    the tool messages answering it — and where that range starts. For an
    Agent Core request the history is the keeper's checkpoint history,
    whatever reasoning the wire's dialect replays or deletes; an official
    client hands over a list of its own, and the start is a message of that
    list.

    The start is a message number, not an atom index: an atom index counts
    from the first atom of whatever history the reader holds, and a reader
    that holds only the tail of the checkpoint counts differently from one
    that holds all of it. A message number counts the messages before the
    named one, and a tail that holds that message names it the same way.

    Reported beside {!request_wire_observation}, never in place of it: that one
    counts the bytes the provider admitted, this one counts how much
    conversation the turn reached back over. The two do not decompose into each
    other — the admitted bytes also carry pinned context, the synthetic
    preamble, and anything the per-turn assembler appends after the window
    stage has run, none of which these atoms cover.
    [input_components] answers a third question: which block kinds the bytes
    went to. Pinned messages are not atoms and are not counted.

    The three fields are written as the keys [transmitted_atoms],
    [model_input_measurement] and [model_input_front], all present or all
    null. A record with any other window key does not decode. *)

type model_input_refusal =
  | Model_error_not_retryable
      (** The host ended the turn with a model error it judged would not
          succeed on the same input, with no quota detail. *)

type refused_model_input =
  { runtime_profile : string
  ; window : model_input_window
  ; refusal : model_input_refusal
  }
(** The request range a runtime's typed refusal answered: the seed of a new
    client session, which the runtime named and the provider did not accept
    (RFC-librarian-lifecycle §4.10). The next new session on the same runtime
    opens strictly after this range's start. A refused request on a resumed
    session carried no seed and leaves [None]. *)

type response_observed_model_input =
  { runtime_profile : string
  ; window : model_input_window
  }
(** The exact request range for which a typed provider response reached the
    [AfterTurn] boundary. This is separate from [model_input_window], which is
    the latest range attempted and may belong to a later request that never
    received a response. The runtime and window travel together so failover
    cannot certify one candidate's range with another candidate's response. *)

type turn_kind =
  | Autonomous
  | Direct

type raw_trace_run_ref =
  { worker_run_id : string
  ; path : string
  ; start_seq : int
  ; end_seq : int
  ; agent_name : string
    (* AGENT_CORE runtime identity for the dispatched run. This is intentionally a
       different namespace from [t.agent_name], which is the Keeper identity;
       the autonomous-turn reader validates it against the selected raw rows. *)
  ; session_id : string
    (* Matches [t.trace_id] and the selected raw rows. *)
  }

type t =
  { execution_ids : Ids.Execution_id.t list (* tool calls in this turn *)
  ; keeper : string
  ; agent_name : string
  ; turn_kind : turn_kind
  ; trace_id : string
  ; absolute_turn : int
  ; turn_ref : Ids.Turn_ref.t
    (* Required "<trace_id>#<absolute_turn>" join key for
       chat/board. The decoder rejects a key that does not exactly match the
       row's [trace_id] and [absolute_turn]. *)
  ; prompt_link : Prompt_capture_link.t
    (** Which prompt preparation the attempt used. Never reconstructed
        from the clock or the contents of [blocks]. *)
  ; blocks : prompt_block list (* assembly order *)
  ; input_components : input_component list option
    (* Exact UTF-8/JSON payload bytes attributed to the concrete prompt blocks,
       tool schemas, and content blocks that formed the dispatched input.
       This excludes provider envelope metadata and is therefore shown beside,
       never substituted for, [request_wire_observation]. [None] means exact
       attribution was unavailable; an observed empty input is [Some []]. *)
  ; runtime_profile : string
  ; selected_model : string option
    (* Exact model selected by the successful runtime
       attempt, sourced from that attempt's [Runtime_observation]. This is
       durable operator evidence, not an aggregate telemetry label. [None]
       when the turn completed without selected-model evidence; the inspector
       renders absence rather than a fabricated name. *)
  ; finish_reason : string option
    (* Keeper turn stop reason, serialized via the
       receipt SSOT [Keeper_execution_receipt.stop_reason_to_string].
       [None] when the turn errored before a stop reason was recorded or
       was cut by an exception;
       an unknown reason is never collapsed to a fake "stop". *)
  ; tool_surface_ref : string option
    (* The tool surface this turn sent, as the canonical Tool_output marker
       for its content-addressed blob. [input_components] answers how many
       bytes the schemas cost; this answers which tools they were, which the
       byte total alone can never recover.

       A marker rather than the list itself: the surface is nearly the same
       from turn to turn -- 9,181 requests carried 69 distinct surfaces over
       one measured day -- so inlining it would grow a 1,640-byte record by
       2,925 bytes to repeat what the blob already holds once. The blob store
       already sees this reference: turn-records sit under the [keepers] root
       the maintenance scan walks, and the scan recognises a canonical marker
       wherever it appears.

       [None] when the turn recorded no surface or was cut by an
       exception. *)
  ; context_window : int option
    (* keeper-resolved effective context budget (tokens) for
       this turn, the denominator the dashboard ctx-fill% uses. [None] on
       the error path; the inspector renders absence rather
       than the fabricated 200K. This is the keeper conversation ceiling
       ([max_context]), not the provider's per-request num-ctx cap (an
       Ollama-only transport detail). *)
  ; provider_context_window : int option
    (** The model window the official client reported, positive when
        present (decode rejects zero). This never replaces
        [context_window], the MASC shaping ceiling used for ctx-fill. The
        occupancy it bounds is the per-request [usage]: input plus output,
        which is what the client itself counts against that window. There is
        no separate occupancy field, and never a conversation-cumulative
        one. *)
  ; price_input_per_million : float option
    (* USD per 1M input tokens declared on the runtime
       binding in runtime.toml. [None] when the operator left it unset;
       the inspector renders cost absence rather than a fabricated Claude
       $3/$15 default. *)
  ; price_output_per_million : float option
    (* USD per 1M output tokens, same source/absence rule as
       [price_input_per_million]. *)
  ; request_latency_ms : int option
    (* Wall-clock duration of the provider call in
       milliseconds, sourced from AGENT_CORE
       [inference_telemetry.request_latency_ms] (the AGENT_CORE transport layer
       synthesizes it for every provider — [complete_common.patch_telemetry]
       non-streaming, [complete_stream] streaming — so it is populated
       whenever a response is produced). [None] on the error path; the
       inspector renders absence rather than a fabricated duration
       for the response-generation phase. Phase-level splits
       (prefill/decode) are deliberately deferred: only the provider's
       native timing objects carry prefill/predicted durations and most
       keepers' runtimes do not report them, so emitting them would show
       mostly-empty columns rather than measured signal. [ttfrc_ms] is the
       one phase-level signal every streaming provider reports, so it is
       lifted to its own field below. *)
  ; ttfrc_ms : float option
    (* Time-to-first-response-chunk in milliseconds
       (wall-clock), sourced from AGENT_CORE [inference_telemetry.ttfrc_ms]. Unlike
       [request_latency_ms] (end-to-end), this measures only the wait for
       the first response chunk, isolating time-to-first-token on the
       streaming path. The AGENT_CORE streaming transport ([complete_stream]) fills
       it for every provider as soon as the first SSE chunk arrives, so it
       is populated across the (streaming) keeper fleet; non-streaming turns
       and the error path leave it [None]. The decode (post-first-chunk)
       duration is intentionally NOT derived as
       request_latency_ms - ttfrc_ms: that would fabricate a number
       indistinguishable from a measurement, so decode stays
       not_recorded until a provider reports it natively. *)
  ; request_wire_observation : request_wire_observation option
  ; model_input_window : model_input_window option
    (* Last model-input window observed during this turn. A later candidate
       that reports no window leaves that observation intact. [None] means no
       window was observed, including a projection with no history atom to
       name its front. It is not a zero-length history. *)
  ; response_observed_model_input : response_observed_model_input option
    (* [None] means no request range was joined to a typed provider response.
       The JSON key is required and nullable; older rows without the fact do
       not decode and therefore cannot promote an attempted range after a
       restart. *)
  ; refused_model_input : refused_model_input option
    (* [None] means no typed refusal answered a seeded request in this turn.
       The JSON key is required and nullable. *)
  ; raw_trace_run_ref : raw_trace_run_ref option
    (* Exact AGENT_CORE run selected by this turn's completed provider dispatch.
       [None] is an explicit observation that the raw-trace sink degraded,
       the turn ended before a run reference existed, or the turn was cut by
       an exception: the cut run never finished, and a strict read of a
       reference to an unfinished run would fail. *)
    (* Runtime id and exact serialized body size for the latest request AGENT_CORE
       serialized, arriving through AGENT_CORE's pre-dispatch observer. This
       is not derived from prompt blocks or provider token usage. [None] means
       this turn ended before AGENT_CORE exposed the measurement; both JSON
       fields are then required explicit nulls. *)
  ; request_observations : Request_observation.t list
    (** Per-runtime-attempt journal observations, including explicit lack of
        a scope or a read failure. An empty list means none was observed. *)
  ; sampling : sampling
  ; usage : usage
  ; turn_output_tokens : int option
      (** Output the whole client turn produced, from a turn-scope total
          (Claude Code's result frame), kept apart from [usage] because
          [usage] there describes the newest request. [None] when the
          runtime reports no turn total apart from [usage]. Key
          [turn_output_tokens], omitted when [None]. *)
  ; causal_origin : Causal_origin.t option
      (** Closed causal trigger that opened this turn, persisted on normal,
          failed, and exception-cut records alike. [None] on legacy rows
          predating causal-origin capture or callers without origin evidence.
          Key [causal_origin], omitted when [None]. *)
  ; ts : float
  }

type tool_surface_entry =
  { name : string
  ; schema_bytes : int
  }
(** One tool as it went out on a request. [schema_bytes] is that schema
    serialized alone, so entries do not sum to the request's Tool_schemas
    byte count — the wire form carries array framing the parts do not. *)

val tool_surface_to_json : tool_surface_entry list -> Yojson.Safe.t
(** The exact payload the blob behind {!t.tool_surface_ref} holds.

    Declared here, beside the field that points at it, because the writer
    (the keeper turn) and the reader (the context inspector) sit in different
    binaries and would otherwise each spell this shape by hand. Two hand-built
    spellings of one payload is how a reader starts reporting an empty surface
    for a request that carried 147 tools. *)

val prompt_block_to_json : prompt_block -> Yojson.Safe.t
val input_component_id_to_string : input_component_id -> string
val turn_kind_to_string : turn_kind -> string

val to_json : t -> Yojson.Safe.t
(** The durable record, including a receipt or an explicit absence. *)

val to_client_json : include_prompt_link:bool -> t -> Yojson.Safe.t
(** Clients with a closed field set opt in to [prompt_capture_id]. *)

val of_json : Yojson.Safe.t -> (t, string) result
(** Structural errors reject a row. Legacy negative token metrics are
    unavailable as described by {!usable_counts}. The rest of the turn is
    still needed for history and raw trace retention.
    [turn_ref] and provider-input observation fields are required. Unknown or
    duplicate fields, prompt blocks, or input-component ids, negative byte
    counts, partial request-runtime/request-bytes pairs, and a [turn_ref]
    inconsistent with the row identity are rejected. *)

(** Result of diffing two consecutive records by [(block, digest)]. *)
type block_diff =
  { added : prompt_block list (* in [next] only *)
  ; removed : prompt_block list (* in [prev] only *)
  ; changed : (prompt_block * prompt_block) list (* (prev, next), digest differs *)
  }

val diff_blocks : prev:t -> next:t -> block_diff
(** Blocks are keyed by [block] id. Current rows have unique ids;
    malformed duplicates are rejected by [of_json]. *)

val entries_with_diffs : t list -> (t * block_diff option) list
(** Pair each record (oldest-first) with its diff against the previous
    record of the same trace; [None] at trace boundaries, where the
    whole assembly legitimately changes and a diff would be noise. *)
