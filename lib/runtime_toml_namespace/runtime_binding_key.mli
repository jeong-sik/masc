(** Identity of a configured runtime. The model key belongs to the
    declaration, independently of its API name or a provider-reported alias.
    Model keys can contain dots. Build the whole ID from its two inputs. *)

val separator : string
val make : provider_id:string -> model_id:string -> string
