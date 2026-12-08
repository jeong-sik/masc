(** Read projections of the same execution observation used by the Work screens.
    The assignee narrows the visible rows only. [task_counts] always describes
    the workspace window, including terminal tasks outside the window. *)
type t = Tasks | Assigned of string

val of_query : view:string option -> assignee:string option -> t option

val project : t -> Yojson.Safe.t -> Yojson.Safe.t
(** Keep source order, errors, diagnostics and scope identifiers. *)
