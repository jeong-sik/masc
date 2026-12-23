(** Reads a running turn to its end: text, reasoning, usage, media, and the result or the error that ends it. *)

val terminal_http_status : message:string -> (string * Yojson.Safe.t) list -> int option

type streamed_texts =
  { buffers : (string option, Buffer.t) Hashtbl.t
  ; reasoning_buffers : (string * Runtime_codex_turn.reasoning_part, Buffer.t) Hashtbl.t
  ; completed_texts : (string, unit) Hashtbl.t
  ; completed_reasoning : (string * Runtime_codex_turn.reasoning_part, unit) Hashtbl.t
  ; completed_reasoning_items : (string, unit) Hashtbl.t
  ; native_items : (string, Runtime_codex_item.item_kind) Hashtbl.t
      (* Native start/completion lifetime. *)
  ; declared_phases : (string, Runtime_codex_item.message_phase) Hashtbl.t
      (* The phase [item/started] declared for an agent message, read while
         the message has not completed. *)
  ; mutable current_item : string option
  ; mutable unfinished_messages : string option list
      (* Agent messages that streamed since the last completed agent message,
         newest delta first. A completed message empties it, so a message
         that streamed before a later completion and never completed itself
         is not read as the reply. *)
  ; mutable assistant_message_completed : bool
  ; seen_media_item_ids : (string, unit) Hashtbl.t
  ; mutable next_synth_media_idx : int
  ; mutable media_outputs_rev : Runtime_codex_turn.media_output list
  }

val await_turn_terminal : Runtime_codex_wire.io -> terminal_tools_closed:'a -> tools:'b -> tool_call_count:int ref -> tool_effect_attempted:bool ref -> model_context_window:int option ref -> thread_id:String.t -> turn_id:String.t -> model:string -> seen_final:string option -> seen_fallback:string option -> seen_usage:Runtime_codex_turn.turn_usage option -> streamed_texts:streamed_texts -> on_stream_event:(Runtime_codex_turn.stream_event -> unit) option -> (string * Runtime_codex_turn.turn_usage option, Runtime_codex_error.error) result
