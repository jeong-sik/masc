(** Impure shell of the [analyze_image] keeper tool.

    Loads an image artifact (raw bytes) from {!Attachment_store} (with
    read-only fallback to legacy {!Multimodal.Vision_artifact_store}),
    base64-encodes it into a one-shot [text; image] message, sub-calls the
    configured vision reader (strictly pinned when [[runtime.media].vision_reader]
    is set; auto-discovered from configured vision-capable runtimes when omitted),
    and classifies the reply via {!Multimodal.Vision_analyze}. The image is read only inside this sub-call;
    it never enters the keeper's own
    conversation. Every failure path is a typed JSON error — never a silent empty
    success.

    Uses the shared {!Keeper_provider_subcall} boundary, so the tool owns no
    wall-clock cancellation layer.
    Artifact filesystem I/O is offloaded through {!Eio_guard.run_in_systhread}
    when the Eio runtime is active, so durable fsync/rename work does not block
    the shared Eio domain. *)

type complete_fn = Keeper_provider_subcall.complete_fn

val vision_default_max_tokens : unit -> int
(** Fallback output budget for the one-shot vision sub-call when the selected
    runtime has not configured [max_tokens]. Reads the
    [Env_config_keeper.KeeperVision.max_output_tokens] knob. *)

val max_image_bytes : unit -> int
(** Maximum raw artifact bytes accepted by the tool before base64 provider-message
    construction: [vision.max_image_bytes] in runtime.toml, whose default is in
    the runtime.toml this build carries. Oversized artifacts fail closed with
    [image_too_large]. *)

type readable_image = private
  { format : Image_format.t
        (** What the bytes themselves name; a type that a caller or a sender
            wrote beside them is never read. *)
  ; bytes : string  (** At most {!max_image_bytes} long. *)
  }
(** An image that a vision call, a Keeper's image store or an image block may
    hold. {!readable_image} is the only way to get one, so size and format are
    judged once. Pixel dimensions are
    {!Keeper_image_dimensions.image_dimensions}, kept apart so the chat store
    can measure an attachment without this tool's dependency cone. *)

type image_refusal =
  | Too_large of
      { bytes : int
      ; max_bytes : int
      }
  | Unknown_format  (** The bytes start with the signature of no {!Image_format.t}. *)

val readable_image : string -> (readable_image, image_refusal) result

val image_refusal_code : image_refusal -> string
(** The [error] code of the image tools: [image_too_large] or
    [invalid_media_type]. *)

val image_refusal_to_string : image_refusal -> string
(** The [detail] of the image tools, with the limit or the formats admitted. *)

val message_of_request
  :  prompt:string
  -> Multimodal.Vision_analyze.request
  -> Llm_provider.Types.message
(** One-shot user message with an already rendered prompt and image. The
    caller retains query text structurally beside managed guidance. Bytes are base64-encoded and
    an [Llm_provider.Types.Base64] source (the OpenAI/ollama serializer emits
    [data:<media_type>;base64,<data>]). *)

val provider_for_vision
  :  stated_thinking:bool option
  -> Llm_provider.Provider_config.t
  -> Llm_provider.Provider_config.t
(** A one-shot vision config that turns thinking on or off only when its step
    says so,
    [response_format = Off]; its prompt specifies the JSON object and the
    response parser validates it, [tool_choice = None], the selected provider
    config's exact temperature
    (including omission), and a fallback [max_tokens] only when the selected
    runtime has not configured one. The provider serializer applies that
    candidate's resolved output ceiling; failover never raises a declared
    request budget or copies another model's ceiling. *)

val vision_runtime_ids : now:float -> string list
(** Ordered image-capable runtime ids the handler may call at [now]:
    strictly pinned to [\[runtime.media\].vision_reader] when set, or
    auto-discovered from configured vision-capable runtimes when omitted,
    with shared quota and candidate
    rate-limit rest that states no time moved behind the rest in the same
    relative order. A runtime whose provider stated a time not to call it
    before (a quota reset, a usable Retry-After) is held and absent until that
    time ({!Runtime_candidate_standing.order_exact}). Fleet failed-attempt
    marks are not created by this ownerless call. The handler tries these candidates in order
    for timeout/provider failures and output-token truncation. Capacity and
    output-token failures advance immediately; transient failures retain the
    configured backoff. There is no tool-owned cumulative deadline. *)

val vision_keepers_dir : ?base_path:string -> unit -> string
(** The keepers directory the vision stores live under. Workspace-bound callers
    pass their explicit [base_path]; omission uses the process configuration
    for callers without a Workspace context. *)

val vision_store_dir : ?base_path:string -> keeper_name:string -> unit -> string
(** Per-keeper artifact store directory used by [analyze_image] and eager image
    eviction, under {!vision_keepers_dir}. *)

val load_artifact :
  dir:string -> Multimodal.Vision_artifact_store.handle ->
  (string, Multimodal.Vision_artifact_store.load_error) result
(** Load hash-verified bytes, including a rotated-frame lookup, with filesystem
    I/O offloaded from the Eio domain. Callers choose their Keeper's store. *)

val load_history_media :
  base_path:string -> max_bytes:int -> Agent_core_sha256.t ->
  (string option, Tool_blob_store.fetch_error) result
(** Read the raw bytes the Agent Core media store of [base_path]
    ({!Tool_blob_media_store.of_base_path}) holds under this SHA-256, with the
    digest checked and at most [max_bytes] read ({!Tool_blob_store.fetch_bounded}).
    [Ok None] when the store holds no such blob. The filesystem I/O is
    offloaded from the Eio domain like {!load_artifact}. *)

type stored =
  { handle : Multimodal.Vision_artifact_store.handle
  ; attachment : Attachment_store.meta
      (** The attachment the write kept the bytes as; a tool that stored them
          names it among the attachments it made. *)
  }

val store_frame
  :  ?base_path:string
  -> keeper_name:string
  -> string
  -> (stored, string) result
(** Store a transient lane/browser frame in {!Attachment_store}, as an
    [Ephemeral] attachment of this Keeper. *)

val store_kept
  :  ?base_path:string
  -> keeper_name:string
  -> string
  -> (stored, string) result
(** Store a conversation or successfully analyzed frame without retention
    pruning. A successful analysis promotes verified frame bytes here before
    returning, so its handle outlives the [Ephemeral] copy. *)

(** Candidate identity and requested model come from the call configuration.
    [response_model] is the provider-reported label, not an independently
    verified model identity. It may be empty when the response supplies no model
    label. None of these fields attest transcription accuracy. *)
type vision_reading =
  { text : string
  ; runtime_id : string
  ; requested_model : string
  ; response_model : string
  }

(** Typed outcome of {!run_vision}. SSOT shared by the tool handler (renders to
    JSON) and eager ingestion eviction ({!Keeper_vision_ingest}, renders to a
    placeholder). *)
type vision_outcome =
  | Vo_ok of vision_reading
  | Vo_invalid_request of string
  | Vo_no_runtime of string
  | Vo_runtimes_held of { until : float }
      (** No image runtime was called because the ones left wait for a time
          their provider stated; [until] is the earliest of those times. A
          runtime that was called and failed is reported by its own failure,
          not by this outcome: a held runtime gave no verdict to stand in
          for it. *)
  | Vo_timeout
  | Vo_invalid_structured_response of string
  | Vo_provider of { failure_class : Tool_result.tool_failure_class; detail : string }
  | Vo_official_failure of { runtime_id : string; failure : Fusion_official_client.failure }
  | Vo_empty
  | Vo_truncated

val outcome_of_response :
  runtime_id:string -> requested_model:string ->
  Agent_core.Types.api_response -> vision_outcome
(** Classify through the SDK's closed structured response outcome. A token
    cut is [Vo_truncated]; refusal is a terminal [Vo_provider] policy rejection
    and is never retried on another candidate. Other interrupted/truncated
    states are terminal runtime failures, distinct from invalid JSON. *)

val reader_for_walk
  :  ?base_path:string
  -> ?complete:complete_fn
  -> unit
  -> exclude_runtime_ids:string list
  -> sw:Eio.Switch.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> query:string
  -> image:readable_image
  -> vision_outcome
(** Create once per Keeper's sequential answer walk. Eligible, authorized API
    readers can reuse their own successful reading of the same prompt and
    pixels. Standalone tool calls and other walks share no readings. *)

val run_vision
  :  ?base_path:string
  -> ?complete:complete_fn
  -> ?tool_use_id:string
     (* #35456: parent invocation identity carried onto candidate provenance
        rows so each attempt joins the tool call that requested it. *)
  -> ?trace_id:string
  -> ?runtime_id:string
  -> ?exclude_runtime_ids:string list
  -> sw:Eio.Switch.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> query:string
  -> image:readable_image
  -> unit
  -> vision_outcome
(** A standalone vision sub-call (runtime resolution + Provider-boundary
    call + reply classification). It never shares {!reader_for_walk} results.

    Standalone vision candidates are derived automatically from configured
    vision-capable runtimes. A configured [runtime.media.vision_reader]
    selects only that runtime. Exact output lane slots do not implicitly join that fleet.
    Image-capable Codex and Claude clients use their native image and
    output-schema channels.
    [base_path] supplies their process working directory; it is unnecessary
    for API candidates. Typed client admission failures can advance to the
    next declared candidate; host stops and ambiguous accepted turns cannot.
    The client answer is validated using the same required nonempty [text]
    contract as the API answer.

    [exclude_runtime_ids] drops candidates the caller's own walk already spent
    this turn. Shared quota/rate standing moves a candidate that answered a hard
    rejection behind the live ones but keeps it in the list, so a delegation
    from a lane walk that just collected 402s would ask those accounts once
    more before the text fallback starts (#34829). Excluding every capable
    candidate answers [Vo_no_runtime] with a reason that says so, rather than
    the "none configured" one, which would be false.
    When [runtime_id] is supplied, only that configured image candidate is used;
    unavailable candidates are invalid requests, and no other runtime is tried.
    Omitting it preserves automatic candidate selection and failover.
    A runtime whose provider stated a time not to call it before is never
    called before that time, whichever way it is reached. When it is chosen by
    [runtime_id], or when it is all that is left after [exclude_runtime_ids],
    the answer is [Vo_runtimes_held]. When callable runtimes were called and
    all failed while another runtime is held, the answer is the last called
    runtime's failure, not the hold.
    Non-cancellation exceptions are converted to
    [Vo_provider]; provider success whose text is malformed structured output
    is [Vo_invalid_structured_response] — unless the stop reason is a MaxTokens
    cut. A [MaxTokens] response advances to the next candidate with the same
    image and query, including when a partial JSON object cannot be parsed.
    Each candidate is attempted at most once; exhausting output-limited
    candidates returns [Vo_truncated].
    Other invalid structured responses do not trigger this output-limit
    failover.
    A provider 4xx that is neither transient (408/409/429) nor capacity (413)
    is candidate-local and advances without backoff. So is a request the
    candidate's own validation refuses before any call ([AcceptRejected]); when
    every candidate refuses, the last refusal is the outcome. Before each candidate is
    called, the image is fitted to the request-body cap that candidate
    declares: sent as is, shrunk once, or skipped without a call when no edge
    at or above the floor would fit. A candidate without a cap gets the image
    as is.
    Eager ingestion can keep the turn alive with a typed unread placeholder. *)

val handle
  :  ?base_path:string
  -> ?complete:complete_fn
  -> ?tool_use_id:string
  -> ?trace_id:string
  -> ?sw:Eio.Switch.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> unit
  -> string

val handle_with_outcome
  :  ?base_path:string
  -> ?complete:complete_fn
  -> ?tool_use_id:string
  -> ?trace_id:string
  -> ?sw:Eio.Switch.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Tool entry. [args] = [{ "artifact": handle; "query": string;
    "runtime_id"?: string }]. The stored bytes go through {!readable_image}. Requires
    [sw], [net], and [clock]; missing Eio context is [Runtime_failure]. Returns a JSON
    string: [{"ok":true,"text":...}] or
    [{"ok":false,"error":code,"failure_class":class[,"detail":...]}] with code
    one of [invalid_args | invalid_artifact | artifact_not_found |
    eio_context_unavailable | artifact_load_failed | artifact_store_failed |
    image_too_large | invalid_media_type | invalid_request |
    no_capable_runtime | runtimes_held | timeout | provider_error |
    empty_extraction | truncated_extraction]. [runtimes_held] is
    [Dependency_unavailable] and its detail names the time to wait for. [complete] defaults to the live provider call (inject
    in tests). Malformed artifact handles are [Policy_rejection], absent artifacts
    are [Workflow_rejection], and read/integrity or promotion failures remain
    [Runtime_failure]. A successful frame analysis first stores the verified
    image as a kept one, so its returned handle outlives the [Ephemeral] copy.
    Never returns a raw empty success. *)

val vision_store_suffix : string
(** What a Keeper's vision store directory appends to the Keeper name. *)

module For_testing : sig
  val official_failure_can_advance : Fusion_official_client.failure -> bool
  val execution_of_vision_outcome :
    ?handle:Multimodal.Vision_artifact_store.handle ->
    vision_outcome ->
    Keeper_tool_execution.t
end
