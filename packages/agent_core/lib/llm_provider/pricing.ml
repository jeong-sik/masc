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
      let non_negative =
        breakdown.provider_default_input_tokens >= 0
        && breakdown.one_hour_input_tokens >= 0
        && breakdown.twelve_hour_input_tokens >= 0
      in
      let total =
        Json_util.saturating_add_non_negative
          breakdown.provider_default_input_tokens
          (Json_util.saturating_add_non_negative
             breakdown.one_hour_input_tokens
             breakdown.twelve_hour_input_tokens)
      in
      ( breakdown.provider_default_input_tokens
      , breakdown.one_hour_input_tokens
      , breakdown.twelve_hour_input_tokens
      , non_negative && total = cache_creation_input_tokens )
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
    let model_id = match Option.bind response.telemetry (fun telemetry -> telemetry.Types.reported_model) with
      | Some (Types.Provider_reported_model model) -> Some model
      | Some Types.Provider_model_not_reported | None -> None in
    let usage = match model_id with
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

[@@@coverage off]

let admit_fixture_catalogs ~models ~providers =
  match Catalog_snapshot.of_catalogs ~models ~providers with
  | Ok snapshot -> snapshot
  | Error error -> failwith (Catalog_snapshot.error_to_string error)
;;

let close_enough a b = Float.abs (a -. b) < 1e-9

let[@warning "-32"] option_close_enough expected = function
  | Some actual -> close_enough expected actual
  | None -> false
;;

let[@warning "-32"] test_catalog_entry
      ?provider_name
      ?input
      ?output
      ?cache_write
      ?cache_write_1h
      ?cache_read
      model_id
  =
  let string_field name = function
    | None -> ""
    | Some value -> Printf.sprintf "%s = %S\n" name value
  in
  let float_field name = function
    | None -> ""
    | Some value -> Printf.sprintf "%s = %.17e\n" name value
  in
  Printf.sprintf "[[models]]\nmodel_id = %S\n%s%s%s%s%s%s"
    model_id
    (string_field "provider_name" provider_name)
    (float_field "input_per_million" input)
    (float_field "output_per_million" output)
    (float_field "cache_write_multiplier" cache_write)
    (float_field "cache_write_1h_multiplier" cache_write_1h)
    (float_field "cache_read_multiplier" cache_read)
;;

let[@warning "-32"] with_catalog entries f =
  let original = Catalog_snapshot.current () in
  let catalog =
    Model_catalog.of_toml_string ~source:"pricing inline fixture"
      (String.concat "\n" entries)
    |> Result.get_ok
  in
  Catalog_snapshot.publish (admit_fixture_catalogs ~models:(Some (catalog)) ~providers:(None));
  Fun.protect
    ~finally:(fun () ->
      Catalog_snapshot.publish original)
    f
;;

let%test "catalog-declared pricing is returned" =
  with_catalog
    [ test_catalog_entry
        ~input:3.0
        ~output:15.0
        ~cache_write:1.25
        ~cache_read:0.1
        "declared-model"
    ]
    (fun () ->
       match pricing_for_model_opt "declared-model" with
       | None -> false
       | Some pricing ->
         close_enough pricing.input_per_million 3.0
         && close_enough pricing.output_per_million 15.0
         && option_close_enough 1.25 pricing.cache_write_multiplier
         && option_close_enough 0.1 pricing.cache_read_multiplier)
;;

let%test "catalog miss remains absent" =
  with_catalog
    [ test_catalog_entry ~input:1.0 ~output:2.0 "declared-model" ]
    (fun () -> pricing_for_model_opt "unknown-model" = None)
;;

let%test "partial catalog pricing remains absent" =
  with_catalog
    [ test_catalog_entry ~input:1.0 "partial-model" ]
    (fun () -> pricing_for_model_opt "partial-model" = None)
;;

let%test "catalog pricing preserves absent cache multipliers" =
  with_catalog
    [ test_catalog_entry ~input:1.0 ~output:2.0 "partial-cache-pricing" ]
    (fun () ->
       match pricing_for_model_opt "partial-cache-pricing" with
       | Some
           { input_per_million = 1.0
           ; output_per_million = 2.0
           ; cache_write_multiplier = None
           ; long_context = None
           ; cache_write_1h_multiplier = None
           ; cache_write_12h_multiplier = None
           ; cache_read_multiplier = None
           } -> true
       | Some _ | None -> false)
;;

let%test "exact provider pricing precedes provider-independent pricing" =
  with_catalog
    [ test_catalog_entry
        ~input:9.0
        ~output:90.0
        ~cache_write:1.0
        ~cache_read:1.0
        "shared-model"
    ; test_catalog_entry
        ~provider_name:"deepseek"
        ~input:1.0
        ~output:2.0
        ~cache_write:1.0
        ~cache_read:0.1
        "shared-model"
    ]
    (fun () ->
       match
         ( pricing_for_model_opt "shared-model"
         , pricing_for_model_opt ~provider:(Model_catalog.Declared_provider "deepseek") "shared-model" )
       with
       | Some generic, Some exact ->
         close_enough generic.input_per_million 9.0
         && close_enough exact.input_per_million 1.0
       | None, _ | _, None -> false)
;;

let%test "an exact incomplete provider row does not fall through to generic pricing" =
  with_catalog
    [ test_catalog_entry
        ~input:9.0
        ~output:90.0
        ~cache_write:1.0
        ~cache_read:1.0
        "shared-model"
    ; test_catalog_entry ~provider_name:"ollama_cloud" ~input:0.0 "shared-model"
    ]
    (fun () -> pricing_for_model_opt ~provider:(Model_catalog.Declared_provider "ollama_cloud") "shared-model" = None)
;;

let%test "unknown declared provider cannot borrow provider-independent pricing" =
  with_catalog
    [ test_catalog_entry
        ~input:9.0
        ~output:90.0
        ~cache_write:1.0
        ~cache_read:1.0
        "shared-model"
    ]
    (fun () ->
       pricing_for_model_opt ~provider:(Model_catalog.Declared_provider "unknown") "shared-model" = None)
;;

let%test "explicit catalog zero is distinguishable from absence" =
  with_catalog
    [ test_catalog_entry
        ~input:0.0
        ~output:0.0
        ~cache_write:1.0
        ~cache_read:1.0
        "declared-free-model"
    ]
    (fun () ->
       match pricing_for_model_opt "declared-free-model" with
       | Some pricing ->
         close_enough pricing.input_per_million 0.0
         && close_enough pricing.output_per_million 0.0
       | None -> false)
;;

let%test "estimate_cost uses declared rates" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = Some 2.5
    ; cache_read_multiplier = Some 0.1
    }
  in
  match
    estimate_cost ~pricing ~cache_writes:Provider_default ~input_tokens:1_000_000
      ~output_tokens:100_000 ()
  with
  | Estimated cost -> close_enough cost 4.5
  | Incomplete _ -> false
;;

let%test "absent cache prices do not block a non-cache estimate" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = None
    ; long_context = None
    ; cache_write_1h_multiplier = None
    ; cache_write_12h_multiplier = None
    ; cache_read_multiplier = None
    }
  in
  match
    estimate_cost ~pricing ~cache_writes:One_hour ~input_tokens:1_000_000
      ~output_tokens:100_000 ()
  with
  | Estimated cost -> close_enough cost 4.5
  | Incomplete _ -> false
;;

(* 1M input tokens, all of them cache writes, at $3/MTok: $3.75 at the 1.25x
   five-minute price, $6 at the 2x one-hour price. *)
let%test "a cache write pays the price of the lifetime it asked for" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = Some 2.5
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cost cache_writes =
    estimate_cost ~pricing ~cache_writes ~input_tokens:1_000_000 ~output_tokens:0
      ~cache_creation_input_tokens:1_000_000 ()
  in
  match cost Provider_default, cost One_hour with
  | Estimated default_cost, Estimated hour_cost ->
    close_enough default_cost 3.75 && close_enough hour_cost 6.0
  | (Estimated _ | Incomplete _), (Estimated _ | Incomplete _) -> false
;;

let%test "cache write lifetimes are priced from their non-overlapping token breakdown" =
  let pricing =
    { input_per_million = 1.0
    ; output_per_million = 0.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = Some 2.5
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cache_write_breakdown : Types.cache_write_breakdown =
    { provider_default_input_tokens = 3000
    ; one_hour_input_tokens = 0
    ; twelve_hour_input_tokens = 4000
    }
  in
  match
    estimate_cost
      ~pricing
      ~cache_writes:Provider_default
      ~input_tokens:12_000
      ~output_tokens:0
      ~cache_creation_input_tokens:7000
      ~cache_read_input_tokens:4000
      ~cache_write_breakdown
      ()
  with
  | Estimated cost -> close_enough cost 0.01515
  | Incomplete _ -> false
;;

let%test "Anthropic 5m and 1h writes in one response are priced separately" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = None
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cache_write_breakdown : Types.cache_write_breakdown =
    { provider_default_input_tokens = 100
    ; one_hour_input_tokens = 100
    ; twelve_hour_input_tokens = 0
    }
  in
  match
    estimate_cost
      ~pricing
      ~cache_writes:One_hour
      ~input_tokens:1000
      ~output_tokens:0
      ~cache_creation_input_tokens:200
      ~cache_read_input_tokens:300
      ~cache_write_breakdown
      ()
  with
  | Estimated cost -> close_enough cost 0.002565
  | Incomplete _ -> false
;;

let%test "a contradictory cache-write breakdown stays unpriced" =
  let pricing =
    { input_per_million = 1.0
    ; output_per_million = 0.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = Some 2.5
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cache_write_breakdown : Types.cache_write_breakdown =
    { provider_default_input_tokens = 100
    ; one_hour_input_tokens = 100
    ; twelve_hour_input_tokens = 100
    }
  in
  match
    estimate_cost
      ~pricing
      ~cache_writes:Provider_default
      ~input_tokens:1000
      ~output_tokens:0
      ~cache_creation_input_tokens:200
      ~cache_read_input_tokens:0
      ~cache_write_breakdown
      ()
  with
  | Incomplete components -> components = [ Cache_creation ]
  | Estimated _ -> false
;;

let%test "long-context rates apply to the whole request and cache components" =
  let pricing =
    { input_per_million = 2.0
    ; output_per_million = 10.0
    ; long_context =
        Some
          { threshold_tokens = 272_000
          ; input_per_million = 4.0
          ; output_per_million = 15.0
          }
    ; cache_write_multiplier = Some 1.25
    ; cache_write_1h_multiplier = Some 2.0
    ; cache_write_12h_multiplier = Some 2.5
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cache_write_breakdown : Types.cache_write_breakdown =
    { provider_default_input_tokens = 50_000
    ; one_hour_input_tokens = 0
    ; twelve_hour_input_tokens = 0
    }
  in
  let estimate input_tokens output_tokens =
    estimate_cost
      ~pricing
      ~cache_writes:Provider_default
      ~input_tokens
      ~output_tokens
      ~cache_creation_input_tokens:50_000
      ~cache_read_input_tokens:100_000
      ~cache_write_breakdown
      ()
  in
  (match estimate 272_000 1_000 with
   | Estimated cost -> close_enough cost 0.399
   | Incomplete _ -> false)
  &&
  match estimate 300_000 1_000 with
  | Estimated cost -> close_enough cost 0.905
  | Incomplete _ -> false
;;

let%test "a one-hour write on a row without its price stays unpriced" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = Some 1.25
    ; long_context = None
    ; cache_write_1h_multiplier = None
    ; cache_write_12h_multiplier = None
    ; cache_read_multiplier = Some 0.1
    }
  in
  let cost cache_writes =
    estimate_cost ~pricing ~cache_writes ~input_tokens:100 ~output_tokens:10
      ~cache_creation_input_tokens:20 ()
  in
  match cost One_hour, cost Provider_default with
  | Incomplete components, Estimated _ -> components = [ Cache_creation ]
  | (Estimated _ | Incomplete _), (Estimated _ | Incomplete _) -> false
;;

(* The source a request config builds carries that request's lifetime, so the
   response it annotates pays the one-hour price; a source that names none
   pays the default one. *)
let%test "the response cost follows the lifetime its source carries" =
  with_catalog
    [ test_catalog_entry ~input:3.0 ~output:15.0 ~cache_write:1.25
        ~cache_write_1h:2.0 ~cache_read:0.1 "lifetime-model"
    ]
    (fun () ->
       let source =
         of_catalog ~catalog:(Catalog_snapshot.models (Catalog_snapshot.current ()))
           ~provider:(Model_catalog.Anonymous_wire Provider_kind.Anthropic)
       in
       let usage : Types.api_usage =
         { input_tokens = 1_000_000
         ; output_tokens = 0
         ; cache_creation_input_tokens = 1_000_000
         ; cache_read_input_tokens = 0
         ; cost_usd = None
         }
       in
       let cost source =
         (annotate_usage_cost ~source ~model_id:"lifetime-model" usage).cost_usd
       in
       option_close_enough 3.75 (cost source)
       && option_close_enough 6.0 (cost (with_cache_writes One_hour source)))
;;

let%test "observed cache tokens expose every missing cache price" =
  let pricing =
    { input_per_million = 3.0
    ; output_per_million = 15.0
    ; cache_write_multiplier = None
    ; long_context = None
    ; cache_write_1h_multiplier = None
    ; cache_write_12h_multiplier = None
    ; cache_read_multiplier = None
    }
  in
  match
    estimate_cost
      ~pricing
      ~cache_writes:Provider_default
      ~input_tokens:100
      ~output_tokens:10
      ~cache_creation_input_tokens:20
      ~cache_read_input_tokens:30
      ()
  with
  | Incomplete components -> components = [ Cache_creation; Cache_read ]
  | Estimated _ -> false
;;

[@@@coverage on]
