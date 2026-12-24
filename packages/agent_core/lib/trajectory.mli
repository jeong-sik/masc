(** Trajectory — structured agent execution trace.

    Bridges AGENT_CORE {!Raw_trace} records into a higher-level execution model
    inspired by Deep Agents Harbor evaluation framework.

    @stability Evolving
    @since 0.93.1 *)

(** {1 Tool Call} *)

(** [tool_use_id = None] means the raw trace did not carry a non-empty
    correlation identity. Such records are never paired by position or a
    manufactured sentinel. *)

type tool_call =
  { tool_use_id : string option
  ; source_seq : int option
    (** Exact raw-trace start record sequence. None for an unmatched finish or a
        trajectory without a raw-trace source; never inferred from time or id. *)
  ; tool_name : string
  ; tool_input : Yojson.Safe.t
  ; tool_result : string option
  ; is_error : bool
  ; started_at : float
  ; finished_at : float option
  }

(** {1 Step} *)

type step =
  | Think of
      { content : string
      ; ts : float
      }
  | Act of
      { tool_call : tool_call
      ; ts : float
      }
  | Observe of
      { content : string
      ; ts : float
      }
  | Respond of
      { content : string
      ; ts : float
      }

(** {1 Trajectory} *)

type trajectory =
  { agent_name : string
  ; model : string
  ; prompt : string
  ; steps : step list
  ; started_at : float
  ; finished_at : float option
  ; success : bool
  ; error : string option
  }

(** {1 Construction} *)

(** Build trajectory from raw trace records. Pairs tool-start/finish
    events only by their complete [(tool_use_id, tool_turn, tool_planned_index)]
    invocation coordinates. Missing coordinates, ambiguous starts, and finishes
    preceding their start remain unpaired; provider IDs alone do not identify an
    invocation. Classifies assistant blocks into Think/Respond steps,
    and generates Observe steps from tool results. *)
val of_raw_trace_records : Raw_trace.record list -> trajectory
