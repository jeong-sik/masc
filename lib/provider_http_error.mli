val to_message : Llm_provider.Http_client.http_error -> string
(** The one line a person or a model reads about a failed provider call: what
    failed, then the provider's own words with every run of whitespace as one
    space. An HTTP error body is kept whole. *)
