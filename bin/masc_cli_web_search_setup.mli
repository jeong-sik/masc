(** [masc web-search-setup]: what each web search provider needs, and the
    [web_search] section of runtime.toml.

    The section holds where to search and in what order. An API key is read
    from the environment of the process that starts the server and is never
    written here: runtime.toml is committed. *)

val cmd : int Cmdliner.Cmd.t
