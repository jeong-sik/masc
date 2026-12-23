(** The dashboard Shell's JSON. *)

val dashboard_shell_payload_json : ?light:bool -> Workspace.config -> Yojson.Safe.t

type shell_payloads =
  { shell : Yojson.Safe.t
  ; shell_light : Yojson.Safe.t
  }

val dashboard_shell_payloads : Workspace.config -> shell_payloads
(** Build both views for one publication. Status, task and rejection counts,
    persisted Keeper count, profiles, groups, paths, and the observations
    of turns and cost are shared only within this call. The light view
    keeps its own agent and runtime projections and omits the board and
    verification scans. *)
