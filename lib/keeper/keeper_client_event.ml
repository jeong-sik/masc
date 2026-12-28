type t =
  | Provider_retry of Runtime_claude_api_retry.t
  | Native_tool_progress of
      { block_index : int
      ; tool_call_id : string option
      ; progress : Runtime_native_tools.progress
      }
  | Native_tool_completion of
      { block_index : int
      ; tool_call_id : string option
      ; completion : Runtime_native_tools.completion
      }
  | Tool_result of
      { block_index : int
      ; tool_call_id : string
      ; execution_id : Ids.Execution_id.t
      }
