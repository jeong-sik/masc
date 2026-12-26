(** What a notification of the app-server says about the turn that is awaited.

    Reading one decides whose it is and whether it is well formed. What it does
    to the turn is up to {!Runtime_codex_turn_stream}. *)

type turn =
  { thread_id : string
  ; turn_id : string
  }

(** What a completed item gives the turn beyond the end of a tool. *)
type content =
  | Message of Runtime_codex_item.agent_message
  | Reasoning of
      { item_id : string
      ; parts : (Runtime_codex_turn.reasoning_part * string) list
      }
  | Image of Runtime_codex_turn.media_output
  | Compaction
  | No_content

type progress =
  | Message_piece of
      { item_id : string option
      ; delta : string
      }
      (** May leave out its message, and may be empty. *)
  | Reasoning_piece of
      { item_id : string
      ; part : Runtime_codex_turn.reasoning_part
      ; delta : string
      }
  | Command_output of
      { item_id : string option
      ; byte_count : int
      }
  | Mcp_message of
      { item_id : string option
      ; message : string
      }
  | Message_started of
      { item_id : string
      ; phase : Runtime_codex_item.message_phase
      }
  | Tool_started of
      { kind : Runtime_codex_item.item_kind
      ; tool : Runtime_codex_item.tool_item
      }
  | Item_completed of
      { content : content
      ; tool :
          (Runtime_codex_item.tool_item * Runtime_native_tools.completion) option
      }
  | Usage of Runtime_codex_token_usage.t
  | Usage_windows of
      ( Runtime_provider_usage_window.report
        , Runtime_provider_usage_window.decode_error )
        result
      (** The windows of the whole account. *)

type ending =
  | Completed of
      { messages : Runtime_codex_item.agent_message list
      ; images : Runtime_codex_turn.media_output list
      }
  | Failed of Runtime_codex_turn_failure.t
  | Interrupted

type t =
  | Progress of progress
  | Ending of ending
  | Nothing_new
      (** Among these is every method this client does not know: the protocol may
          grow without failing a turn. *)

(** An [Error] is a notification that is malformed, or that names another turn
    where only the awaited one can be meant. *)
val read
  :  turn
  -> method_:string
  -> Yojson.Safe.t
  -> (t, Runtime_codex_error.error) result
