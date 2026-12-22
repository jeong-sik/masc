(** Catalog-backed cost observation.

    Pricing is sourced exclusively from {!Model_catalog}.  Unknown models and
    catalog rows without both input and output rates remain explicit [None];
    they are never classified as free. *)

(** The lifetime a request asked its cache writes to keep ({!Types}). A
    provider prices a longer-lived write above a default one. *)
type cache_write_lifetime = Types.cache_write_lifetime =
  | Provider_default
      (** Its writes pay [cache_write_multiplier]. *)
  | One_hour
      (** Its writes pay [cache_write_1h_multiplier]. *)

type long_context_pricing = Model_catalog.long_context_pricing =
  { threshold_tokens : int
  ; input_per_million : float
  ; output_per_million : float
  }

type pricing =
  { input_per_million : float
  ; output_per_million : float
  ; long_context : long_context_pricing option
  ; cache_write_multiplier : float option
  ; cache_write_1h_multiplier : float option
  ; cache_write_12h_multiplier : float option
  ; cache_read_multiplier : float option
  }

(** Immutable catalog and provider authority for observing one request's cost,
    together with the lifetime that request asked its cache writes to keep.
    A missing row/rate stays missing across global catalog replacement. *)
type source

(** The three constructors describe a request that named no cache lifetime
    ({!Provider_default}); {!with_cache_writes} states another. *)

val of_catalog :
  catalog:Model_catalog.t option -> provider:Model_catalog.provider_reference -> source

val of_provider_entry :
  catalog:Model_catalog.t option -> provider:Model_catalog.provider_entry -> source
(** Preserve the effective selected provider declaration, including its exact
    permission to use bare model rows. Do not re-resolve it from a seed catalog. *)

val of_snapshot :
  snapshot:Catalog_snapshot.t -> provider:Model_catalog.provider_reference -> source
(** Preserve the admitted provider authority in this whole selection. Removed
    aliases cannot recover seed permissions. Exact custom scoped rows survive. *)

val with_cache_writes : cache_write_lifetime -> source -> source
(** The same authority for a request whose cache writes asked for this
    lifetime. [Provider_config.pricing_source] takes it from
    [Provider_config.cache_write_lifetime], the value the response telemetry
    also records. *)

val pricing_for_model : source -> string -> pricing option
(** Read the exact reported model from the captured catalog. A different
    reported ID never inherits the requested model's rates. *)

(** Cache-price components that are required by observed usage but absent from
    the selected catalog row. *)
type cache_price_component =
  | Cache_creation
  | Cache_read

(** A cost observation is either exact for the supplied usage or explicitly
    incomplete.  Missing cache multipliers matter only when the corresponding
    observed token count is non-zero. *)
type cost_estimate =
  | Estimated of float
  | Incomplete of cache_price_component list

(** Read-only inspection of the price declared by the active model catalog.
    Request execution uses a captured {!source} instead.

    When [provider] is present, the authoritative scoped row takes precedence;
    bare rows are consulted only when that provider permits them. Omitting
    [provider] explicitly requests provider-independent pricing. Provider
    identity is never inferred from a model id or endpoint. Unknown providers,
    absent rates and missing cache multipliers remain unknown. *)
val pricing_for_model_opt
  : ?provider:Model_catalog.provider_reference -> string -> pricing option

(** Estimate USD cost from an explicit pricing value and provider token usage.
    [cache_writes] applies only when the provider supplied no lifetime detail.
    When present, the breakdown must contain no rejected counters. Its
    non-negative counts must sum exactly to
    [cache_creation_input_tokens]; each lifetime then uses its own multiplier.
    A contradiction or missing multiplier is [Incomplete [Cache_creation]].
    This function never synthesizes a missing cache multiplier: a one-hour
    write on a row without [cache_write_1h_multiplier] is
    [Incomplete [Cache_creation]]. *)
val estimate_cost
  :  pricing:pricing
  -> cache_writes:cache_write_lifetime
  -> input_tokens:int
  -> output_tokens:int
  -> ?cache_creation_input_tokens:int
  -> ?cache_read_input_tokens:int
  -> ?cache_write_breakdown:Types.cache_write_breakdown
  -> unit
  -> cost_estimate

(** Fill [usage.cost_usd] only when catalog pricing is available and exact for
    the observed usage. [cache_write_breakdown] takes precedence over the
    request lifetime [source] carries; without it, writes use that lifetime.
    An absent, contradictory or incomplete price remains absent. *)
val annotate_usage_cost
  :  ?cache_write_breakdown:Types.cache_write_breakdown
  -> source:source
  -> model_id:string
  -> Types.api_usage
  -> Types.api_usage

(** Apply {!annotate_usage_cost} using the producer's typed reported-model
    observation and exact cache-write breakdown when available. An observed
    absence grants no estimate, even when [response.model] contains a display
    fallback. An unavailable observation also grants no estimate; raw custom
    producers can capture their observation with [Types.with_reported_model].
    Explicit charges always remain known. *)
val annotate_response_cost
  :  source:source
  -> Types.api_response
  -> Types.api_response
