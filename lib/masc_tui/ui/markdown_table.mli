(** A table: its cells side by side, or one below another when the page is too
    narrow for that. *)

val draw : Markdown_page.t -> Markdown_page.layout -> Cmarkit.Block.Table.t -> unit
