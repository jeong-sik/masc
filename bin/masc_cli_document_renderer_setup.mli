(** [masc document-renderer-setup]: build the isolated container image carrying
    LibreOffice, Poppler, pandoc, CJK fonts, and rhwp for 9-format document
    rendering (RFC workspace-documents-arrive-as-pages-and-text §3.2). *)

val cmd : int Cmdliner.Cmd.t
