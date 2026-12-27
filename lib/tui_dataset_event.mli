(** Says that one dataset the TUI reads changed.

    The event is [{"type":"tui_v2_dataset_changed","dataset":<name>,"ts_unix":...}]
    with the caller's fields after the name. It goes to the observers and
    carries no rows: a TUI that shows the dataset reads it again. Other
    readers follow {!Workspace_dataset_event}. *)

val announce : dataset:string -> ?fields:(string * Yojson.Safe.t) list -> unit -> unit
(** It does not wait for a slow reader, so a writer may send it under its lock.
    A broadcast that raises is counted and logged ({!Sse_announcement.send}). *)
