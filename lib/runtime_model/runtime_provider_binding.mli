(** Provider identity helpers.

    @stability Internal *)

val default_headers_for_kind :
  Llm_provider.Provider_config.provider_kind -> (string * string) list
