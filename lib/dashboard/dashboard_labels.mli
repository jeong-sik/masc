(** Status labels and agent observations shared by both dashboard views
    and their attention rules. *)

(** {1 Timestamp parsing}

    Parses strict RFC 3339 dashboard timestamps to Unix time. Accepts [Z],
    fractional seconds, and explicit numeric offsets. Returns [None] on any
    parse failure; timestamps without an explicit timezone are rejected. *)
val parse_iso_timestamp : string -> float option

(** {1 Agent status} *)

type observation = { agent : Masc_domain.agent; elapsed_s : float option }

(** [Active] and [Busy] agents are [stuck] past
    {!Runtime_settings.dashboard_agent_stuck_threshold_sec} or when their
    timestamp cannot be read, and [working] otherwise. [offline] (Inactive) is
    distinct from [idle] (Listening) so capacity logic does not treat offline
    agents as available. *)
type roster = private
  { working : observation list
  ; stuck : observation list
  ; idle : observation list
  ; offline : observation list
  ; listed : string list
  }

val roster :
  now:float -> (Masc_domain.agent * Workspace.agent_source) list -> roster
(** Classify the observed roster once at a single threshold. [listed] holds
    names for which no agent record supplied a liveness observation. *)

val elapsed_label : fallback:string -> float option -> string
(** Display a previously computed age without parsing a timestamp again. *)
