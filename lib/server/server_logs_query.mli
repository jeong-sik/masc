(** The query of [GET /api/v1/dashboard/logs] and of its stream: how many
    entries, the lowest level, a module, a category to keep or ones to leave
    out, and sequence cursors. *)

type t =
  { limit : int
  ; level_filter : string  (** As the request spelled it. *)
  ; applied_level : Log.level
  ; min_level : int
  ; module_filter : string
  ; since_seq : int option
  ; before_seq : int option
  ; categories : Log.category_selector list option
  ; exclude_categories : Log.category_selector list option
  }

val category_selectors_param :
  Httpun.Request.t -> string -> (Log.category_selector list option, string) result
(** Read a comma list of log category names from query [key]. [Ok None] when
    the key is absent or lists no name; [Error name] for the first name that
    is neither a category nor ["uncategorized"]. *)

val default_limit : int
val max_limit : int

val of_request : Httpun.Request.t -> (t, Yojson.Safe.t) result
(** [Error] carries the JSON body of a 400 for a [limit] or cursor that is not
    an integer, for a level that is not one of debug, info, warn, warning,
    error, or for a [category] or [exclude_category] name that is neither a log
    category nor [uncategorized]. A cursor below zero is no cursor. *)

val read : t -> Log.Ring.entry list
(** The ring entries the query selects, newest first. *)

val installation_param : Httpun.Request.t -> string option
(** The [installation] query value with blanks trimmed; [None] when the key is
    absent or blank. Only [GET /api/v1/dashboard/logs] reads it. The stream
    keeps following the ring. *)

val installation_conflicts : t -> string list
(** The parameters an [installation] read does not apply, when given:
    [module], [category], [exclude_category], [since_seq], [before_seq]. *)

type installation_rows =
  { entries : Log.Ring.entry list  (** Newest first. *)
  ; unreadable_rows : int
    (** Rows that name the installation but are not JSON: a write the sink
        kept after a crash or a partial write cut it. *)
  }

val read_installation_rows :
  logs_dir:string ->
  now:float ->
  installation:string ->
  limit:int ->
  min_level:int ->
  (installation_rows, string) result
(** The newest [limit] rows of yesterday's and today's daily files in
    [logs_dir] whose [details.installation_id] is [installation] and whose
    level is at least [min_level]. The files keep rows the ring has evicted or
    did not restore, so the answer reaches past restarts. A missing file is a
    day without rows. A torn row is skipped and counted. Blocking Stdlib IO:
    run it in a systhread. [Error] names the file, and the line when a JSON row
    that names the installation is not a log entry. *)

val to_json :
  ?installation:Server_dashboard_logs_json.installation_answer ->
  config:Workspace.config -> t -> ring_bounds:Log.Ring.bounds -> Log.Ring.entry list -> Yojson.Safe.t
(** The [/logs] answer for [entries], with the ring bounds read after them.
    With [installation] the entries came from {!read_installation_rows}: the
    answer echoes it with the count of torn rows and names the daily files as
    its source. *)
