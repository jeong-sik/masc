(** A code block: a diagram, a score's tablature, or highlighted source. *)

val draw : Markdown_page.t -> Markdown_page.layout -> Cmarkit.Block.Code_block.t -> unit
