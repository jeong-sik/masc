(** GET /api/v1/dashboard/task-loop?days=N: how Tasks went round the
    submit–verdict loop over the last [N] days, measured from the task event
    log on each cold read ({!Dashboard_task_loop}). *)

val days_param : string
(** The query parameter that names the window. It has no default: the
    reader says which window it shows. *)

val window_days_of_query : string option -> (int, string) result
(** The window in whole days. [Error] names what was wrong: the parameter is
    missing, or is not a positive whole number in decimal digits. *)

val cache_key : base_path:string -> days:int -> string

val http_json : Workspace.config -> days:int -> now:float -> Yojson.Safe.t
(** ["status"] is ["ok"] with ["loop"] and ["unreadable_rows"], or
    ["unreadable"] with ["error"] when a day file of the window could not be
    listed or read. A read that failed is not answered as a loop of zeros. *)
