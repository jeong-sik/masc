(** The same inclusive input and cache partition used for provider
    observations, cost estimates and Keeper usage. *)
include module type of struct include Llm_provider.Prompt_cache_counts end
