(** [masc web-search-setup]: what each web search provider needs, and the
    [web_search] section of runtime.toml.

    The section holds where to search and in what order. An API key is read
    from the environment of the process that starts the server and is never
    written here: runtime.toml is committed. *)

val provider_names : string
(** The provider labels, comma separated, for option help. *)

val run
  :  base_path:string
  -> port:int
  -> searxng_url:string option
  -> searxng_url_if_unset:string option
  -> check_searxng:bool
  -> provider:string option
  -> provider_order:string option
  -> fallbacks:string option
  -> timeout_sec:int option
  -> cache_ttl_sec:float option
  -> unset:Web_search_setup.key list
  -> int
(** With every change option absent, writes nothing and prints the state. With
    some, writes them in one commit and then prints the state.

    [searxng_url_if_unset] is used alone and prints a JSON receipt. It checks
    for an address in the source revision the writer commits against. After a
    revision conflict it decides once again from the latest revision.

    [check_searxng] is used alone and checks whether the saved address answers
    a JSON search. It prints [masc.searxng_connection.v1], even if the address
    is unset or unreachable. It does not edit runtime.toml or inspect Docker.

    When the process that holds the lease of [base_path] announces [port] as
    the workspace server and is ready, the state is the text it holds and the
    commit goes through it (RFC-0482 §3.2) using the local-operator session
    kept by [masc login]; a server still starting, a lease holder that does
    not announce [port], or a missing local-operator session writes nothing.
    With nothing holding the lease of [base_path], the file is the one the
    server reads for it, [MASC_CONFIG_DIR] included.

    The result is the process exit code: [0] when it printed the state, [1]
    when it refused and said why on stderr. *)
