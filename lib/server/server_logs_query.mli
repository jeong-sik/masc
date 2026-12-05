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
(** [Error] carries the JSON body of a 400 for a level that is not one of
    debug, info, warn, warning, error, or for a [category] or [exclude_category]
    name that is neither a log category nor [uncategorized]. A cursor below
    zero is no cursor. *)

val read : t -> Log.Ring.entry list
(** The ring entries the query selects, newest first. *)

val installation_param : Httpun.Request.t -> string option
(** The [installation] query value with blanks trimmed; [None] when the key is
    absent or blank. Only [GET /api/v1/dashboard/logs] reads it. The stream
    keeps following the ring. *)

val read_installation_rows :
  logs_dir:string ->
  now:float ->
  installation:string ->
  limit:int ->
  min_level:int ->
  (Log.Ring.entry list, string) result
(** The newest [limit] rows of yesterday's and today's daily files in
    [logs_dir] whose [details.installation_id] is [installation] and whose
    level is at least [min_level], newest first. The files keep rows the ring
    has evicted or did not restore, so the answer reaches past restarts. A
    missing file is a day without rows. Blocking Stdlib IO: run it in a
    systhread. [Error] names the file, and the line when a row that names the
    installation does not decode. *)

val to_json :
  ?installation:string ->
  config:Workspace.config -> t -> ring_bounds:Log.Ring.bounds -> Log.Ring.entry list -> Yojson.Safe.t
(** The [/logs] answer for [entries], with the ring bounds read after them.
    With [installation] the entries came from {!read_installation_rows}: the
    answer echoes it and names the daily files as its source. *)
