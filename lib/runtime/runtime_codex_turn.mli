(** What goes into a Codex turn and what comes back: images, tools, history, token usage, media and result. *)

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

(* What a frame's [last] breakdown is. Codex writes it two ways
   (rust-v0.156.1): after a response, that request's counts, whose
   [total_tokens] is [input_tokens + output_tokens]; after a compaction
   replaces the history, recompute_token_usage writes an estimate of the
   context the new history occupies as [total_tokens] with every other count
   zero. *)
type last_usage =
  | Request_usage of token_usage
  | Context_estimate of { estimated_tokens : int }

(* One thread/tokenUsage/updated frame. [Counted] is the ordinary frame:
   [last] and [thread_total], the thread's running count. [Context_window_filled]
   is the frame Codex sends when a request overflows the context window: its
   running count becomes zero counts with the window size as [total_tokens]
   (fill_to_context_window) and the turn fails right after. The count before
   it is the thread's last real count. *)
type frame_usage =
  | Counted of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Context_window_filled of { context_window : int }

type request_frame = { request : token_usage; cumulative : token_usage }
type opening = { first : request_frame; next_distinct : request_frame option }
(** The first positive-input request and the next measured frame whose
    input, read, write or output counter differs. Only the Keeper knows whether the first
    counter is the starting cursor echoed back. A further increase cannot
    be the opening request under either interpretation. *)

(* A turn's frames, folded. [Thread_count] holds the newest [last] and the
   thread's running count, from which the turn's spend is resolved against
   the previous count of the same thread. [Thread_count_replaced] says a
   context-window fill replaced the running count during the turn: a count
   read after it starts again from zero, so no one count measures the turn. *)
type turn_usage =
  | Thread_count of
      { last : last_usage
      ; thread_total : token_usage
      ; opening : opening option
      }
  | Thread_count_replaced

val frame_usage_of_breakdowns : last:token_usage -> thread_total:token_usage -> frame_usage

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
    (** Decoded image payloads emitted by [imageGeneration] items during the turn. *)
  ; dynamic_tool_calls : int
  ; subscription : Runtime_codex_config.subscription
  ; user_agent : string option
  ; resumed : bool
  ; usage : turn_usage option
    (* The turn's thread/tokenUsage/updated frames, folded; [None] when none
       arrived before turn/completed. *)
  ; model_context_window : int option
    (* The model window the newest of those frames named
       ([tokenUsage.modelContextWindow]), apart from MASC's own shaping
       ceiling; [None] when none named one. The context that window holds is
       the newest [last]: its [input_tokens + output_tokens], or the
       estimate after a compaction. Never the thread's cumulative total. *)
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

type undelivered_tool_result =
  { thread_id : string
  ; turn_id : string
  ; call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : Yojson.Safe.t
  }
(** A settled host result whose vendor turn ended before delivery. The
    response retains success/failure and the exact projected content. *)

type elicitation_mode = Form | Openai_form | Url

type elicitation_cancel_reason = Host_input_unavailable

type reasoning_part = Summary of int | Content of int

type text_completion_source = Item_content | Adopted_anonymous_content

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { item_id : string option
      ; delta : string
      }
      (** One [item/agentMessage/delta]. [item_id] is its [itemId], the
          agentMessage item the piece belongs to, so a reader can tell two
          assistant messages of one turn apart. [None] when the frame omits
          it or sends it blank; the delta still streams (#28010). *)
  | Thinking_delta of
      { item_id : string
      ; part : reasoning_part
      ; delta : string
      }
      (** Provider-exposed reasoning text, identified by item and summary/content
          part. Completed items contribute only the suffix not already streamed. *)
  | Text_completed of { item_id : string option; source : text_completion_source }
  | Thinking_completed of { item_id : string; part : reasoning_part }
  | Media_output of media_output
      (** Decoded image payload emitted when a Codex [imageGeneration] item completes. *)
      (** The matching model item/part completed, after its final missing
          suffix. [Adopted_anonymous_content] means the runtime reconciled an
          unnamed prefix against the completed item's text. Only that source
          may bind an unnamed adapter block to this completed item.
          A tool completion never produces these boundaries. *)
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
      (** An active turn's [contextCompaction] item completed. Previously
          delivered context may have been replaced, independently of usage
          notifications. This is not a native tool effect. *)
  | Elicitation_cancelled of
      { server_name : string
      ; mode : elicitation_mode
      ; reason : elicitation_cancel_reason
      }
  | Usage_windows_reported of Runtime_provider_usage_window.report
      (** The windows an [account/rateLimits/updated] notification reported.
          {!Runtime_codex_app_server.run_turn} records them for the account
          before the host hears of them. *)
  | Usage_reported of
      { thread_id : string
      ; turn_id : string
      ; model : string
      ; frame : frame_usage
      }
      (** One [thread/tokenUsage/updated] frame for this turn, parsed: its
          [total] breakdown is the running count of [thread_id], or the
          fill that replaced it. A frame is not one
          response; the app-server repeats it on rate-limit updates,
          refusals and retries, and a repeat carries the same count. Emitted
          when the frame is read, before the turn's outcome is known, so a
          turn that ends in an error still reports its count.

          The count is the app-server's, with its gaps (rust-v0.156.1): a
          context-window overflow replaces it with zero counts and the
          window size as [total_tokens] (fill_to_context_window), after
          which it counts up from zero; remote compaction spend never enters
          it; and a response whose frame was not persisted before the
          process stopped is not in any later count. *)
  | Turn_finished of { text : string }

type history_role =
  | User
  | Assistant
  | Developer

type history_message =
  { role : history_role
  ; text : string
  }

val history_bytes : history_message list -> int
(** Bytes the history occupies on the wire. On a [Start] this is what
    [thread/inject_items] carries into the new thread; on a [Resume] the thread
    already holds it. Bytes this process sends, not provider tokens. *)

val dynamic_tool_bytes : dynamic_tool list -> int
(** Bytes the tool declarations occupy in [thread/start]'s [dynamicTools]. Sums
    each name, description, and serialized input schema; the protocol wrapper
    keys are excluded because they are fixed per tool. *)

val prompt_char_count : string -> (int, string) result
(** Count Unicode scalar values in the exact submitted prompt, matching Codex's
    input character unit. Reject malformed UTF-8; do not normalize text or count
    JSON escaping. The caller supplies the final prompt including any suffix. *)

val fold_turn_usage : ?after_model_output:bool -> turn_usage option -> frame_usage -> turn_usage

val emit_stream_event : ('a -> unit) option -> 'a -> unit
