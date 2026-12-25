(** Catalog-backed cost observation.

    Pricing is declared exclusively by {!Model_catalog}.  This module does not
    infer provider identity from a model ID, strip namespaces, maintain a
    fallback table, or treat an unknown model as free. *)

type cache_write_lifetime = Types.cache_write_lifetime =
  | Provider_default
  | One_hour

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

type provider_scope =
  | Provider_reference of Model_catalog.provider_reference
  | Selected_provider of Model_catalog.provider_entry

type source =
  { catalog : Model_catalog.t option
  ; scope : provider_scope
  ; cache_writes : cache_write_lifetime
  }

let of_catalog ~catalog ~provider =
  {catalog; scope = Provider_reference provider; cache_writes = Provider_default}
let of_provider_entry ~catalog ~provider =
  {catalog; scope = Selected_provider provider; cache_writes = Provider_default}

let of_snapshot ~snapshot ~provider =
  of_catalog ~catalog:(Catalog_snapshot.model_catalog_for_provider snapshot provider) ~provider

let with_cache_writes cache_writes source = { source with cache_writes }

type cache_price_component =
  | Cache_creation
  | Cache_read

type cost_estimate =
  | Estimated of float
  | Incomplete of cache_price_component list

let pricing_of_catalog_entry (entry : Model_catalog.model_entry) =
  match entry.input_per_million, entry.output_per_million with
  | Some input_per_million, Some output_per_million ->
    Some
      { input_per_million
      ; output_per_million
      ; long_context = entry.long_context
      ; cache_write_multiplier = entry.cache_write_multiplier
      ; cache_write_1h_multiplier = entry.cache_write_1h_multiplier
      ; cache_write_12h_multiplier = entry.cache_write_12h_multiplier
      ; cache_read_multiplier = entry.cache_read_multiplier
      }
  | None, _ | _, None -> None
;;

let pricing_for_model source model_id =
  match source.catalog, Model_identifiers.Model_id.of_string model_id with
  | None, _ | _, Error _ -> None
  | Some catalog, Ok model_id ->
    let row = match source.scope with
      | Provider_reference provider ->
        Model_catalog.lookup_model_for_provider catalog ~provider ~model_id
      | Selected_provider provider ->
        Model_catalog.lookup_model_for_provider_entry catalog ~provider ~model_id
    in
    Option.bind row pricing_of_catalog_entry
;;

let pricing_for_model_opt ?provider model_id =
  let snapshot = Catalog_snapshot.current () in
  match provider with
  | Some provider -> pricing_for_model (of_snapshot ~snapshot ~provider) model_id
  | None ->
    (match Catalog_snapshot.models snapshot, Model_identifiers.Model_id.of_string model_id with
     | None, _ | _, Error _ -> None
     | Some catalog, Ok model_id ->
       Option.bind (Model_catalog.lookup catalog model_id) pricing_of_catalog_entry)
;;

let estimate_cost
      ~(pricing : pricing)
      ~cache_writes
      ~input_tokens
      ~output_tokens
      ?(cache_creation_input_tokens = 0)
      ?(cache_read_input_tokens = 0)
      ?(cache_write_breakdown : Types.cache_write_breakdown option)
      ()
  =
  let input_tokens = Json_util.clamp_non_negative input_tokens in
  let output_tokens = Json_util.clamp_non_negative output_tokens in
  let input_per_million, output_per_million =
    match pricing.long_context with
    | Some tier when input_tokens > tier.threshold_tokens ->
      tier.input_per_million, tier.output_per_million
    | Some _ | None -> pricing.input_per_million, pricing.output_per_million
  in
  let cache_creation_input_tokens =
    Json_util.clamp_non_negative cache_creation_input_tokens
  in
  let cache_read_input_tokens = Json_util.clamp_non_negative cache_read_input_tokens in
  let cached_total =
    Json_util.saturating_add_non_negative
      cache_creation_input_tokens
      cache_read_input_tokens
  in
  let regular_input = max 0 (input_tokens - cached_total) in
  let default_multiplier =
    match cache_writes with
    | Provider_default -> pricing.cache_write_multiplier
    | One_hour -> pricing.cache_write_1h_multiplier
  in
  let default_tokens, one_hour_tokens, twelve_hour_tokens, breakdown_valid =
    match cache_write_breakdown with
    | None ->
      (match cache_writes with
       | Provider_default -> cache_creation_input_tokens, 0, 0, true
       | One_hour -> 0, cache_creation_input_tokens, 0, true)
    | Some breakdown ->
      let open Types in
      let regular = breakdown.provider_default_input_tokens
      and hour = breakdown.one_hour_input_tokens
      and extended = breakdown.twelve_hour_input_tokens in
      (* A saturating sum could appear to match a reported [max_int]
         even though the allocations exceed it. Each subtraction below
         stays within the remaining, nonnegative token budget. *)
      let valid =
        breakdown.rejected_fields = []
        && regular >= 0 && regular <= cache_creation_input_tokens
        && hour >= 0 && hour <= cache_creation_input_tokens - regular
        && extended = cache_creation_input_tokens - regular - hour
      in
      regular, hour, extended, valid
  in
  let missing_creation =
    not breakdown_valid
    || (default_tokens > 0
        && Option.is_none
             (if Option.is_some cache_write_breakdown
              then pricing.cache_write_multiplier
              else default_multiplier))
    || (one_hour_tokens > 0 && Option.is_none pricing.cache_write_1h_multiplier)
    || (twelve_hour_tokens > 0 && Option.is_none pricing.cache_write_12h_multiplier)
  in
  let missing_cache_components =
    (if missing_creation then [ Cache_creation ] else [])
    @ if cache_read_input_tokens > 0 && Option.is_none pricing.cache_read_multiplier
      then [ Cache_read ]
      else []
  in
  match missing_cache_components with
  | _ :: _ as missing -> Incomplete missing
  | [] ->
    let rate = input_per_million /. 1_000_000.0 in
    let input_cost = Float.of_int regular_input *. rate in
    let cache_cost token_count = function
      | Some multiplier -> Float.of_int token_count *. rate *. multiplier
      | None -> 0.0
    in
    let default_write_multiplier =
      if Option.is_some cache_write_breakdown
      then pricing.cache_write_multiplier
      else default_multiplier
    in
    let cache_write_cost =
      cache_cost default_tokens default_write_multiplier
      +. cache_cost one_hour_tokens pricing.cache_write_1h_multiplier
      +. cache_cost twelve_hour_tokens pricing.cache_write_12h_multiplier
    in
    let cache_read_cost =
      cache_cost cache_read_input_tokens pricing.cache_read_multiplier
    in
    let output_cost =
      Float.of_int output_tokens *. output_per_million /. 1_000_000.0
    in
    let total = input_cost +. cache_write_cost +. cache_read_cost +. output_cost in
    Estimated (if Float.is_finite total then Float.max 0.0 total else 0.0)
;;

let annotate_usage_cost ?cache_write_breakdown ~source ~model_id (usage : Types.api_usage) =
  match usage.cost_usd with
  | Some _ -> usage
  | None ->
    (match pricing_for_model source model_id with
     | None -> usage
     | Some pricing ->
       (match
          estimate_cost
            ~pricing
            ~cache_writes:source.cache_writes
            ~input_tokens:usage.input_tokens
            ~output_tokens:usage.output_tokens
            ~cache_creation_input_tokens:usage.cache_creation_input_tokens
            ~cache_read_input_tokens:usage.cache_read_input_tokens
            ?cache_write_breakdown
            ()
        with
        | Estimated cost_usd -> { usage with cost_usd = Some cost_usd }
        | Incomplete _ -> usage))
;;

let annotate_response_cost ~source (response : Types.api_response) =
  match response.usage with
  | None -> response
  | Some usage ->
    let usage = match Types.reported_model_id response with
      | Some model_id ->
        annotate_usage_cost
          ?cache_write_breakdown:
            (Option.bind response.telemetry (fun telemetry -> telemetry.Types.cache_write_breakdown))
          ~source
          ~model_id
          usage
      | None -> usage in
    { response with
      usage = Some usage
    }
;;
