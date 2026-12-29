(** One Keeper's tool statistics over a window of recent hours: how many calls
    each tool had, how long they took, how many failed, and the hourly
    timeline, with the health of the store the numbers come from. *)

val dashboard_surface : string
(** The route the statistics are served on, as the coverage-gap store names
    it. *)

val default_window_hours : int

val clamp_window_hours : int -> int
(** A window under one hour is one hour, and a window over a week is a week:
    the trajectory reader retains one week of samples. *)

type t =
  { keeper : string
  ; window_hours : int
  ; total_entries : int
  ; latest_ts : float option  (** Unix seconds of the newest call. *)
  ; latest_age_s : float option
        (** Age of the newest call when the statistics were read, never
            negative. *)
  ; health : string
  ; stale_reason : string  (** Empty when the source is not stale. *)
  ; coverage_gaps : Yojson.Safe.t list
        (** The recent gaps recorded against this route for this Keeper or for
            every Keeper. *)
  ; gap_summary : Yojson.Safe.t
  ; read_issues : Trajectory_tool_activity.read_issue list
  ; conflicting_executions : int
  ; tools : Trajectory_tool_activity.tool_stat list  (** Most called first. *)
  ; timeline : Trajectory_tool_activity.hourly_bucket list  (** Oldest hour first. *)
  ; durable_store : string
  }

val read : masc_root:string -> keeper_name:string -> window_hours:int -> t
(** Reads the Keeper's trajectory files and the coverage-gap store.
    [window_hours] is taken as given; clamp it with {!clamp_window_hours}. *)

val to_json : t -> Yojson.Safe.t
(** The body of [GET /api/v1/keepers/:name/tool-stats]. *)
