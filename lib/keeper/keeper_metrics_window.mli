(** The window of a Keeper's newest metrics rows, read as typed turn points and
    counters. The dashboard route renders it as JSON and the GraphQL field
    answers it, so both count the same rows and refuse the same store.

    Only rows carrying {!Keeper_metrics_record}'s current discriminator are
    decoded. A Turn row enters the window when it carries [ts_unix], a
    non-empty [trace_id], [latency_ms], [tool_call_count], [tools_used], a
    decodable work kind and a known [channel]. A Heartbeat row raises the
    heartbeat counter only. *)

(** One accepted Turn row. [usage], [prompt_fingerprint], [prompt],
    [ctx_composition], [runtime] and [inference_telemetry] are carried as the
    row wrote them for the dashboard chart; [inference_telemetry] has been
    through {!Keeper_hooks_agent_core.redact_inference_telemetry_json}. *)
type turn_point =
  { ts_unix : float
  ; trace_id : string
  ; channel : Keeper_world_observation.keeper_cycle_channel
  ; message_count : int option
  ; usage : Yojson.Safe.t
  ; latency_ms : int
  ; cost_usd : float option
  ; prompt_fingerprint : Yojson.Safe.t
  ; prompt : Yojson.Safe.t
  ; ctx_composition : Yojson.Safe.t
  ; runtime : Yojson.Safe.t
  ; work_kind : string
  ; tool_call_count : int
  ; tools_used : string list
  ; inference_telemetry : Yojson.Safe.t
  }

type summary =
  { sample_points : int  (** Accepted Turn rows and Heartbeat rows. *)
  ; turn_points : int  (** Turn rows on the reactive channel. *)
  ; heartbeat_points : int
  ; proactive_points : int  (** Turn rows on an autonomous channel. *)
  ; tool_call_count : int
  ; top_work_kinds : (string * int) list
        (** The five most counted, most first, a tie by name. *)
  ; top_tools : (string * int) list  (** As [top_work_kinds]. *)
  }

type t =
  { series : turn_point list  (** Oldest first, as the store lists rows. *)
  ; summary : summary
  }

val of_rows : Yojson.Safe.t list -> t
(** The window of rows already parsed from the store, oldest first. *)

type read =
  { window : t
  ; scanned_rows : int  (** Rows the store handed back, parsed or not. *)
  ; skipped_rows : int
        (** [scanned_rows] less [window.summary.sample_points]: malformed and
            retired rows stay visible instead of looking like an empty
            history. *)
  }

type read_failure =
  | Store_unavailable of string
  | Projection_disagrees
      (** The window counted more accepted rows than the store handed back. *)

val read : Workspace.config -> keeper_name:string -> (read, read_failure) result
(** Reads the newest {!Keeper_status_metrics.recent_metrics_row_count} rows of
    the Keeper's metrics store. The window is fixed: a caller cannot widen it.
    Blocks on disk: run it on the I/O pool. *)
