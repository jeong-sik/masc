type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

(* The per-turn counts the app-server reports on thread/tokenUsage/updated,
   its [last] breakdown. OpenAI counting: [input_tokens] already includes the
   cached prefix and [output_tokens] already includes reasoning, the same
   reading Backend_openai_parse makes of the API wire.
   [cache_write_input_tokens] is [None] when the breakdown has no
   [cacheWriteInputTokens]: rust-v0.150.0 and later write it on every
   breakdown, an older app-server does not report cache writes. *)
type token_usage =
  { input_tokens : int
  ; cached_input_tokens : int
  ; cache_write_input_tokens : int option
  ; output_tokens : int
  ; reasoning_output_tokens : int
  ; total_tokens : int
  }

type last_usage =
  | Request_usage of token_usage
  | Context_estimate of { estimated_tokens : int }

type frame_usage =
  | Counted of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Context_window_filled of { context_window : int }

type request_frame = { request : token_usage; cumulative : token_usage }
type opening = { first : request_frame; next_distinct : request_frame option }

type turn_usage =
  | Thread_count of
      { last : last_usage
      ; thread_total : token_usage
      ; opening : opening option
      }
  | Thread_count_replaced

(* Both zero-count shapes are the whole breakdown Codex writes by name
   (rust-v0.156.1): [TokenUsage { total_tokens: n, ..TokenUsage::default() }]
   in recompute_token_usage for [last] and in fill_to_context_window for
   [total]. A response's counts always carry input, so a breakdown with no
   counts but a total is one of those two and never a request. Measured
   2026-09-25 over 29,088 Keeper and interactive frames: 266 estimates and
   332 fills, each fill its thread's final frame. *)
let only_total_tokens (usage : token_usage) =
  usage.input_tokens = 0
  && usage.cached_input_tokens = 0
  && (match usage.cache_write_input_tokens with
      | None | Some 0 -> true
      | Some _ -> false)
  && usage.output_tokens = 0
  && usage.reasoning_output_tokens = 0
  && usage.total_tokens > 0
;;

let frame_usage_of_breakdowns ~last ~thread_total =
  if only_total_tokens thread_total
  then Context_window_filled { context_window = thread_total.total_tokens }
  else
    let last =
      if only_total_tokens last
      then Context_estimate { estimated_tokens = last.total_tokens }
      else Request_usage last
    in
    Counted { last; thread_total }
;;

let same_counter (a : token_usage) (b : token_usage) =
  a.input_tokens = b.input_tokens
  && a.cached_input_tokens = b.cached_input_tokens
  && a.output_tokens = b.output_tokens
  && a.cache_write_input_tokens = b.cache_write_input_tokens
;;

(* The first measured frame can be the previous turn's usage replayed
   before the first response. Keep just the first change after that possible
   cursor. The resolved starting count is known only at settlement. *)
let observe_opening prior last cumulative =
  match prior, last with
  | Some { next_distinct = Some _; _ }, _ | _, Context_estimate _ -> prior
  | _, Request_usage request when request.input_tokens = 0 -> prior
  | None, Request_usage request ->
    Some { first = { request; cumulative }; next_distinct = None }
  | Some ({ first; next_distinct = None } as opening), Request_usage request ->
    if same_counter cumulative first.cumulative
    then prior
    else Some { opening with next_distinct = Some { request; cumulative } }
;;

(* A fill replaces the running count for the rest of the turn: a count read
   after it starts from zero again, so it cannot stand for the turn. *)
let fold_turn_usage ?(after_model_output = true) seen frame =
  let opening_after_output opening last thread_total =
    if after_model_output then observe_opening opening last thread_total else opening
  in
  match seen, frame with
  | Some Thread_count_replaced, (Counted _ | Context_window_filled _)
  | (None | Some (Thread_count _)), Context_window_filled _ -> Thread_count_replaced
  | Some (Thread_count { opening; thread_total = previous; _ }), Counted { last; thread_total } ->
    let opening =
      if same_counter previous thread_total then opening
      else opening_after_output opening last thread_total
    in
    Thread_count { last; thread_total; opening }
  | None, Counted { last; thread_total } ->
    Thread_count { last; thread_total; opening = opening_after_output None last thread_total }
;;

type media_output =
  { item_id : string
  ; mime_type : string
  ; data_bytes : string
  ; revised_prompt : string option
  }

type turn_result =
  { thread_id : string
  ; turn_id : string
  ; model : string
  ; text : string
  ; media_outputs : media_output list
  ; dynamic_tool_calls : int
  ; subscription : Runtime_codex_config.subscription
  ; user_agent : string option
  ; resumed : bool
  ; usage : turn_usage option
    (* The turn's thread/tokenUsage/updated frames, folded; [None] when none
       arrived before turn/completed. *)
  ; model_context_window : int option
  }

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

type elicitation_mode = Form | Openai_form | Url

type elicitation_cancel_reason = Host_input_unavailable

type reasoning_part = Summary of int | Content of int

type text_completion_source = Item_content | Adopted_anonymous_content

type undelivered_tool_result =
  { thread_id : string
  ; turn_id : string
  ; call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : Yojson.Safe.t
  }

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { item_id : string option
      ; delta : string
      }
  | Thinking_delta of
      { item_id : string
      ; part : reasoning_part
      ; delta : string
      }
  | Text_completed of { item_id : string option; source : text_completion_source }
  | Thinking_completed of { item_id : string; part : reasoning_part }
  | Media_output of media_output
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Tool_delivery_closed of { pending_tool_calls : int }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of { item_id : string; progress : Runtime_native_tools.progress }
  | Compaction_observed
  | Elicitation_cancelled of
      { server_name : string
      ; mode : elicitation_mode
      ; reason : elicitation_cancel_reason
      }
  | Usage_windows_reported of Runtime_provider_usage_window.report
  | Usage_reported of
      { thread_id : string
      ; turn_id : string
      ; model : string
      ; frame : frame_usage
      }
  | Turn_finished of { text : string }

let emit_stream_event on_stream_event event =
  match on_stream_event with
  | None -> ()
  | Some callback ->
    (try callback event with
     | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Runtime_agent.warn
         "Codex app-server stream callback raised: %s"
         (Printexc.to_string exn))

type history_role =
  | User
  | Assistant
  | Developer

type history_message =
  { role : history_role
  ; text : string
  }

let history_bytes messages =
  List.fold_left (fun acc message -> acc + String.length message.text) 0 messages
;;

let dynamic_tool_bytes = Runtime_official_client_tool.dynamic_tool_bytes

(* Match Codex UserInput::Text.text.chars().count(), not UTF-8 bytes or
   grapheme clusters. Source: openai/codex 8f2c15c39871c0698cd76a22ae239d36f7e8c9b8,
   codex-rs/app-server-protocol/src/protocol/v2/turn.rs, text_char_count.
   Our turn/start sends one text input containing exactly [prompt]. *)
let prompt_char_count prompt =
  match Llm_provider.Utf8_sanitize.codepoint_count prompt with
  | Some n -> Ok n
  | None -> Error "Codex prompt contains malformed UTF-8"
;;
