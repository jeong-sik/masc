(** Read projections of the same execution observation used by the Work screens.
    [Tasks_summary] carries the compact metadata + unanswered-rejection fields
    for shell notification diffing without large [description]/[handoff_context]
    blobs. The assignee narrows the visible rows only. [task_counts] always
    describes the workspace window, including terminal tasks outside the
    window. *)
type t = Tasks | Tasks_summary | Assigned of string

val of_query : view:string option -> assignee:string option -> t option

val project : t -> Yojson.Safe.t -> Yojson.Safe.t
(** Keep source order, errors, diagnostics and scope identifiers. *)
