(** What an official client reports of its own run, beside the content it
    streams. None of these is model content. *)

type t =
  | Provider_retry of Runtime_claude_api_retry.t
      (** The client's session asks its provider again. *)
  | Child_content of Keeper_claude_task_binding.child_observation
      (** The complete body of a native child, or why its parent is unknown. It
          stays out of the turn's own content and usage. The text is the
          client's own, with no secret redacted: whoever shows or stores it
          redacts it first. *)
  | Native_task of Keeper_claude_task_binding.bound
      (** A native task, bound to the input that started it. It can arrive
          after the call that spawned it closed. *)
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
      (** The client's own tool ended, at the block that opened it. It names no
          MASC execution. *)
  | Tool_result of
      { block_index : int
      ; tool_call_id : string
      ; execution_id : Ids.Execution_id.t
      }
      (** A MASC tool the client called is in the tool log. The block was bound
          to its execution before the tool ran. *)
