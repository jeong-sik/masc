(** The local Ollama and Ollama Cloud, as the Ollama probe and SystemOne see
    them.

    Only those two tools call Ollama directly, so what they need to know about
    it lives here beside them, not in the config or runtime libraries: Ollama's
    own OLLAMA_HOST, the services [ollama] (the Ollama on this machine) and
    [ollama_cloud], and OLLAMA_DEFAULT_MODEL. No address lives here: an account
    of the service has it, and without one it is the address a new account is
    given ({!Runtime_new_account.address_of_service}). *)

(** Ollama's own variable for where it listens ([OLLAMA_HOST]),
    {!Llm_provider.Discovery.ollama_host_env_var}.
    Ref: https://docs.ollama.com/faq *)
val host_env_var : string

(** Call-time reader of {!host_env_var}. A bare [host:port] becomes
    [http://host:port], a value without a port gets Ollama's 11434, and a
    wildcard or localhost host becomes the loopback peer. [Ok None] when the
    variable is unset or blank: the caller then asks for the account's address.
    A value that is set but is not an address is an [Error], never a reason to
    read the next source. *)
val resolve_server_url :
  ?getenv:(string -> string option) -> unit -> (string option, string) result

(** [OLLAMA_DEFAULT_MODEL], read once when this module loads; [""] when unset.
    The probe falls back to it when the caller names no model and none is
    loaded. *)
val default_model : string

(** OLLAMA_HOST when it is set ({!resolve_server_url}), else where [ollama] is
    reached, without trailing slashes. An OLLAMA_HOST that is set but is not an
    address is an error, not a reason to read runtime.toml. *)
val local :
  ?getenv:(string -> string option) -> Runtime_schema.config option -> (string, string) result

(** Where [ollama_cloud] is reached, without trailing slashes. *)
val cloud : Runtime_schema.config option -> (string, string) result
