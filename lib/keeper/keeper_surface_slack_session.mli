(** Slack agent session control a Keeper invokes through
    [keeper_surface_slack_session]: rename a thread session
    ([agents.sessions.rename]) or explicitly close it
    ([agents.sessions.setStatus] [closed]).

    Arguments are parsed once and strictly validated. The approved Gate input
    pins the connector, action, channel, thread timestamp, and canonical title
    so replay executes exactly what was approved. *)

val max_title_codepoints : int
(** Maximum code points for an explicit title, from {!Slack_limits.session_title_chars}. *)

val normalize_title : string -> (string, string) result
(** Collapse ASCII whitespace into single spaces, trim, reject control
    characters, invalid UTF-8, blank strings, and titles exceeding
    {!max_title_codepoints}. *)

type action =
  | Rename of { title : string }
  | Close

type request =
  { channel_id : string option
      (** [None] means the Slack channel or DM of the conversation in hand. *)
  ; thread_ts : string option
      (** [None] means the active thread of the Slack conversation in hand. *)
  ; action : action
  }

val request_of_args : Yojson.Safe.t -> (request, string) result

type session_control =
  { channel_id : string
  ; thread_ts : string
  ; action : action
  }

val gate_input : session_control -> Yojson.Safe.t

val of_gate_input : Yojson.Safe.t -> (session_control, string) result
(** Accepts exactly what {!gate_input} writes. *)

val call_summary : session_control -> string
(** One-line approval summary naming the target channel, thread, and action. *)

val result_json : session_control -> string
(** JSON tool answer once Slack accepted the session control call. *)
