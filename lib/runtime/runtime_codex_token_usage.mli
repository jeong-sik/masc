(** The counts of a [thread/tokenUsage/updated] frame. *)

type t =
  { counted : Runtime_codex_turn.frame_usage
  ; context_window : int option
        (** The window of the model, when the frame names one. *)
  }

(** Reads the frame's [tokenUsage]. Both [last] and [total] must report
    cache partitions within their inclusive inputs. An impossible partition
    refuses the whole frame, even when the two cache counts would overflow. *)
val of_json : stage:string -> Yojson.Safe.t -> (t, Runtime_codex_error.error) result
