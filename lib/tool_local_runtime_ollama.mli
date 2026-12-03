(** The local Ollama and Ollama Cloud, as the Ollama probe and SystemOne see
    them.

    Only those two tools call Ollama directly, so what they need to know about
    it lives here beside them, not in the config or runtime libraries: Ollama's
    own OLLAMA_HOST, the [providers] tables the operator declares in
    runtime.toml ([providers.ollama] for the Ollama on this machine,
    [providers.ollama_cloud] for Ollama Cloud), and OLLAMA_DEFAULT_MODEL. No
    address lives here: a workspace that declares neither table and sets no
    OLLAMA_HOST gets an error that names what to declare. *)

(** Ollama's own variable for where it listens ([OLLAMA_HOST]),
    {!Llm_provider.Discovery.ollama_host_env_var}.
    Ref: https://docs.ollama.com/faq *)
val host_env_var : string

(** Call-time reader of {!host_env_var}. A bare [host:port] becomes
    [http://host:port], a value without a port gets Ollama's 11434, and a
    wildcard or localhost host becomes the loopback peer. [Ok None] when the
    variable is unset or blank: the caller then reads [providers.ollama] in
    runtime.toml. A value that is set but is not an address is an [Error],
    never a reason to read the next source. *)
val resolve_server_url :
  ?getenv:(string -> string option) -> unit -> (string option, string) result

(** [OLLAMA_DEFAULT_MODEL], read once when this module loads; [""] when unset.
    The probe falls back to it when the caller names no model and none is
    loaded. *)
val default_model : string

(** The HTTP endpoint that [providers.<id>] declares, without trailing
    slashes. An error when no configuration is loaded, when the table is
    absent, or when the table names a command instead of an endpoint. *)
val declared_endpoint : Runtime_schema.config option -> string -> (string, string) result

(** OLLAMA_HOST when it is set ({!resolve_server_url}), else the endpoint of
    [providers.ollama]. An OLLAMA_HOST that is set but is not an address is an
    error, not a reason to read runtime.toml. *)
val local :
  ?getenv:(string -> string option) -> Runtime_schema.config option -> (string, string) result

(** The endpoint of [providers.ollama_cloud]. *)
val cloud : Runtime_schema.config option -> (string, string) result
