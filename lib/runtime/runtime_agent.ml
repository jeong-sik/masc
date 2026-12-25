(** Runtime_agent — Config, build, and run for AGENT_CORE agent execution.

    Contains the [config] type and the [build] and [run] functions.
    All model-selection and runtime logic lives in
    {!Runtime_observation} and {!Keeper_turn_driver}.

    This module is the MASC execution boundary for Agent Core. *)

(* The runner reads a caught exception exactly as the HTTP client does. An
   exception the client does not treat as transport, or a Unix/Eio error it
   cannot name ([Unknown]; both also carry file-system errors), is [None]:
   not known to be a transport failure. *)
let transport_error_kind_of_exception exn =
  match Llm_provider.Http_error.classify_network_exn exn with
  | Some (Llm_provider.Http_error.NetworkError { kind; _ }) ->
    Llm_provider.Http_error.known_network_error_kind kind
  | Some (Llm_provider.Http_error.TimeoutError _) ->
    Some Llm_provider.Http_error.Timeout
  | Some
      ( Llm_provider.Http_error.HttpError _
      | Llm_provider.Http_error.Connect_failed _
      | Llm_provider.Http_error.AcceptRejected _
      | Llm_provider.Http_error.ProviderTerminal _
      | Llm_provider.Http_error.ProviderFailure _ )
  | None -> None
;;

(* ================================================================ *)
(* Configuration                                                     *)
(* ================================================================ *)

type stop_reason =
  Runtime_agent_context.stop_reason =
  | Completed of { provider_turn_ordinal : int }
  | Yielded_to_durable_stimulus of { turns_used : int; provider_turn_ordinal : int }
  | Rolled_over of
      { turns_used : int
      ; provider_turn_ordinal : int
      ; peak_tokens : int
      ; input_limit : int
      }
  | InputRequired of {
      turns_used : int;
      request : Agent_core.Error.input_required;
    }

let final_provider_turn_ordinal = function
  | Completed { provider_turn_ordinal }
  | Yielded_to_durable_stimulus { provider_turn_ordinal; _ }
  | Rolled_over { provider_turn_ordinal; _ } ->
    Some provider_turn_ordinal
  | InputRequired _ -> None
;;

type cooperative_yield_reason =
  | Durable_stimulus_waiting
  | Terminal_tool_completed
  | Input_limit_passed of { peak_tokens : int; input_limit : int }

type cooperative_yield_decision =
  | Continue
  | Yield of cooperative_yield_reason

type cooperative_yield_probe =
  Agent_core.Agent.Advanced.tool_boundary ->
  (cooperative_yield_decision, Agent_core.Error.t) result

type config =
  Runtime_agent_context.config = {
  name : string;
  provider_cfg : Llm_provider.Provider_config.t;
  model_id : string;
  system_prompt : string;
  tools : Agent_core.Tool.t list;
  deferred_tools : Agent_core.Tool.t list;
  stream_idle_timeout_s : float option;
  first_event_timeout_s : float option;
  body_timeout_s : float option;
  call_timeout_s : float option;
  admission_timeout_s : float option;
  permit_wait : Llm_provider.Provider_admission.permit_wait Atomic.t option;
  max_tokens : int option;
  temperature : float option;
  hooks : Agent_core.Hooks.hooks option;
  tool_approval : Agent_core.Hooks.tool_approval_callback option;
  event_bus : Agent_core.Event_bus.t option;
  session_id : string option;
  description : string option;
  runtime_id : string option;
  input_runtime : Runtime_instance.t option;
  execution_actor : string option;
  initial_messages : Agent_core.Types.message list;
  media_store : Agent_core.History.media_store;
  model_input_projection : Agent_core.Agent.model_input_projection option;
  serialization_executor : Agent_core.Agent.serialization_executor option;
  pre_dispatch_serialization_observer :
    Agent_core.Agent.pre_dispatch_serialization_observer option;
  raw_trace : Agent_core.Raw_trace.t option;
  trace_link : (string * string) option;
  enable_thinking : bool option;
  preserve_thinking : bool option;
  checkpoint_sidecar : Yojson.Safe.t option;
  cache_system_prompt : bool;
  yield_on_tool : bool;
  context_injector : Agent_core.Hooks.context_injector option;
  context : Agent_core.Context.t option;
  top_p : float option;
  top_k : int option;
  min_p : float option;
  on_run_complete : (bool -> unit) option;
  checkpoint_sink : Agent_core.Agent.checkpoint_sink option;
  execution_store : Agent_core.Agent.execution_store option;
}

let default_config = Runtime_agent_context.default_config

type run_result = {
  response : Agent_core.Types.api_response;
  checkpoint : Agent_core.Checkpoint.t option;
  cooperative_boundary : Agent_core.Agent.Advanced.tool_boundary option;
  session_id : string;
  session_resumed : bool option;
  turns : int;
  trace_ref : Agent_core.Raw_trace.run_ref option;
  run_validation : Agent_core.Raw_trace.run_validation option;
  runtime_observation : Runtime_observation.runtime_observation option;
  stop_reason : stop_reason;
}

(* ================================================================ *)
(* Internal: resolve provider                                        *)
(* ================================================================ *)

let provider_caps_of_config =
  Agent_core.Provider_runtime_binding.capabilities_for_provider_config

let provider_label (provider_cfg : Llm_provider.Provider_config.t) =
  Printf.sprintf
    "%s:%s"
    (Llm_provider.Provider_config.string_of_provider_kind provider_cfg.kind)
    provider_cfg.model_id

let provider_resource_observation_transport
    ~(kind : Fd_accountant.kind)
    (transport : Llm_provider.Llm_transport.t)
  : Llm_provider.Llm_transport.t =
  { invoke_sync =
      (fun req ->
        Fd_accountant.observe ~kind (fun () ->
          transport.invoke_sync req));
    invoke_stream =
      (fun ?on_telemetry ~on_event req ->
        Fd_accountant.observe ~kind (fun () ->
          transport.invoke_stream ?on_telemetry ~on_event req));
  }

let provider_http_observation_transport transport =
  provider_resource_observation_transport ~kind:Provider_http transport

let observed_http_transport
    ~sw
    ~net
    ?clock
    ?body_timeout_s
    ()
  : Llm_provider.Llm_transport.t =
  (* The transport carries no idle deadline: stream_idle_timeout_s rides on
     the agent options ({!Runtime_agent_context.agent_options}), and AGENT_CORE
     does not infer one. *)
  let http_transport =
    (* AGENT_CORE owns stream-idle liveness on
       [Llm_transport.completion_request.stream_idle_timeout_s]. The exact
       typed provider request reaches this transport unchanged. *)
    Llm_provider.Complete.make_http_transport
      ?clock
      ?body_timeout_s
      ?connection_cache:(Provider_connection_cache_ref.for_this_domain ())
      ~sw
      ~net
      ()
  in
  provider_http_observation_transport http_transport

let transport_for_provider
    ~sw
    ~net
    ?clock
    ?body_timeout_s
    ()
  =
  (* Every provider dispatches over HTTP. Runtime MCP policy is applied via
     the tool-lane resolver and per-request patching, not at transport
     construction. stream_idle_timeout_s rides on the agent options, not here
     (see the note above). *)
  observed_http_transport ~sw ~net ?clock ?body_timeout_s ()

(* Typed field first, then the config name. The id is not
   parsed out of the "runtime:<id>/runtime" spelling in the human-facing
   [description], which is display-only. *)
let runtime_id_of_config (config : config) =
  match config.runtime_id with
  | Some runtime_id -> runtime_id
  | None -> config.name

(* #52969: one capture per run, opened before the agent is built. The
   transport below records every provider request into it, so a failed run
   reports the attempts it made and only a run that never reached the
   transport can fail without a capture. *)
type execution_capture = Runtime_observation.attempt_capture

let execution_capture ?keeper_name ?turn_id ?sample_turn (config : config) =
  Runtime_observation.create_attempt_capture
    ~runtime_id:(runtime_id_of_config config) ?keeper_name ?turn_id ?sample_turn ()

let execution_progress = Runtime_observation.capture_progress
let sample_http_counts = Runtime_observation.sample_http_counts

let transport_attempt_details_source = "runtime_agent_transport"

type run_failure =
  | Failed_before_dispatch of Agent_core.Error.t
  | Failed_after_dispatch of
      { error : Agent_core.Error.t
      ; runtime_observation : Runtime_observation.runtime_observation
      }

let run_failure_error = function
  | Failed_before_dispatch error -> error
  | Failed_after_dispatch { error; runtime_observation = _ } -> error

(* No model answered a failed run, so the observation selects none. A
   request a body deadline cut off is still interrupted here: AGENT_CORE
   turned the deadline into [error] outside the transport, so that error is
   the request's terminal. *)
let run_failure_of_capture capture error =
  Runtime_observation.settle_interrupted_attempts capture (fun ~latency_ms ->
    Runtime_observation.Attempt_failed
      { latency_ms; error = Agent_core.Error.to_string error });
  match Runtime_observation.capture_has_attempts capture with
  | false -> Failed_before_dispatch error
  | true ->
    Failed_after_dispatch
      { error
      ; runtime_observation =
          Runtime_observation.runtime_observation_of_capture
            ~selected_model:None
            ~capture
            ~attempt_details_source:transport_attempt_details_source
            ()
      }

let settle_cancelled_attempts capture =
  Runtime_observation.settle_interrupted_attempts capture (fun ~latency_ms ->
    Runtime_observation.Attempt_cancelled { latency_ms })

(* A run that completes after a cut-off request returned no error for it. *)
let completed_runtime_observation capture ~usage_scope (config : config) =
  settle_cancelled_attempts capture;
  Runtime_observation.runtime_observation_of_capture
    ~selected_model:(Some config.model_id)
    ~capture
    ~attempt_details_source:transport_attempt_details_source
    ~usage_scope
    ()

let provider_attempt_error ~provider error =
  Llm_provider.Error.to_string (Llm_provider.Error.of_http_error ~provider error)

(* An attempt opens when the request enters the transport and closes when the
   transport returns or raises. A cancellation only interrupts it: AGENT_CORE
   arms the body deadline outside this transport, so the deadline cancels
   this request and becomes the run's error after it. The run settles the
   attempt when it ends, with that error or as cancelled. *)
let observe_provider_attempt capture ~provider ~response_of invoke =
  let attempt = Runtime_observation.open_attempt capture in
  let started_at = Monotonic_deadline.start () in
  let latency_ms () = int_of_float (Monotonic_deadline.elapsed_ms started_at) in
  match Runtime_observation.with_attempt_http_counts attempt invoke with
  | outcome ->
    let latency_ms = Some (latency_ms ()) in
    Runtime_observation.close_attempt attempt
      (match response_of outcome with
       | Ok _ -> Runtime_observation.Attempt_succeeded { latency_ms }
       | Error error ->
         Runtime_observation.Attempt_failed
           { latency_ms; error = provider_attempt_error ~provider error });
    outcome
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    let bt = Printexc.get_raw_backtrace () in
    Runtime_observation.interrupt_attempt attempt ~latency_ms:(latency_ms ());
    Printexc.raise_with_backtrace exn bt
  | exception exn when Keeper_operator_interrupt.is_operator_interrupt exn ->
    let bt = Printexc.get_raw_backtrace () in
    Runtime_observation.interrupt_attempt attempt ~latency_ms:(latency_ms ());
    Printexc.raise_with_backtrace exn bt
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Runtime_observation.close_attempt attempt
      (Runtime_observation.Attempt_failed
         { latency_ms = Some (latency_ms ()); error = Printexc.to_string exn });
    Printexc.raise_with_backtrace exn bt

let capture_provider_attempts execution_capture
    (transport : Llm_provider.Llm_transport.t)
  : Llm_provider.Llm_transport.t =
  { invoke_sync =
      (fun (req : Llm_provider.Llm_transport.completion_request) ->
        let provider =
          Llm_provider.Provider_config.capability_provider_label req.config
        in
        observe_provider_attempt execution_capture ~provider
          ~response_of:(fun outcome ->
            outcome.Llm_provider.Completion_outcome.result
              .Llm_provider.Llm_transport.response)
          (fun () -> transport.invoke_sync req));
    invoke_stream =
      (fun ?on_telemetry ~on_event
           (req : Llm_provider.Llm_transport.completion_request) ->
        let provider =
          Llm_provider.Provider_config.capability_provider_label req.config
        in
        observe_provider_attempt execution_capture ~provider
          ~response_of:(fun outcome ->
            outcome.Llm_provider.Completion_outcome.result)
          (fun () -> transport.invoke_stream ?on_telemetry ~on_event req));
  }

(* Agent Core contract §4.6: [read_sse] arms the stream-idle deadline only when BOTH a
   clock and the idle timeout are present. A [None] clock with a configured
   [stream_idle_timeout_s] would silently disarm the only I2-legitimate
   streaming timeout and let a mid-stream stall hang to the attempt watchdog
   (the exact silent no-op the RFC forbids). Fail loudly so a wiring
   regression is visible. A [None] idle (the legitimate opt-out) with a
   [None] clock stays [None].

   The clock is the one in [Eio_context], the clock the keeper driver's
   no-progress watchdog and [Time_compat.now] read; an attempt's every
   bound then counts on one clock. [Process_eio] holds a clock of its own
   for child processes, and reading it here first (as this did until
   2026-09-15) let a process with that clock and no [Eio_context] one run
   the attempt with the stream bounds armed but the driver's deadline
   unenforced, and let a suite arm a stream bound on a real clock while its
   mock clock stood still. Split into a pure decision so the failure path is
   testable without an Eio runtime. *)
let decide_clock_for_idle
    ~(stream_idle_timeout_s : float option)
    ~(first_event_timeout_s : float option)
    ~(clock : float Eio.Time.clock_ty Eio.Resource.t option)
  : (float Eio.Time.clock_ty Eio.Resource.t option, Agent_core.Error.t) result =
  match clock with
  | Some _ -> Ok clock
  | None ->
    (match stream_idle_timeout_s, first_event_timeout_s with
     | Some idle, _ ->
       Error
         (Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig
               { field = "stream_idle_timeout_s"
               ; detail =
                   Printf.sprintf
                     "runtime_agent: stream_idle_timeout_s configured (%.1fs) \
                      but no clock is installed in Eio_context; refusing to \
                      run with a silently disarmed stream idle timeout"
                     idle
               }))
     | None, Some first_event ->
       (* The first-event (TTFT/prefill) bound has the same clock dependency
          as the idle bound (RFC-AC-037): AGENT_CORE arms it only when a
          clock is present, so a missing clock would silently disarm it. *)
       Error
         (Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig
               { field = "first_event_timeout_s"
               ; detail =
                   Printf.sprintf
                     "runtime_agent: first_event_timeout_s configured (%.1fs) \
                      but no clock is installed in Eio_context; refusing to \
                      run with a silently disarmed first-event timeout"
                     first_event
               }))
     | None, None -> Ok None)
;;

let resolve_clock_for_idle
    ~(stream_idle_timeout_s : float option)
    ~(first_event_timeout_s : float option)
  =
  decide_clock_for_idle
    ~stream_idle_timeout_s
    ~first_event_timeout_s
    ~clock:(Eio_context.get_clock_opt ())
;;

let add_unique_string value values =
  if List.exists (String.equal value) values then values else values @ [ value ]

(* A provider document block carries a PDF only: the Claude API says
   "Binary formats such as .xlsx or .docx are not supported in document
   blocks". The Keeper reads the other eight Document_format formats into
   text for every runtime ([Keeper_media_reading]), so they ask no input
   modality of a runtime and do not steer routing. Text attachments
   (Text_format) are read the same way, within the Keeper's inline text
   bound. One that reaches the capability gate unread is refused there. A
   media type outside both keeps asking for document input. *)
let document_read_as_text ~media_type =
  let media_type = String.lowercase_ascii media_type in
  match Document_format.of_wire_mime media_type with
  | Some (Hwp | Hwpx | Doc | Docx | Xls | Xlsx | Ppt | Pptx) -> true
  | Some Pdf -> false
  | None -> Option.is_some (Text_format.of_mime media_type)
;;

(* [acc] and the modalities [blocks] ask for, in the order they are first
   asked for. *)
let rec add_required_modalities acc
    (blocks : 'source Agent_core.Types.content_block_with list) =
  List.fold_left
    (fun acc block ->
       match block with
       | Agent_core.Types.Text _
       | Agent_core.Types.Thinking _
       | Agent_core.Types.ReasoningDetails _
       | Agent_core.Types.RedactedThinking _
       | Agent_core.Types.ToolUse _
       | Agent_core.Types.ToolReference _ ->
           acc
       | Agent_core.Types.Image _ -> add_unique_string "image" acc
       | Agent_core.Types.Document { media_type; _ }
         when document_read_as_text ~media_type ->
           acc
       | Agent_core.Types.Document _ -> add_unique_string "document" acc
       | Agent_core.Types.Audio _ -> add_unique_string "audio" acc
       | Agent_core.Types.ToolResult { content_blocks = Some blocks; _ } ->
           add_required_modalities acc blocks
       | Agent_core.Types.ToolResult { content_blocks = None; _ } -> acc)
    acc blocks

let required_modalities_of_content_blocks blocks = add_required_modalities [] blocks

let add_required_modalities_of_messages acc
    (messages : 'source Agent_core.Types.message_with list) =
  List.fold_left
    (fun acc (message : 'source Agent_core.Types.message_with) ->
       add_required_modalities acc message.content)
    acc messages

(* The media type of the first document the Keeper should have read into
   text, top level or inside a tool result. *)
let rec unread_text_document
    (blocks : 'source Agent_core.Types.content_block_with list) =
  List.find_map
    (fun block ->
       match block with
       | Agent_core.Types.Document { media_type; _ }
         when document_read_as_text ~media_type ->
           Some media_type
       | Agent_core.Types.ToolResult { content_blocks = Some nested; _ } ->
           unread_text_document nested
       | Agent_core.Types.Document _
       | Agent_core.Types.Text _
       | Agent_core.Types.Thinking _
       | Agent_core.Types.ReasoningDetails _
       | Agent_core.Types.RedactedThinking _
       | Agent_core.Types.ToolUse _
       | Agent_core.Types.ToolReference _
       | Agent_core.Types.Image _
       | Agent_core.Types.Audio _
       | Agent_core.Types.ToolResult { content_blocks = None; _ } ->
           None)
    blocks

let content_blocks_of_messages (messages : 'source Agent_core.Types.message_with list) =
  List.concat_map
    (fun (message : 'source Agent_core.Types.message_with) -> message.content)
    messages

let checkpoint_messages = function
  | None -> []
  | Some (checkpoint : Agent_core.Checkpoint.t) -> checkpoint.messages

(* The blocks a run's input modalities are read from, in this order: the run's
   initial messages, the checkpoint's history, then the goal. Modalities are
   reported in the order they first appear here. A message repeated between the
   initial messages and the checkpoint adds no modality the first copy did not,
   so the blocks are taken as they come, without comparing messages against
   each other. *)
let content_blocks_for_run_with_checkpoint
    ~(checkpoint_messages : Agent_core.Types.message list)
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  content_blocks_of_messages initial_messages
  @ content_blocks_of_messages checkpoint_messages
  @ goal_blocks

let content_blocks_for_run
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  content_blocks_for_run_with_checkpoint ~checkpoint_messages:[] ~initial_messages
    ~goal_blocks

let required_modalities_of_messages (messages : Agent_core.Types.message list) =
  add_required_modalities_of_messages [] messages

(* The modalities {!content_blocks_for_run_with_checkpoint} asks for, read from
   the messages in place: a turn asks this of its whole history more than once. *)
let required_modalities_for_run_with_checkpoint
    ~(checkpoint_messages : Agent_core.Types.message list)
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  let of_initial = add_required_modalities_of_messages [] initial_messages in
  let of_history = add_required_modalities_of_messages of_initial checkpoint_messages in
  add_required_modalities of_history goal_blocks

let required_modalities_for_run
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  required_modalities_for_run_with_checkpoint ~checkpoint_messages:[]
    ~initial_messages ~goal_blocks

let supported_modalities_of_capabilities
    (caps : Llm_provider.Capabilities.capabilities) =
  [ "text" ]
  @ (if caps.supports_image_input then [ "image" ] else [])
  @ (if caps.supports_document_input then [ "document" ] else [])
  @ (if caps.supports_audio_input then [ "audio" ] else [])

(* The modality a content block demands of a runtime. The producers
   ([required_modalities_of_content_blocks], [strip_unsupported_modality_blocks])
   match exhaustively over [content_block], so the set is closed — it travels as a
   string only because the capability count list and the public
   [strip_unsupported_modality_blocks] surface are keyed by string. Parsing it
   back here keeps the decision below exhaustive: the catch-all lives at the
   parse boundary, not in the capability logic. *)
type required_modality =
  | Modality_text
  | Modality_image
  | Modality_document
  | Modality_audio

let required_modality_of_string = function
  | "text" -> Some Modality_text
  | "image" -> Some Modality_image
  | "document" -> Some Modality_document
  | "audio" -> Some Modality_audio
  | _ -> None

(* An unrecognised modality reports unsupported rather than supported. The
   previous [_ -> true] was the permissive-default shape: a string the
   producers never emit could only arrive through producer/consumer drift, and
   answering "supported" would send a block the runtime cannot handle to the
   provider. Answering "unsupported" routes it into the media reroute and
   degrade paths that already exist, so the drift is visible. Unreachable
   today — every producer emits one of the four above. *)
let supports_required_modality
    (caps : Llm_provider.Capabilities.capabilities) modality =
  match required_modality_of_string modality with
  | Some Modality_text -> true
  | Some Modality_image -> caps.supports_image_input
  | Some Modality_document -> caps.supports_document_input
  | Some Modality_audio -> caps.supports_audio_input
  | None -> false

let supports_multimodal_bundle
    (caps : Llm_provider.Capabilities.capabilities) =
  caps.supports_multimodal_inputs

let requires_text_media_projection caps ~required =
  let remaining_native =
    List.filter
      (fun modality ->
         match required_modality_of_string modality with
         | Some Modality_text -> false
         | Some (Modality_image | Modality_document | Modality_audio) ->
           supports_required_modality caps modality
         | None -> false)
      required
  in
  match remaining_native with
  | [] | [ _ ] -> false
  | _ :: _ :: _ -> not (supports_multimodal_bundle caps)

let multimodal_capability_error ~provider_label ~required ~supported ~reason =
  let render = function
    | [] -> "none"
    | values -> String.concat "," values
  in
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "multimodal_input"
       ; detail =
           Printf.sprintf
             "provider %s cannot accept requested multimodal input: %s \
              (required=%s supported=%s)"
             provider_label
             reason
             (render required)
             (render supported)
       })

(* Pure accept predicate shared by the dispatch capability gate
   ([validate_content_blocks_against_capabilities]) and the modality
   reroute decision ([decide_modality_reroute]). A single predicate guarantees
   the invariant: a runtime the reroute picks as "capable" is exactly a runtime
   the gate would admit, so a reroute never lands on a runtime the gate then
   rejects. *)
let caps_admit_required_modalities
    (caps : Llm_provider.Capabilities.capabilities) (required : string list) =
  List.for_all (supports_required_modality caps) required
  && not (requires_text_media_projection caps ~required)

(* Graceful media degrade. When no configured runtime can
   accept a turn's input modality (the reroute floor [No_capable_runtime]),
   instead of the loud terminal reject the caller strips the unsupported media
   blocks and proceeds on text. These helpers are the pure block/message
   filters: drop the top-level [Image]/[Document]/[Audio] blocks whose modality
   [caps] does not admit, keep everything else, and report a per-modality drop
   count for the caller's non-silent degrade reporting. The strip descends into
   [ToolResult.content_blocks] because [required_modalities_of_content_blocks]
   descends there too: when the two disagreed, a turn whose only media sat inside
   a tool result required the image modality yet dropped nothing, so the degrade
   produced no note and the caller fell through to the provider gate with the
   media still attached. Both walks now cover the same blocks, so a modality
   this module reports as required is a modality this function can remove. *)
let bump_modality_count modality counts =
  let prev = match List.assoc_opt modality counts with Some n -> n | None -> 0 in
  (modality, prev + 1) :: List.remove_assoc modality counts

let merge_modality_counts a b =
  List.fold_left
    (fun acc (modality, n) ->
       let prev =
         match List.assoc_opt modality acc with Some x -> x | None -> 0
       in
       (modality, prev + n) :: List.remove_assoc modality acc)
    a
    b

(* The encoders read [content_blocks = Some _] as the whole tool result and
   leave [content] unsent: [Some []] reaches the OpenAI tool message and the
   Responses function output as the string "[]", and the Anthropic tool_result
   and the official-client context as an empty array. An empty block list is
   no structured view, so this walk leaves none: a tool result with no blocks
   comes out with [content_blocks = None] and every encoder sends [content],
   the canonical string the type keeps for exactly this. The rule reads the
   same whether the media strip emptied the list or it was already empty —
   one shape, one answer, no second sentence for the model to read. The turn's
   own degrade note already says media was left out ([media_degrade_note]). *)
let rec strip_unsupported_modality_blocks
    (caps : Llm_provider.Capabilities.capabilities)
    (blocks : Agent_core.Types.content_block list) :
    Agent_core.Types.content_block list * (string * int) list =
  let keep_or_drop modality block kept dropped =
    if supports_required_modality caps modality then (block :: kept, dropped)
    else (kept, bump_modality_count modality dropped)
  in
  let kept, dropped =
    List.fold_left
      (fun (kept, dropped) (block : Agent_core.Types.content_block) ->
         match block with
         | Agent_core.Types.Image _ -> keep_or_drop "image" block kept dropped
         | Agent_core.Types.Document _ ->
             keep_or_drop "document" block kept dropped
         | Agent_core.Types.Audio _ -> keep_or_drop "audio" block kept dropped
         | Agent_core.Types.ToolResult
             { tool_use_id; content; outcome; json
             ; content_blocks = Some nested } ->
             let nested_kept, nested_dropped =
               strip_unsupported_modality_blocks caps nested
             in
             let content_blocks =
               match nested_kept with
               | [] -> None
               | _ :: _ -> Some nested_kept
             in
             ( Agent_core.Types.ToolResult
                 { tool_use_id; content; outcome; json; content_blocks }
               :: kept
             , merge_modality_counts dropped nested_dropped )
         | Agent_core.Types.ToolResult { content_blocks = None; _ }
         | Agent_core.Types.Text _
         | Agent_core.Types.Thinking _
         | Agent_core.Types.ReasoningDetails _
         | Agent_core.Types.RedactedThinking _
         | Agent_core.Types.ToolUse _
         | Agent_core.Types.ToolReference _ -> (block :: kept, dropped))
      ([], [])
      blocks
  in
  (List.rev kept, dropped)

let strip_unsupported_modality_messages
    (caps : Llm_provider.Capabilities.capabilities)
    (messages : Agent_core.Types.message list) :
    Agent_core.Types.message list * (string * int) list =
  let kept, dropped =
    List.fold_left
      (fun (acc, dropped) (message : Agent_core.Types.message) ->
         let content, d =
           strip_unsupported_modality_blocks caps message.content
         in
         ({ message with content } :: acc, merge_modality_counts dropped d))
      ([], [])
      messages
  in
  (List.rev kept, dropped)

(* Notice text injected into a degraded turn so the model input records that media
   was dropped rather than vanishing. The keeper dispatch path owns the
   operator-visible runtime-manifest row. [None] when nothing was dropped. *)
let media_degrade_note ~(runtime_id : string) (dropped : (string * int) list) :
    string option =
  match List.fold_left (fun acc (_, n) -> acc + n) 0 dropped with
  | 0 -> None
  | total ->
      Some
        (Printf.sprintf
           "[첨부된 미디어 입력 %d건이 생략되었습니다: 현재 런타임(%s)이 이미지/문서/오디오 \
            입력을 지원하지 않아 텍스트만 전달합니다.]"
           total
           runtime_id)

let validate_content_blocks_against_capabilities
    ~(provider_label : string)
    (caps : Llm_provider.Capabilities.capabilities)
    (blocks : 'source Agent_core.Types.content_block_with list) =
  let required = required_modalities_of_content_blocks blocks in
  let supported = supported_modalities_of_capabilities caps in
  match unread_text_document blocks with
  | Some media_type ->
      Error
        (multimodal_capability_error
           ~provider_label
           ~required
           ~supported
           ~reason:
             (Printf.sprintf
                "unread %s document; a provider document block takes PDF only"
                media_type))
  | None ->
  if caps_admit_required_modalities caps required then Ok ()
  else
    match
      List.filter
        (fun modality -> not (supports_required_modality caps modality))
        required
    with
    | unsupported :: _ ->
        Error
          (multimodal_capability_error
             ~provider_label
             ~required
             ~supported
             ~reason:(Printf.sprintf "unsupported %s input" unsupported))
    | [] ->
        Error
          (multimodal_capability_error
             ~provider_label
             ~required
             ~supported
             ~reason:"provider does not support combined non-text modalities")

let validate_content_blocks_for_run_against_capabilities_with_checkpoint
    ~(provider_label : string)
    (caps : Llm_provider.Capabilities.capabilities)
    ~(checkpoint_messages : Agent_core.Types.message list)
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  validate_content_blocks_against_capabilities
    ~provider_label
    caps
    (content_blocks_for_run_with_checkpoint ~checkpoint_messages ~initial_messages
       ~goal_blocks)

let validate_content_blocks_for_run_against_capabilities
    ~(provider_label : string)
    (caps : Llm_provider.Capabilities.capabilities)
    ~(initial_messages : Agent_core.Types.message list)
    ~(goal_blocks : Agent_core.Types.content_block list) =
  validate_content_blocks_for_run_against_capabilities_with_checkpoint
    ~provider_label
    caps
    ~checkpoint_messages:[]
    ~initial_messages
    ~goal_blocks

let apply_runtime_model_input_capabilities
    (caps : Llm_provider.Capabilities.capabilities)
    (model_caps : Runtime_schema.model_capabilities) =
  (* Explicit runtime.toml declarations override base capabilities; omitted
     fields ([None]) inherit the base capability rather than zeroing it. *)
  let opt field default = Option.value field ~default in
  let supports_image_input = opt model_caps.supports_image_input caps.supports_image_input in
  let supports_multimodal_inputs =
    match model_caps.supports_multimodal_inputs with
    | Some v -> v
    | None -> caps.supports_multimodal_inputs || supports_image_input
  in
  let supports_document_input =
    match model_caps.supports_document_input with
    | Some v -> caps.supports_document_input && v
    | None -> caps.supports_document_input
  in
  let image_output =
    match model_caps.supports_image_output with
    | Some false -> Llm_provider.Capabilities.No_image_output
    | Some true ->
      if Llm_provider.Capabilities.supports_image_output caps
      then caps.image_output
      else Llm_provider.Capabilities.In_turn_openai_chat_modalities
    | None -> caps.image_output
  in
  { caps with
    supports_multimodal_inputs
  ; supports_image_input
  ; supports_audio_input = opt model_caps.supports_audio_input caps.supports_audio_input
  ; supports_video_input = opt model_caps.supports_video_input caps.supports_video_input
  ; supports_document_input
  ; image_output
  }

let input_capabilities_with_runtime
    (caps : Llm_provider.Capabilities.capabilities)
    (runtime : Runtime_instance.t) =
  let media = Runtime_instance.effective_media_capabilities runtime in
  let supports_image_input = Llm_provider.Capabilities.supports_image_input_of_media media in
  let supports_document_input = not (List.is_empty media.document_input) in
  let supports_audio_input = not (List.is_empty media.audio_input) in
  let model_caps =
    Option.value
      runtime.model.capabilities
      ~default:Runtime_schema.model_capabilities_default
  in
  match runtime.execution with
  | Runtime_execution.Agent_core _ ->
    let supports_multimodal_inputs =
      match model_caps.supports_multimodal_inputs with
      | Some v -> v
      | None -> caps.supports_multimodal_inputs || supports_image_input
    in
    let supports_video_input =
      Option.value model_caps.supports_video_input ~default:caps.supports_video_input
    in
    { caps with
      supports_multimodal_inputs
    ; supports_image_input
    ; supports_document_input
    ; supports_audio_input
    ; supports_video_input
    ; image_output = media.image_output
    }
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ ->
    { caps with
      supports_multimodal_inputs = supports_image_input
    ; supports_image_input
    ; supports_audio_input = false
    ; supports_video_input = false
    ; supports_document_input = false
    ; image_output = media.image_output
    }

let input_capabilities_for_config (config : config) =
  let caps = provider_caps_of_config config.provider_cfg in
  let runtime = match config.input_runtime with
    | Some _ as runtime -> runtime
    | None -> Runtime.get_runtime_by_id (runtime_id_of_config config) in
  match runtime with
  | None -> caps
  | Some runtime -> input_capabilities_with_runtime caps runtime

(* Effective input capabilities of a materialized runtime derived from the
   single typed {!Runtime_instance.effective_media_capabilities} authority. *)
let input_capabilities_of_runtime (rt : Runtime_instance.t) =
  let provider_caps =
    match rt.Runtime_instance.execution with
    | Runtime_execution.Agent_core sealed ->
      provider_caps_of_config (Runtime_account_access.api_declaration sealed)
    | Runtime_execution.Codex_app_server _
    | Runtime_execution.Claude_code _
    | Runtime_execution.Acp _ ->
      Llm_provider.Capabilities.default_capabilities
  in
  input_capabilities_with_runtime provider_caps rt

let runtime_accepts_image_input ~(runtime : Runtime_instance.t) =
  Llm_provider.Capabilities.supports_image_input_of_media
    (Runtime_instance.effective_media_capabilities runtime)
;;

let runtime_supports_image_output ~(runtime : Runtime_instance.t) =
  Llm_provider.Capabilities.supports_image_output_of_media
    (Runtime_instance.effective_media_capabilities runtime)
;;

let runtime_is_healthy_for_media ~now (rt : Runtime_instance.t) =
  let scope = Runtime_instance.quota_scope_of_runtime rt in
  let quota_spent = Option.is_some (Runtime_quota_window.spent ~scope ~now) in
  let cred_refused = Option.is_some (Runtime_credential_refusal.refused_at ~scope) in
  let rate_limited =
    let obs =
      Runtime_candidate_backpressure.candidate_backpressure
        ~now
        ~candidate:rt.candidate_backpressure
    in
    match obs with
    | Some { Runtime_candidate_backpressure.rate_limit = Some _; _ } -> true
    | Some { Runtime_candidate_backpressure.rate_limit = None; _ } | None -> false
  in
  not (quota_spent || cred_refused || rate_limited)
;;

let is_http_agent_core (rt : Runtime_instance.t) =
  match rt.execution with
  | Runtime_execution.Agent_core _ -> true
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> false
;;

let is_callable runtime = Option.is_none (Runtime_credential_state.why_not_callable runtime)

let not_callable_text not_callable =
  String.concat "; " (List.map (fun (id, why) -> Printf.sprintf "%s: %s" id why) not_callable)
;;

(* The runtimes that read images, also those of accounts nothing can call. *)
let image_readers_of
    ~(runtimes : Runtime_instance.t list)
    ~(media : Runtime_schema.media_overrides)
    ?exclude_id
    ()
  : Runtime_instance.t list
  =
  let now = Unix.gettimeofday () in
  let capable =
    List.filter
      (fun (rt : Runtime_instance.t) ->
         let excluded =
           match exclude_id with
           | Some id -> String.equal rt.id id
           | None -> false
         in
         (not excluded) && runtime_accepts_image_input ~runtime:rt)
      runtimes
  in
  match media.Runtime_schema.vision_reader with
  | Some id ->
    (* When [runtime.media].vision_reader is explicitly configured, pin
       fallback strictly to that configured runtime so delegated vision never
       silently spills over to unchosen paid providers. *)
    List.filter (fun (rt : Runtime_instance.t) -> String.equal rt.id id) capable
  | None ->
    let tier (rt : Runtime_instance.t) =
      let health_rank = if runtime_is_healthy_for_media ~now rt then 0 else 1 in
      let transport_rank = if is_http_agent_core rt then 0 else 1 in
      health_rank, transport_rank
    in
    let indexed = List.mapi (fun idx rt -> idx, tier rt, rt) capable in
    let sorted =
      List.sort
        (fun (i1, t1, _) (i2, t2, _) ->
           let c = compare t1 t2 in
           if c <> 0 then c else Int.compare i1 i2)
        indexed
      |> List.map (fun (_, _, rt) -> rt)
    in
    let rec dedupe seen = function
      | [] -> []
      | (rt : Runtime_instance.t) :: tl ->
        if List.mem rt.id seen then dedupe seen tl else rt :: dedupe (rt.id :: seen) tl
    in
    dedupe [] sorted
;;

let vision_reader_candidates_of ~runtimes ~media ?exclude_id () =
  List.filter is_callable (image_readers_of ~runtimes ~media ?exclude_id ())
;;

let vision_reader_candidates ?exclude_id () =
  let runtimes, media = Runtime.runtimes_and_media () in
  vision_reader_candidates_of ~runtimes ~media ?exclude_id ()
;;

let vision_readers_not_callable () =
  let runtimes, media = Runtime.declared_runtimes_and_media () in
  List.filter_map
    (fun (runtime : Runtime_instance.t) ->
       Option.map
         (fun why -> runtime.id, why)
         (Runtime_credential_state.why_not_callable runtime))
    (image_readers_of ~runtimes ~media ())
;;

type image_generator_target =
  | Runtime_in_turn of
      { runtime : Runtime_instance.t
      ; contract : Llm_provider.Capabilities.image_output_contract
      }
  | Runtime_images_endpoint of
      { runtime : Runtime_instance.t
      ; dialect : Llm_provider.Capabilities.images_api_dialect
      }
  | Derived_sibling_images_endpoint of
      { source_runtime : Runtime_instance.t
      ; model_id : string
      ; provider_id : string
      ; request_path : string
      ; dialect : Llm_provider.Capabilities.images_api_dialect
      ; label : string
      }
  | Derived_sibling_in_turn of
      { source_runtime : Runtime_instance.t
      ; model_id : string
      ; provider_id : string
      ; contract : Llm_provider.Capabilities.image_output_contract
      ; label : string
      }

let image_generator_target_label = function
  | Runtime_in_turn { runtime; _ }
  | Runtime_images_endpoint { runtime; _ } -> runtime.id
  | Derived_sibling_images_endpoint { label; _ }
  | Derived_sibling_in_turn { label; _ } -> label
;;

(* The runtime whose account the request is sent on. *)
let runtime_of_image_target = function
  | Runtime_in_turn { runtime; _ } | Runtime_images_endpoint { runtime; _ } -> runtime
  | Derived_sibling_images_endpoint { source_runtime; _ }
  | Derived_sibling_in_turn { source_runtime; _ } -> source_runtime
;;

let direct_image_target_of_runtime (rt : Runtime_instance.t) : image_generator_target option =
  match (Runtime_instance.effective_media_capabilities rt).image_output with
  | Llm_provider.Capabilities.No_image_output -> None
  | Llm_provider.Capabilities.Endpoint_images_api dialect ->
    Some (Runtime_images_endpoint { runtime = rt; dialect })
  | ( Llm_provider.Capabilities.In_turn_gemini_modalities
    | Llm_provider.Capabilities.In_turn_openai_responses_tool
    | Llm_provider.Capabilities.In_turn_openai_chat_modalities
    | Llm_provider.Capabilities.In_turn_codex_item
    | Llm_provider.Capabilities.In_turn_acp_chunk ) as contract ->
    Some (Runtime_in_turn { runtime = rt; contract })
;;

(* The HTTPS origin a sibling lookup compares: lowercase host and effective
   port. An endpoint that is not HTTPS has no origin here and gets no sibling,
   so a plain-HTTP proxy on a catalog host never borrows that host's image
   model. *)
let https_origin base_url =
  let uri = Uri.of_string (String.trim base_url) in
  match Uri.scheme uri, Uri.host uri with
  | Some scheme, Some host when String.equal (String.lowercase_ascii scheme) "https" ->
    Some (String.lowercase_ascii host, Option.value (Uri.port uri) ~default:443)
  | Some _, _ | None, _ -> None
;;

let same_origin (host_a, port_a) (host_b, port_b) =
  String.equal host_a host_b && Int.equal port_a port_b
;;

let base_url_path base_url =
  match Host_address.trim_trailing_slashes (Uri.path (Uri.of_string (String.trim base_url))) with
  | "" -> None
  | path -> Some path
;;

(* The request path a sibling sends under the runtime's own base URL. A base
   that already carries a path (".../v1", ".../api/coding/paas/v4") takes the
   catalog row's path as is. A bare origin ("https://api.openai.com") takes the
   catalog base's path first, so the request keeps its "/v1". An empty catalog
   path stays empty: that dialect builds its own path from the model. *)
let sibling_request_path ~runtime_base (row : Llm_provider.Model_catalog.provider_entry) =
  match row.request_path, base_url_path runtime_base with
  | "", _ -> ""
  | path, Some _ -> path
  | path, None -> Option.value (base_url_path row.base_url) ~default:"" ^ path
;;

(* The image model a catalog provider row names as its default, with the
   contract its model row declares. A row whose default is not an
   image-generation model, or declares no image output, offers no sibling. *)
let catalog_image_default ~catalog (row : Llm_provider.Model_catalog.provider_entry) =
  let open Llm_provider in
  match row.default_model with
  | None -> None
  | Some raw ->
    (match Model_identifiers.Model_id.of_string raw with
     | Error _ -> None
     | Ok model_id ->
       (match Model_catalog.lookup_model_for_provider_entry catalog ~provider:row ~model_id with
        | None -> None
        | Some entry ->
          (match entry.Model_catalog.task with
           | Some Capability_vocab.Image_generation ->
             Option.map (fun contract -> raw, contract) entry.image_output
           | Some
               ( Capability_vocab.Transcription
               | Capability_vocab.Speech
               | Capability_vocab.Video_generation )
           | None -> None)))
;;

(* A sibling request keeps the runtime's wire kind and auth headers, so a row
   is reachable only over a kind it declares. The Z.AI image rows declare both
   glm and openai_compat; an Anthropic-wire endpoint on the same host is not a
   way to that row. *)
let row_serves_kind (row : Llm_provider.Model_catalog.provider_entry) kind =
  List.mem kind (row.kind :: row.identity_kinds)
;;

(* An image model that a catalog provider row names as its default, with the
   HTTPS origin that serves it. *)
type catalog_image_model =
  { row : Llm_provider.Model_catalog.provider_entry
  ; origin : string * int
  ; model_id : string
  ; contract : Llm_provider.Capabilities.image_output_contract
  }

(* The answer is the same for every runtime, so a question about all of them
   reads the catalog once. Parsing one base URL allocates about 20 KB (uri
   4.4.0), and every model call asks this question. *)
let catalog_image_models () =
  match Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ()) with
  | None -> []
  | Some catalog ->
    let open Option.Syntax in
    List.filter_map
      (fun (row : Llm_provider.Model_catalog.provider_entry) ->
         let* model_id, contract = catalog_image_default ~catalog row in
         let+ origin = https_origin row.base_url in
         { row; origin; model_id; contract })
      (Llm_provider.Model_catalog.provider_entries catalog)
;;

(* Image siblings come from catalog data: every catalog provider row on the
   runtime's HTTPS origin, reachable over the runtime's wire kind, whose
   default model is an image-generation model.
   The request keeps the runtime's own base URL and credentials; only the model,
   provider identity and, for an images endpoint, the request path change. *)
let derived_sibling_image_targets_of_runtime ~image_models (rt : Runtime_instance.t)
  : image_generator_target list
  =
  match rt.execution with
  | Runtime_execution.Agent_core sealed ->
    if Option.is_none rt.provider.credentials || Runtime_instance.is_local_runtime rt
    then []
    else (
      let cfg = Runtime_account_access.api_declaration sealed in
      match https_origin cfg.base_url with
      | None -> []
      | Some runtime_origin ->
        image_models
        |> List.filter (fun { row; origin; model_id = _; contract = _ } ->
             same_origin runtime_origin origin && row_serves_kind row cfg.kind)
        |> List.filter_map (fun { row; origin = _; model_id; contract } ->
             let label = rt.provider.id ^ "." ^ model_id in
             match contract with
             | Llm_provider.Capabilities.Endpoint_images_api dialect ->
               Some
                 (Derived_sibling_images_endpoint
                    { source_runtime = rt
                    ; model_id
                    ; provider_id = row.id
                    ; request_path = sibling_request_path ~runtime_base:cfg.base_url row
                    ; dialect
                    ; label
                    })
             | ( Llm_provider.Capabilities.In_turn_gemini_modalities
               | Llm_provider.Capabilities.In_turn_openai_responses_tool
               | Llm_provider.Capabilities.In_turn_openai_chat_modalities ) as contract ->
               Some
                 (Derived_sibling_in_turn
                    { source_runtime = rt; model_id; provider_id = row.id; contract; label })
             (* A sibling is an HTTP Agent Core request; the Codex and ACP
                contracts live inside those hosts and cannot be borrowed. *)
             | Llm_provider.Capabilities.In_turn_codex_item
             | Llm_provider.Capabilities.In_turn_acp_chunk
             | Llm_provider.Capabilities.No_image_output -> None))
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> []
;;

let dedupe_image_targets targets =
  let rec loop seen = function
    | [] -> []
    | target :: rest ->
      let lbl = image_generator_target_label target in
      if List.mem lbl seen then loop seen rest else target :: loop (lbl :: seen) rest
  in
  loop [] targets
;;

(* The targets that make images, also those of accounts nothing can call. *)
let image_makers_of
    ~(runtimes : Runtime_instance.t list)
    ~(media : Runtime_schema.media_overrides)
    ?active_runtime
    ?requested_runtime_id
    ()
  : image_generator_target list
  =
  let now = Unix.gettimeofday () in
  let image_models = lazy (catalog_image_models ()) in
  let siblings rt =
    derived_sibling_image_targets_of_runtime ~image_models:(Lazy.force image_models) rt
  in
  let find_rt id =
    List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
  in
  match requested_runtime_id with
  | Some raw when String.trim raw <> "" ->
    let req_id = String.trim raw in
    (match find_rt req_id with
     | Some rt ->
       (match direct_image_target_of_runtime rt with
        | Some t -> [ t ]
        | None -> siblings rt)
     | None ->
       (* Also match a derived sibling label: "<provider id>.<catalog image model>". *)
       runtimes
       |> List.concat_map siblings
       |> List.filter (fun t -> String.equal (image_generator_target_label t) req_id)
       |> dedupe_image_targets)
  | Some _ | None ->
    let active_direct =
      Option.bind active_runtime direct_image_target_of_runtime |> Option.to_list
    in
    let pinned_direct =
      Option.bind media.Runtime_schema.image_generator find_rt
      |> Option.to_list
      |> List.filter_map direct_image_target_of_runtime
    in
    let healthy_direct, demoted_direct =
      runtimes
      |> List.filter_map (fun rt ->
           Option.map (fun target -> rt, target) (direct_image_target_of_runtime rt))
      |> List.partition (fun (rt, _) -> runtime_is_healthy_for_media ~now rt)
    in
    let sort_http_first pairs =
      let http, cli = List.partition (fun (rt, _) -> is_http_agent_core rt) pairs in
      List.map snd http @ List.map snd cli
    in
    let active_siblings =
      Option.map siblings active_runtime |> Option.value ~default:[]
    in
    let healthy_siblings, demoted_siblings =
      let healthy_rts, demoted_rts =
        List.partition (runtime_is_healthy_for_media ~now) runtimes
      in
      List.concat_map siblings healthy_rts, List.concat_map siblings demoted_rts
    in
    dedupe_image_targets
      (active_direct
       @ pinned_direct
       @ sort_http_first healthy_direct
       @ active_siblings
       @ healthy_siblings
       @ sort_http_first demoted_direct
       @ demoted_siblings)
;;

let image_generator_candidates_of
    ~runtimes
    ~media
    ?active_runtime
    ?requested_runtime_id
    ()
  =
  List.filter
    (fun target -> is_callable (runtime_of_image_target target))
    (image_makers_of ~runtimes ~media ?active_runtime ?requested_runtime_id ())
;;

let image_generator_candidates ?active_runtime ?requested_runtime_id () =
  let runtimes, media = Runtime.runtimes_and_media () in
  image_generator_candidates_of ~runtimes ~media ?active_runtime ?requested_runtime_id ()
;;

(* The walk calls the chosen one first though it is away. That one refuses it, and
   it goes on to the first healthy one. A refusal of an ACP client does not say
   whether its work had begun, so the walk ends there
   ([Keeper_generate_image.classify_official_failure]). *)
let image_generator_at ~now ?away () =
  let targets = image_generator_candidates () in
  let is_away target =
    Option.equal String.equal away (Some (image_generator_target_label target))
  in
  let ends_the_walk target =
    match (runtime_of_image_target target).execution with
    | Runtime_execution.Acp _ -> true
    | Runtime_execution.Agent_core _
    | Runtime_execution.Codex_app_server _
    | Runtime_execution.Claude_code _ -> false
  in
  if List.exists (fun target -> is_away target && ends_the_walk target) targets
  then None
  else
    List.find_opt
      (fun target ->
         (not (is_away target))
         && runtime_is_healthy_for_media ~now (runtime_of_image_target target))
      targets
;;

let image_generators_not_callable ?active_runtime ?requested_runtime_id () =
  let runtimes, media = Runtime.declared_runtimes_and_media () in
  List.filter_map
    (fun target ->
       Option.map
         (fun why -> image_generator_target_label target, why)
         (Runtime_credential_state.why_not_callable (runtime_of_image_target target)))
    (image_makers_of ~runtimes ~media ?active_runtime ?requested_runtime_id ())
;;

let has_image_generator_of ~(runtimes : Runtime_instance.t list) ?active_runtime () =
  let runtimes = Option.to_list active_runtime @ runtimes in
  List.exists (fun rt -> Option.is_some (direct_image_target_of_runtime rt)) runtimes
  || (let siblings =
        derived_sibling_image_targets_of_runtime ~image_models:(catalog_image_models ())
      in
      List.exists (fun rt -> not (List.is_empty (siblings rt))) runtimes)
;;

let has_image_generator ?active_runtime () =
  let runtimes, (_ : Runtime_schema.media_overrides) =
    Runtime.declared_runtimes_and_media ()
  in
  has_image_generator_of ~runtimes ?active_runtime ()
;;

(* An image turn walks the candidates that take the image, in the
   order the candidate set gives them. A text-only candidate is not part of
   that walk; the driver walks the rest of the lane after it, in declared
   order, as the degrade tail. A run that requires no media has no media walk
   at all and keeps its lane order. *)
let media_walk ~(candidates : Runtime_instance.t list)
    ?(checkpoint_messages = [])
    ?(initial_messages = [])
    (blocks : Agent_core.Types.content_block list) : Runtime_instance.t list =
  match
    required_modalities_for_run_with_checkpoint ~checkpoint_messages
      ~initial_messages ~goal_blocks:blocks
  with
  | [] -> []
  | required_modalities ->
    List.filter
      (fun (runtime : Runtime_instance.t) ->
        caps_admit_required_modalities
          (input_capabilities_of_runtime runtime)
          required_modalities)
      candidates

let validate_content_blocks_for_config
    ?agent_core_checkpoint
    ~(config : config)
    (goal_blocks : Agent_core.Types.content_block list) =
  let validate ~checkpoint_messages ~initial_messages ~goal_blocks =
    validate_content_blocks_for_run_against_capabilities_with_checkpoint
      ~provider_label:(provider_label config.provider_cfg)
      (input_capabilities_for_config config)
      ~checkpoint_messages ~initial_messages ~goal_blocks in
  validate ~checkpoint_messages:(checkpoint_messages agent_core_checkpoint)
    ~initial_messages:config.initial_messages ~goal_blocks

(* A projection owns which canonical messages become this request. Validate
   its actual wire result, without resolving or projecting a second time.
   History and wire share [content_block_with], so the same complete modality
   scan and capability predicate cover both, including nested tool results.
   A narrower request is validated as the request it would replace. *)
let validated_model_input_projection (config : config) =
  Option.map (fun project ->
    let caps = input_capabilities_for_config config in
    let label = provider_label config.provider_cfg in
    let open Result.Syntax in
    let validate request =
      let+ () = validate_content_blocks_against_capabilities
          ~provider_label:label caps (content_blocks_of_messages request) in
      request
    in
    fun messages ->
      let* (candidates : Agent_core.Agent.model_input_candidates) = project messages in
      let+ request = validate candidates.request in
      { Agent_core.Agent.request
      ; narrower =
          List.map (fun (narrow : Agent_core.Agent.narrower_model_input) refusal ->
              let* narrower = narrow refusal in
              match narrower with
              | None -> Ok None
              | Some request -> Result.map Option.some (validate request))
            candidates.narrower
      }) config.model_input_projection

(* capability-driven proactive runtime reroute. A pure decision from
   the turn's required input modalities and the candidate runtimes' declared
   capabilities — no I/O, no provider liveness (liveness-aware skipping is
   deferred to RFC-0260), so two identical turns reroute identically. The caller
   passes [candidates] in the order it wants them tried (the keeper driver: its
   lane) and resolves [assigned_caps]/[candidate caps] via
   [input_capabilities_for_config]. *)
(* ['target] is what a reroute names. The capability-level decision below names a
   runtime id ([string]); the keeper-dispatch decision names an already-resolved
   [Runtime_instance.t]. Keeping them one type but two instantiations means the dispatch
   path cannot be handed a decision it still has to look up: the runtime the
   decision selected is the runtime the caller dispatches to. The type is
   [private] in the .mli, so [Reroute] exists only where this module builds it —
   a reroute-to-self is not something another module can hand the driver. *)
type 'target reroute_decision =
  | No_reroute_needed
  | Reroute of { target : 'target; reason : string }
  | No_capable_runtime of { required : string list }

let reroute_reason (required_modalities : string list) =
  Printf.sprintf
    "assigned runtime lacks %s input"
    (String.concat "," required_modalities)

let decide_modality_reroute
    ~(assigned_caps : Llm_provider.Capabilities.capabilities)
    ~(required_modalities : string list)
    ~(candidates : (string * Llm_provider.Capabilities.capabilities) list) :
    string reroute_decision =
  if caps_admit_required_modalities assigned_caps required_modalities then
    No_reroute_needed
  else
    match
      List.find_opt
        (fun (_id, caps) ->
          caps_admit_required_modalities caps required_modalities)
        candidates
    with
    | Some (target, _caps) ->
        Reroute { target; reason = reroute_reason required_modalities }
    | None -> No_capable_runtime { required = required_modalities }

(* The eligible set is built by removing [assigned] first, and the reroute target
   is taken from that set — so the decision cannot name the runtime it is
   rerouting away from, and there is no id left over for a caller to re-resolve
   into some other runtime. The previous shape returned the winning id as a bare
   string and left [Runtime.get_runtime_by_id] to the driver, whose [None] arm
   silently kept the runtime that could not accept the turn. *)
let decide_modality_reroute_for_runtime_candidates ~(assigned : Runtime_instance.t)
    ~(candidates : Runtime_instance.t list)
    ?(checkpoint_messages = [])
    ?(initial_messages = [])
    (blocks : Agent_core.Types.content_block list) :
    Runtime_instance.t reroute_decision =
  let required_modalities =
    required_modalities_for_run_with_checkpoint ~checkpoint_messages
      ~initial_messages ~goal_blocks:blocks
  in
  if
    caps_admit_required_modalities
      (input_capabilities_of_runtime assigned)
      required_modalities
  then No_reroute_needed
  else
    let eligible =
      List.filter
        (fun (runtime : Runtime_instance.t) ->
          not (String.equal runtime.Runtime_instance.id assigned.Runtime_instance.id))
        candidates
    in
    match
      List.find_opt
        (fun (runtime : Runtime_instance.t) ->
          caps_admit_required_modalities
            (input_capabilities_of_runtime runtime)
            required_modalities)
        eligible
    with
    | Some target ->
        Reroute { target; reason = reroute_reason required_modalities }
    | None -> No_capable_runtime { required = required_modalities }

let select_agent_result ~checkpoint ~resume ~build =
  match checkpoint with
  | Some checkpoint -> resume checkpoint
  | None -> build ()

let stop_reason_of_cooperative_yield ~provider_turn_ordinal ~turns_used = function
  | Durable_stimulus_waiting ->
    Yielded_to_durable_stimulus { turns_used; provider_turn_ordinal }
  (* The provider loop yielded at AGENT_CORE's durable post-tool boundary because
     the typed reply effect already completed. This is successful completion,
     not a continuation checkpoint that should replay on the next cycle. *)
  | Terminal_tool_completed -> Completed { provider_turn_ordinal }
  (* The host closed the turn because the request it had just answered passed
     the binding's input limit. Its tool results and checkpoint are saved, as
     for a durable stimulus, but nothing is waiting: the next turn takes the
     work up. *)
  | Input_limit_passed { peak_tokens; input_limit } ->
    Rolled_over { turns_used; provider_turn_ordinal; peak_tokens; input_limit }
;;

let cooperative_boundary_callback
      ~probe_error
      ~yield_decision
      (probe : cooperative_yield_probe)
      (boundary : Agent_core.Agent.Advanced.tool_boundary)
  =
  match probe boundary with
  | Ok Continue -> Agent_core.Agent.Advanced.Continue
  | Ok (Yield reason) ->
    yield_decision := Some reason;
    Agent_core.Agent.Advanced.Yield
  | Error error ->
    probe_error := Some error;
    Agent_core.Agent.Advanced.Yield
;;

let prefer_cooperative_probe_error probe_error advanced_result =
  match probe_error with
  | Some error -> Error error
  | None -> advanced_result
;;

module For_testing = struct
  let capture_provider_attempts = capture_provider_attempts
  let transport_error_kind_of_exception = transport_error_kind_of_exception
  let decide_clock_for_idle = decide_clock_for_idle
  let required_modalities_of_content_blocks = required_modalities_of_content_blocks
  let content_blocks_for_run = content_blocks_for_run
  let required_modalities_of_messages = required_modalities_of_messages
  let required_modalities_for_run = required_modalities_for_run
  let required_modalities_for_run_with_checkpoint =
    required_modalities_for_run_with_checkpoint
  let caps_admit_required_modalities = caps_admit_required_modalities
  let validate_content_blocks_for_run_against_capabilities =
    validate_content_blocks_for_run_against_capabilities
  let validate_content_blocks_for_run_against_capabilities_with_checkpoint =
    validate_content_blocks_for_run_against_capabilities_with_checkpoint
  let validate_content_blocks_against_capabilities =
    validate_content_blocks_against_capabilities
  let apply_runtime_model_input_capabilities = apply_runtime_model_input_capabilities
  let select_agent_result = select_agent_result
  let stop_reason_of_cooperative_yield = stop_reason_of_cooperative_yield
end

(* ================================================================ *)
(* Internal: checkpoint persistence                                  *)
(* ================================================================ *)

let build_checkpoint =
  Runtime_agent_checkpoint.build_checkpoint

let partial_response_of_stop =
  Runtime_agent_checkpoint.partial_response_of_stop

(* ================================================================ *)
(* Build                                                             *)
(* ================================================================ *)

let build_agent
    ~(sw : Eio.Switch.t)
    ~(net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t)
    ~(config : config)
    ~wrap_transport
  : (Agent_core.Agent.t, Agent_core.Error.t) result =
  match
    resolve_clock_for_idle
      ~stream_idle_timeout_s:config.stream_idle_timeout_s
      ~first_event_timeout_s:config.first_event_timeout_s
  with
  | Error _ as e -> e
  | Ok clock ->
    let transport =
      wrap_transport
        (transport_for_provider ~sw ~net ?clock
           ?body_timeout_s:config.body_timeout_s ())
    in
    let config = {config with model_input_projection = validated_model_input_projection config} in
    Ok (Runtime_agent_context.create_agent ~net ~config ~transport ())

let build ~sw ~net ~config = build_agent ~sw ~net ~config ~wrap_transport:Fun.id

let dashboard_status_of_stop_reason = function
  | Completed _ -> Dashboard_agent_core_bridge.Success
  | Yielded_to_durable_stimulus _ ->
      Dashboard_agent_core_bridge.Cancelled { reason = "yielded_to_durable_stimulus" }
  | Rolled_over _ ->
      Dashboard_agent_core_bridge.Cancelled { reason = "rolled_over" }
  | InputRequired _ ->
      Dashboard_agent_core_bridge.Cancelled { reason = "input_required" }

let dashboard_error err =
  Dashboard_agent_core_bridge.Error { transient = Agent_core.Error.is_retryable err }

let record_dashboard_agent_core_response ~config ~run_duration_ms
    ~status (response : Agent_core.Types.api_response) =
  try
    (* Dashboard surface = external boundary; redact via SSOT. *)
    Dashboard_agent_core_bridge.record_response
      ~provider_id:
        (Boundary_redaction.to_string Boundary_redaction.runtime_provider_label)
      ~model_id:
        (Boundary_redaction.to_string Boundary_redaction.runtime_model_label)
      ~run_duration_ms ~status response
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Runtime_agent.warn
        "%s: dashboard agent record failed: %s"
        config.name (Printexc.to_string exn)

(* ================================================================ *)
(* Resume from checkpoint                                            *)
(* ================================================================ *)

(** Build an Agent.t from a checkpoint via [Agent.resume], overriding
    per-turn config values from the MASC config.

    The checkpoint provides: messages, turn_count, usage_stats.
    The MASC config provides: provider, model_id, system_prompt,
    temperature, tools, hooks, etc.

    @boundary-contract
    - MASC owns: per-turn config selection (model, temperature, tools,
      system_prompt), checkpoint field patching to align MASC intent with
      AGENT_CORE resume semantics.
    - AGENT_CORE owns: cumulative token/cost telemetry, turn_count tracking, and
      Agent.resume state restoration.
    - AGENT_CORE no longer enforces cost or cumulative-token budgets; cost is
      observe-only telemetry. *)
let resume_agent
    ~(sw : Eio.Switch.t)
    ~(net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t)
    ~(config : config)
    ~(checkpoint : Agent_core.Checkpoint.t)
    ~wrap_transport
  : (Agent_core.Agent.t, Agent_core.Error.t) result =
  match
    resolve_clock_for_idle
      ~stream_idle_timeout_s:config.stream_idle_timeout_s
      ~first_event_timeout_s:config.first_event_timeout_s
  with
  | Error _ as e -> e
  | Ok clock ->
    let transport =
      wrap_transport
        (transport_for_provider ~sw ~net ?clock
           ?body_timeout_s:config.body_timeout_s ())
    in
      let prepared_resume =
        Runtime_agent_context.prepare_resume ~config ~checkpoint
          ~transport:(Some transport)
      in
      Log.Runtime_agent.info
        "%s: resume checkpoint_turn_count=%d"
        config.name checkpoint.turn_count;
      (Agent_core.Agent.resume ~net ~media_store:config.media_store
           ~checkpoint:prepared_resume.patched_checkpoint
           ~tools:config.tools ?context:config.context
           ~context_fit_admission:prepared_resume.context_fit_admission
           ?model_input_projection:(validated_model_input_projection config)
           ?pre_dispatch_serialization_observer:
             config.pre_dispatch_serialization_observer
           ?serialization_executor:config.serialization_executor
           ~options:prepared_resume.options ~config:prepared_resume.agent_config
           ?checkpoint_sink:config.checkpoint_sink
           ())
      |> Result.map_error (fun error ->
        Agent_core.Error.Config (Agent_core.Error.InvalidConfig
          {field="checkpoint.reasoning_replay";
           detail=Agent_core.Agent_checkpoint.resume_error_to_string error}))

let resume_from_checkpoint ~sw ~net ~config ~checkpoint =
  resume_agent ~sw ~net ~config ~checkpoint ~wrap_transport:Fun.id

type classified_advanced_outcome =
  | Advanced_completed of Agent_core.Agent.Advanced.completed
  | Advanced_yielded of
      cooperative_yield_reason
      * Agent_core.Agent.Advanced.yielded
      * Agent_core.Types.api_response

let classify_advanced_outcome ~yield_reason ~boundary_response outcome =
  match outcome with
  | Agent_core.Agent.Advanced.Completed completion ->
    Ok (Advanced_completed completion)
  | Agent_core.Agent.Advanced.Terminal_tool_completed { receipt; provider_turn_ordinal; _ } ->
    (* The run ended because a terminal-contract tool completed its effect;
       the receipt's provider response is the completion payload — the same
       classification Agent Core's own lifecycle events apply. *)
    Ok (Advanced_completed { Agent_core.Agent.Advanced.response = receipt.Agent_core.Terminal_tool_receipt.response; provider_turn_ordinal })
  | Agent_core.Agent.Advanced.Yielded yielded ->
    (match yield_reason, boundary_response with
     | Some reason, Some response ->
       Ok (Advanced_yielded (reason, yielded, response))
     | None, _ ->
       Error
         (Agent_core.Error.Internal
            "cooperative yield returned without a typed decision")
     | Some _, None ->
       Error
         (Agent_core.Error.Internal
            "cooperative yield returned without its provider response"))

(* ================================================================ *)
(* Run                                                               *)
(* ================================================================ *)

let config_with_boundary_response_capture
      (config : config)
      response_ref
  =
  let capture =
    { Agent_core.Hooks.empty with
      after_turn =
        Some
          (function
            | Agent_core.Hooks.AfterTurn { response; _ }
            | Agent_core.Hooks.AfterRestoredTurn { response; _ } ->
              (* A turn restored after a restart yields at the same boundary
                 with the same provider response. *)
              response_ref := Some response;
              Agent_core.Hooks.Continue
            | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
            | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _
            | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
            | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
    }
  in
  let hooks =
    match config.hooks with
    | None -> capture
    | Some hooks -> Agent_core.Hooks.compose ~outer:hooks ~inner:capture
  in
  { config with hooks = Some hooks }
;;

(* [metadata] is stamped on the User message AGENT_CORE appends for [blocks]. *)
type run_input =
  | New_input of
      { blocks : Agent_core.Types.content_block list
      ; metadata : Agent_core.Types.metadata
      }
  | Continue_from_checkpoint

(* The runtime suspends on elicitation. Normalize that result once, while
   the agent span is still open, so finalization sees the same outcome. *)
let normalize_run_result = function
  | Ok success -> Ok success
  | Error (Agent_core.Error.Agent (Agent_core.Error.InputRequired request)) ->
    Ok (`Input_required request)
  | Error
      (( Agent_core.Error.Api _
       | Agent_core.Error.Provider _
       | Agent_core.Error.Agent
           ( Agent_core.Error.UnrecognizedStopReason _
           | Agent_core.Error.ToolRoundLimitExceeded _
           | Agent_core.Error.HookExecutionFailed _
           | Agent_core.Error.TerminalToolEffectFailed _
           | Agent_core.Error.TerminalToolDurabilityFailed _ )
       | Agent_core.Error.Mcp _
       | Agent_core.Error.Config _
       | Agent_core.Error.Serialization _
       | Agent_core.Error.Io _
       | Agent_core.Error.Orchestration _
       | Agent_core.Error.Media _
       | Agent_core.Error.Internal _
       | Agent_core.Error.Internal_carried _ ) as err) -> Error err
;;

let run_blocks_internal_in_scope
    ~(sw : Eio.Switch.t)
    ~(net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t)
    ~(config : config)
    ?agent_core_checkpoint
    ?(on_event : (Agent_core.Types.sse_event -> unit) option)
    ?(on_yield : (unit -> unit) option)
    ?(on_resume : (unit -> unit) option)
    ?(agent_ref : Agent_core.Agent.t option ref option)
    ?cooperative_yield_probe
    ?allow_model_retry
    ?model_retry_failover
    ?on_model_retry_attempt
    ~(execution_capture : execution_capture)
    ~(run_input : run_input)
    (goal_blocks : Agent_core.Types.content_block list)
  : (run_result, run_failure) result =
  match
    (match config.model_input_projection with
     | Some _ -> Ok ()
     | None -> validate_content_blocks_for_config
         ?agent_core_checkpoint ~config goal_blocks)
  with
  | Error err -> Error (run_failure_of_capture execution_capture err)
  | Ok () ->
  (* Agent Core preserves the observer across JSON-only provider calls and
     emits completed response events before tool-name admission. *)
  let boundary_response = ref None in
  let config =
    match cooperative_yield_probe with
    | None -> config
    | Some _ -> config_with_boundary_response_capture config boundary_response
  in
  let session_id = match config.session_id with
    | Some id -> id
    | None ->
      Printf.sprintf "%s-%d-%06x"
        config.name
        (int_of_float (Time_compat.now () *. 1000.0))
        (Hashtbl.hash (Unix.gettimeofday ()) land 0xFFFFFF)
  in
  let wrap_transport = capture_provider_attempts execution_capture in
  let agent_result =
    select_agent_result
      ~checkpoint:agent_core_checkpoint
      ~resume:(fun checkpoint ->
        resume_agent ~sw ~net ~config ~checkpoint ~wrap_transport)
      ~build:(fun () -> build_agent ~sw ~net ~config ~wrap_transport)
  in
  match agent_result with
  | Error e -> Error (run_failure_of_capture execution_capture e)
  | Ok agent ->
  (match agent_ref with Some r -> r := Some agent | None -> ());
  let run_started_at = Monotonic_deadline.start () in
  (try
    let result =
      (* The clock [resolve_clock_for_idle] accepted at build: one source. *)
      let clock = Eio_context.get_clock_opt () in
      Otel_genai.with_agent_run_span
        ~agent_name:config.name
        ~error_type:(fun error -> Some Agent_core.Error.(category_label (category error)))
        (fun () ->
          normalize_run_result @@
          let boundary_probe = cooperative_yield_probe in
          match boundary_probe with
            | None ->
              let api_strategy =
                match on_event with
                | None -> Agent_core.Agent.Sync
                | Some on_event ->
                  let on_telemetry =
                    Option.map
                      (fun bus -> Agent_core.Telemetry_bus.publish
                        (Agent_core.Telemetry_bus.of_event_bus bus))
                      (Agent_core.Agent.options agent).event_bus in
                  Agent_core.Agent.Stream { on_event; on_telemetry }
              in
              let on_tool_boundary _ = Agent_core.Agent.Advanced.Continue in
              let advanced = match run_input with
                | New_input { blocks; metadata = input_metadata } ->
                  Agent_core.Agent.Advanced.run_blocks ~sw ?clock
                    ?execution_store:config.execution_store ?on_yield ?on_resume
                    ~input_metadata ?allow_model_retry ?model_retry_failover ?on_model_retry_attempt ~api_strategy ~on_tool_boundary agent blocks
                | Continue_from_checkpoint ->
                  Agent_core.Agent.Advanced.continue ~sw ?clock
                    ?execution_store:config.execution_store ?on_yield ?on_resume
                    ~api_strategy ~on_tool_boundary agent
              in
              (match advanced with
               | Ok (Agent_core.Agent.Advanced.Completed completion) -> Ok (`Completed completion)
               | Ok (Agent_core.Agent.Advanced.Terminal_tool_completed completion) ->
                 Ok (`Completed { Agent_core.Agent.Advanced.response=completion.receipt.response;
                                  provider_turn_ordinal=completion.provider_turn_ordinal })
               | Ok (Agent_core.Agent.Advanced.Yielded _) ->
                 Error (Agent_core.Error.Internal
                   "checkpoint continuation yielded without a cooperative probe")
               | Error _ as error -> error)
            | Some probe ->
              let probe_error = ref None in
              let yield_decision = ref None in
              let on_tool_boundary =
                cooperative_boundary_callback ~probe_error ~yield_decision probe
              in
              let api_strategy =
                match on_event with
                | None -> Agent_core.Agent.Sync
                | Some on_event ->
                  let on_telemetry =
                    Option.map
                      (fun bus ->
                         Agent_core.Telemetry_bus.publish
                           (Agent_core.Telemetry_bus.of_event_bus bus))
                      (Agent_core.Agent.options agent).event_bus
                  in
                  Agent_core.Agent.Stream { on_event; on_telemetry }
              in
              let advanced_result =
                match run_input with
                | New_input { blocks = goal_blocks; metadata = input_metadata } ->
                  Agent_core.Agent.Advanced.run_blocks
                    ~sw
                    ?clock
                    ?execution_store:config.execution_store
                    ?on_yield
                    ?on_resume
                    ~input_metadata
                    ?allow_model_retry
                    ?model_retry_failover
                    ?on_model_retry_attempt
                    ~api_strategy
                    ~on_tool_boundary
                    agent
                    goal_blocks
                | Continue_from_checkpoint ->
                  Agent_core.Agent.Advanced.continue
                    ~sw
                    ?clock
                    ?execution_store:config.execution_store
                    ?on_yield
                    ?on_resume
                    ~api_strategy
                    ~on_tool_boundary
                    agent
              in
              (match
                 prefer_cooperative_probe_error !probe_error advanced_result
               with
               | Error e -> Error e
               | Ok outcome ->
                 (match
                    classify_advanced_outcome
                      ~yield_reason:!yield_decision
                      ~boundary_response:!boundary_response
                      outcome
                  with
                  | Error e -> Error e
                  | Ok (Advanced_completed response) -> Ok (`Completed response)
                  | Ok (Advanced_yielded (reason, yielded, response)) ->
                    Ok (`Yielded (reason, yielded, response)))))
    in
    let run_total_duration_ms = Monotonic_deadline.elapsed_ms run_started_at in
    let checkpoint =
      match result with
      | Ok (`Yielded (_, yielded, _)) ->
        Some
          { yielded.checkpoint with
            Agent_core.Checkpoint.session_id
          ; working_context =
              (match config.checkpoint_sidecar with
               | Some _ as sidecar -> sidecar
               | None -> yielded.checkpoint.working_context)
          }
      | Ok (`Completed _ | `Input_required _) | Error _ ->
        Some
          (build_checkpoint
             ~session_id
             ?checkpoint_sidecar:config.checkpoint_sidecar
             agent)
    in
    let turns = (Agent_core.Agent.state agent).turn_count in
    let trace_ref = Agent_core.Agent.last_raw_trace_run agent in
    let run_validation =
      match trace_ref with
      | Some ref_ ->
        (match Agent_core.Raw_trace_query.validate_run ref_ with
         | Ok v -> Some v
         | Error err ->
           Log.Runtime_agent.warn "run_validation failed: %s"
             (Agent_core.Error.to_string err);
           None)
      | None -> None
    in
    (match result with
    | Ok (`Completed { Agent_core.Agent.Advanced.response; provider_turn_ordinal }) ->
      record_dashboard_agent_core_response ~config
        ~run_duration_ms:run_total_duration_ms
        ~status:Dashboard_agent_core_bridge.Success response;
      let runtime_observation =
        completed_runtime_observation execution_capture config
          ~usage_scope:
            (if Option.is_some response.usage
             then Runtime_usage_scope.Per_request
             else Runtime_usage_scope.Usage_scope_unavailable)
      in
      Ok
        {
          response;
          checkpoint;
          cooperative_boundary = None;
          session_id;
          session_resumed = None;
          turns;
          trace_ref;
          run_validation;
          runtime_observation = Some runtime_observation;
          stop_reason = Completed { provider_turn_ordinal };
        }
    | Ok (`Yielded (decision, yielded, response)) ->
      let stop_reason =
        stop_reason_of_cooperative_yield
          ~provider_turn_ordinal:yielded.provider_turn_ordinal
          ~turns_used:yielded.turn
          decision
      in
      record_dashboard_agent_core_response
        ~config
        ~run_duration_ms:run_total_duration_ms
        ~status:(dashboard_status_of_stop_reason stop_reason)
        response;
      let runtime_observation =
        completed_runtime_observation execution_capture
          config
          ~usage_scope:
            (if Option.is_some response.usage
             then Runtime_usage_scope.Per_request
             else Runtime_usage_scope.Usage_scope_unavailable)
      in
      Ok
        { response
        ; checkpoint
        ; cooperative_boundary =
            Some { Agent_core.Agent.Advanced.turn = yielded.turn
                 ; checkpoint_stage = yielded.checkpoint_stage }
        ; session_id
        ; session_resumed = None
        ; turns = yielded.turn
        ; trace_ref
        ; run_validation
        ; runtime_observation = Some runtime_observation
        ; stop_reason
        }
    | Ok (`Input_required request) ->
      let stop_reason = InputRequired { turns_used = turns; request } in
      let partial_response =
        partial_response_of_stop ~session_id ~text:request.question
      in
      record_dashboard_agent_core_response
        ~config
        ~run_duration_ms:run_total_duration_ms
        ~status:(dashboard_status_of_stop_reason stop_reason)
        partial_response;
      Log.Runtime_agent.info
        "%s: typed input required request_id=%s turns=%d"
        config.name
        request.request_id
        turns;
      let runtime_observation =
        completed_runtime_observation execution_capture
          config
          ~usage_scope:Runtime_usage_scope.Usage_scope_unavailable
      in
      Ok
        { response = partial_response
        ; checkpoint
        ; cooperative_boundary = None
        ; session_id
        ; session_resumed = None
        ; turns
        ; trace_ref
        ; run_validation
        ; runtime_observation = Some runtime_observation
        ; stop_reason
        }
    | Error err ->
      let detail = Agent_core.Error.to_string err in
      let error_response =
        partial_response_of_stop ~session_id ~text:detail
      in
      record_dashboard_agent_core_response ~config
        ~run_duration_ms:run_total_duration_ms
        ~status:(dashboard_error err)
        error_response;
      (* Demoted from WARN to DEBUG (task-239): this fires once per runtime,
         but a runtime caller (Keeper_turn_driver.run_named) retries on the
         next provider.  Emitting WARN/ERROR here creates noise on
         recovered runtimes.  The runtime layer logs [runtime-fallback] at
         INFO when it retries and emits ERROR only on full exhaustion. *)
      Log.Runtime_agent.debug "agent errored: %s" detail;
      Error (run_failure_of_capture execution_capture err))
  with
  | Eio.Cancel.Cancelled _ as exn ->
    (* The turn was cancelled: no run error will close a cut-off request. *)
    let bt = Printexc.get_raw_backtrace () in
    settle_cancelled_attempts execution_capture;
    Printexc.raise_with_backtrace exn bt
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn ->
    let bt = Printexc.get_raw_backtrace () in
    settle_cancelled_attempts execution_capture;
    Printexc.raise_with_backtrace exn bt
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    let bt = Printexc.get_backtrace () in
    let detail =
      Printf.sprintf "execution exception: %s" (Printexc.to_string exn)
    in
    let error_response =
      partial_response_of_stop ~session_id ~text:detail
    in
    let typed_internal_error =
      Keeper_internal_error.Internal_unhandled_exception
        { site = Keeper_internal_error.runtime_runner_execute_site
        ; exn_repr = Printexc.to_string exn
        ; transport_error_kind = transport_error_kind_of_exception exn
        }
    in
    let err = Keeper_internal_error.core_error_of_masc_internal_error typed_internal_error in
    record_dashboard_agent_core_response ~config
      ~run_duration_ms:(Monotonic_deadline.elapsed_ms run_started_at)
      ~status:(dashboard_error err) error_response;
    Log.Runtime_agent.error "%s: execution exception: %s\nBacktrace: %s"
      config.name (Printexc.to_string exn) bt;
    Error (run_failure_of_capture execution_capture err))

let run_blocks_internal ~sw ~net ~(config : config) ?agent_core_checkpoint ?on_event
    ?on_yield ?on_resume ?agent_ref ?cooperative_yield_probe ?allow_model_retry ?model_retry_failover ?on_model_retry_attempt ~execution_capture
    ~run_input goal_blocks =
  Runtime_response_identity_scope.with_scope ~actor:config.execution_actor
    ~runtime_id:(runtime_id_of_config config) ~provider_id:config.provider_cfg.provider_id
    (fun ~hooks:identity_hooks ~wrap_tool ->
      let hooks = match config.hooks with
        | None -> identity_hooks
        | Some hooks -> Agent_core.Hooks.compose ~outer:identity_hooks ~inner:hooks in
      let config = { config with hooks = Some hooks; tools = List.map wrap_tool config.tools } in
      run_blocks_internal_in_scope ~sw ~net ~config ?agent_core_checkpoint ?on_event
        ?on_yield ?on_resume ?agent_ref ?cooperative_yield_probe ?allow_model_retry ?model_retry_failover ?on_model_retry_attempt ~execution_capture
        ~run_input goal_blocks)

let run_blocks
    ~sw
    ~net
    ~config
    ?agent_core_checkpoint
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?cooperative_yield_probe
    ?allow_model_retry
    ?model_retry_failover
    ?on_model_retry_attempt
    ?(input_metadata = [])
    ~execution_capture
    goal_blocks
  =
  run_blocks_internal
    ~sw
    ~net
    ~config
    ?agent_core_checkpoint
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?cooperative_yield_probe
    ?allow_model_retry
    ?model_retry_failover
    ?on_model_retry_attempt
    ~execution_capture
    ~run_input:(New_input { blocks = goal_blocks; metadata = input_metadata })
    goal_blocks

let continue_from_checkpoint
    ~sw
    ~net
    ~config
    ~checkpoint
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?cooperative_yield_probe
    ~execution_capture
    ()
  =
  run_blocks_internal
    ~sw
    ~net
    ~config
    ~agent_core_checkpoint:checkpoint
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?cooperative_yield_probe
    ~execution_capture
    ~run_input:Continue_from_checkpoint
    []

let run
    ~(sw : Eio.Switch.t)
    ~(net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t)
    ~(config : config)
    ?agent_core_checkpoint
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?cooperative_yield_probe
    ?input_metadata
    ~execution_capture
    (goal : string)
  : (run_result, run_failure) result =
  run_blocks ~sw ~net ~config ?agent_core_checkpoint ?on_event ?on_yield ?on_resume
    ?agent_ref ?cooperative_yield_probe ?input_metadata ~execution_capture
    [Agent_core.Types.Text goal]
