(** Follows a running turn to its end, telling the host what happens on the way. *)

type outcome =
  { text : string
        (** The reply. Empty when the turn did something and said nothing that can
            be one. *)
  ; media_outputs : Runtime_codex_turn.media_output list
  ; usage : Runtime_codex_turn.turn_usage option
  ; model_context_window : int option
        (** From the newest usage frame that names one. *)
  }

(** The host runs the turn's dynamic tools beside this. Both write
    [tool_effect_attempted]: here it becomes [true] when Codex starts or ends a
    tool of its own. *)
val follow
  :  Runtime_codex_wire.io
  -> turn:Runtime_codex_notification.turn
  -> model:string
  -> tool_call_count:int ref
  -> tool_effect_attempted:bool ref
  -> on_stream_event:(Runtime_codex_turn.stream_event -> unit) option
  -> (outcome, Runtime_codex_error.error) result
