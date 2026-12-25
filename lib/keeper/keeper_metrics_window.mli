(** The window of a Keeper's newest metrics rows, read as typed turn points and
    counters. The GraphQL field [Query.keeperMetrics] answers it.

    Only rows carrying {!Keeper_metrics_record}'s current discriminator are
    decoded. A Turn row enters the window when it carries [ts_unix], a
    non-empty [trace_id], [latency_ms], [tool_call_count], [tools_used], a
    decodable work kind and a known [channel]. A Heartbeat row raises the
    heartbeat counter only. *)

(** One accepted Turn row. *)
type turn_point =
  { ts_unix : float
  ; trace_id : string
  ; channel : Keeper_world_observation.keeper_cycle_channel
  ; message_count : int option
  ; latency_ms : int
  ; cost_usd : float option
  ; work_kind : string
  ; tool_call_count : int
  ; tools_used : string list
  }

type summary =
  { sample_points : int  (** Accepted Turn rows and Heartbeat rows. *)
  ; turn_points : int  (** Turn rows on the reactive channel. *)
  ; heartbeat_points : int
  ; proactive_points : int  (** Turn rows on an autonomous channel. *)
  ; tool_call_count : int
  ; top_tools : (string * int) list
        (** The five most counted, most first, a tie by name. *)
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
