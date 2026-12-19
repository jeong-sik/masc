(** The fence names Pele draws as a diagram.

    [dashboard/src/lib/diagram-fence-tags.json] holds the one list. The dashboard
    imports it and this library is built from it, so the server's chat blocks,
    the TUI and the dashboard draw the same fences. *)

val is_diagram : string -> bool
(** [is_diagram tag] holds when [tag], trimmed and lowercased, is a name in that file. *)
