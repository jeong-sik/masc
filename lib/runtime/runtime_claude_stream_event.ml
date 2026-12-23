type content_block =
  | Partial_block of { message_id : string; index : int }
  | Assistant_block of { uuid : string; ordinal : int }

type content_channel = Text_content | Thinking_content

type complete_child_content =
  { invocation : Runtime_claude_input_attribution.ticket
  ; observation_id : string
  ; parent_tool_use_id : string
  ; parent_occurrence : Runtime_claude_native_work.native_agent_parent_witness option
  ; message_id : string option
  ; model : string
  ; block : content_block
  ; channel : content_channel
  ; text : string
  }

type complete_content_scope =
  | Root_model_content
  | Child_model_content of { parent_tool_use_id : string; observation_id : string }
  | Diagnostic_content

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
  | Thinking_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
  | Child_content_observed of complete_child_content
  | Content_block_stopped of { block : content_block; channel : content_channel }
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of
      { identity : Runtime_native_tools.action_identity
      ; progress : Runtime_native_tools.progress
      }
  | Native_task_observed of Runtime_claude_native_work.native_task_observation
  | Usage_windows_reported of Runtime_provider_usage_window.report
  | Provider_retry_observed of Runtime_claude_api_retry.t
  | Conversation_compacted
  | Usage_reported of
      { session_id : string
      ; turn_id : string
      ; model : string
      ; usage : Runtime_claude_turn.turn_usage
      }
  | Turn_finished of { text : string }

let emit_stream_event on_stream_event event =
  match on_stream_event with
  | None -> ()
  | Some emit ->
    (try emit event with
     | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Runtime_agent.warn
         "Claude Code stream callback raised (error=%s)"
         (Printexc.to_string exn))
;;
