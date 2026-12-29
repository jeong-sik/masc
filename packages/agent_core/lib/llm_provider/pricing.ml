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

let with_cache_writes cache_writes source = { source with cache_writes }

type pricing_issue = Types.pricing_issue =
  | Cache_creation
  | Cache_read
  | Invalid_pricing
  | Inconsistent_token_counts
  | Unreported_token_counts
  | Invalid_provider_charge
  | Unrepresentable_cost

type cost_estimate =
  | Estimated of float
  | Incomplete of pricing_issue list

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

let valid_rates (p : pricing) =
  let valid = Model_catalog.is_valid_price in
  valid p.input_per_million && valid p.output_per_million
  && Option.fold ~none:true ~some:(fun (tier : long_context_pricing) ->
       tier.threshold_tokens >= 0 && valid tier.input_per_million && valid tier.output_per_million)
       p.long_context
  && List.for_all (Option.fold ~none:true ~some:valid)
       [ p.cache_write_multiplier; p.cache_write_1h_multiplier
       ; p.cache_write_12h_multiplier; p.cache_read_multiplier ]
;;

(* Multiply only after scaling the token count. A positive component rounded
   all the way to zero is not a zero price. *)
let component rate tokens factor =
  if tokens = 0 || rate = 0. || factor = 0. then Some 0.
  else
    let amount = (float_of_int tokens /. 1_000_000.) *. rate *. factor in
    if Float.is_finite amount && amount > 0. then Some amount else None
;;

let sum_cost components =
  let rec add subtotal = function
    | [] -> Estimated subtotal
    | None :: _ -> Incomplete [Unrepresentable_cost]
    | Some amount :: rest ->
      let total = subtotal +. amount in
      if Float.is_finite total then add total rest
      else Incomplete [Unrepresentable_cost]
  in
  add 0. components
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
  if not (valid_rates pricing) then Incomplete [Invalid_pricing]
  else if input_tokens < 0 || output_tokens < 0
          || cache_creation_input_tokens < 0 || cache_read_input_tokens < 0
          || cache_creation_input_tokens > input_tokens
          || cache_read_input_tokens > input_tokens - cache_creation_input_tokens
  then Incomplete [Inconsistent_token_counts]
  else (
    let regular_input = input_tokens - cache_creation_input_tokens - cache_read_input_tokens in
    let input_rate, output_rate =
      match pricing.long_context with
      | Some tier when input_tokens > tier.threshold_tokens ->
        tier.input_per_million, tier.output_per_million
      | Some _ | None -> pricing.input_per_million, pricing.output_per_million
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
      || (default_tokens > 0 && Option.is_none pricing.cache_write_multiplier)
      || (one_hour_tokens > 0 && Option.is_none pricing.cache_write_1h_multiplier)
      || (twelve_hour_tokens > 0 && Option.is_none pricing.cache_write_12h_multiplier)
    in
    let missing =
      (if missing_creation then [Cache_creation] else [])
      @ if cache_read_input_tokens > 0 && Option.is_none pricing.cache_read_multiplier
        then [Cache_read] else []
    in
    match missing with
    | _ :: _ -> Incomplete missing
    | [] ->
      let cache tokens = function
        | Some multiplier -> component input_rate tokens multiplier
        | None -> if tokens = 0 then Some 0. else None
      in
      sum_cost
        [ component input_rate regular_input 1.
        ; component output_rate output_tokens 1.
        ; cache default_tokens pricing.cache_write_multiplier
        ; cache one_hour_tokens pricing.cache_write_1h_multiplier
        ; cache twelve_hour_tokens pricing.cache_write_12h_multiplier
        ; cache cache_read_input_tokens pricing.cache_read_multiplier ])
;;

let observe_cost ?cache_write_breakdown ~source ~model_id ~counts_reported (usage : Types.api_usage) =
  match usage.cost_usd with
  | Some charge when Model_catalog.is_valid_price charge -> usage, []
  | Some _ -> { usage with cost_usd = None }, [Invalid_provider_charge]
  | None when usage.input_tokens < 0 || usage.output_tokens < 0
              || usage.cache_creation_input_tokens < 0 || usage.cache_read_input_tokens < 0 ->
    usage, [Inconsistent_token_counts]
  | None when not counts_reported -> usage, [Unreported_token_counts]
  | None ->
    match Option.bind model_id (pricing_for_model source) with
    | None -> usage, []
    | Some pricing ->
      match estimate_cost ~pricing ~cache_writes:source.cache_writes
              ~input_tokens:usage.input_tokens ~output_tokens:usage.output_tokens
              ~cache_creation_input_tokens:usage.cache_creation_input_tokens
              ~cache_read_input_tokens:usage.cache_read_input_tokens ?cache_write_breakdown () with
      | Estimated cost_usd -> { usage with cost_usd = Some cost_usd }, []
      | Incomplete issues -> usage, issues
;;

let annotate_usage_cost ?cache_write_breakdown ~source ~model_id usage =
  fst (observe_cost ?cache_write_breakdown ~source ~model_id:(Some model_id)
         ~counts_reported:true usage)
;;

let annotate_response_cost ~source (response : Types.api_response) =
  match response.usage with
  | None -> response
  | Some usage ->
    let telemetry = Option.value ~default:Types.default_inference_telemetry response.telemetry in
    let counts_reported =
      let reported = Types.reported_tokens response in
      Option.is_some reported.reported_input_tokens && Option.is_some reported.reported_output_tokens
    in
    (* An upstream rejection must survive a second pass through the observer. *)
    if telemetry.pricing_issues <> [] && Option.is_none usage.cost_usd then response
    else
      let usage, pricing_issues =
        observe_cost ?cache_write_breakdown:telemetry.cache_write_breakdown
          ~source ~model_id:(Types.reported_model_id response) ~counts_reported usage
      in
      let telemetry =
        if pricing_issues = telemetry.pricing_issues then response.telemetry
        else Some { telemetry with pricing_issues }
      in
      { response with usage = Some usage; telemetry }
;;
