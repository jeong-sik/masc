(** Where the local Ollama and Ollama Cloud listen.

    The operator names both in runtime.toml: [providers.ollama] for the Ollama
    on this machine and [providers.ollama_cloud] for Ollama Cloud. OLLAMA_HOST,
    Ollama's own variable, names the local one first, as the Ollama CLI reads
    it. No address lives here: a workspace that declares neither gets an error
    that names what to declare. *)

(** ["ollama"], the [providers] table of the local Ollama. *)
val local_provider_id : string

(** ["ollama_cloud"], the [providers] table of Ollama Cloud. *)
val cloud_provider_id : string

(** The HTTP endpoint that [providers.<id>] declares, without trailing
    slashes. An error when no configuration is loaded, when the table is
    absent, or when the table names a command instead of an endpoint. *)
val declared_endpoint : Runtime_schema.config option -> string -> (string, string) result

(** OLLAMA_HOST when it is set ({!Env_config_runtime.Ollama.resolve_server_url}),
    else the endpoint of [providers.ollama]. An OLLAMA_HOST that is set but is
    not an address is an error, not a reason to read runtime.toml. *)
val local :
  ?getenv:(string -> string option) -> Runtime_schema.config option -> (string, string) result

(** The endpoint of [providers.ollama_cloud]. *)
val cloud : Runtime_schema.config option -> (string, string) result
