(** GET /api/v1/dashboard/task-loop?days=N: how Tasks went round the
    submit–verdict loop over one of the windows the screens show, measured
    from the task event log on each cold read ({!Dashboard_task_loop}). *)

val days_param : string
(** The query parameter that names the window. It has no default: the
    reader says which window it shows. *)

(** The windows a reader may ask for. A closed set, so a request cannot make
    the server read the whole log or fill the cache with a key per number. *)
type window =
  | Day
  | Week
  | Month
[@@deriving enumerate]

val days_of_window : window -> int

val window_of_query : string option -> (window, string) result
(** [Error] names what was wrong: the parameter is missing, or is not one of
    the windows' day counts written in decimal digits. *)

val cache_key : base_path:string -> window -> string

val http_json : Workspace.config -> window -> now:float -> Yojson.Safe.t
(** ["status"] is ["ok"] with ["loop"] and ["unreadable_rows"], or
    ["unreadable"] with ["error"] when a day file of the window could not be
    listed or read. A read that failed is not answered as a loop of zeros. *)
