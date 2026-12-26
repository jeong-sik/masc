(** The counts of a [thread/tokenUsage/updated] frame. *)

type t =
  { counted : Runtime_codex_turn.frame_usage
  ; context_window : int option
        (** The window of the model, when the frame names one. *)
  }

(** Reads the frame's [tokenUsage]. Counts that cannot be true refuse it whole. *)
val of_json : stage:string -> Yojson.Safe.t -> (t, Runtime_codex_error.error) result
