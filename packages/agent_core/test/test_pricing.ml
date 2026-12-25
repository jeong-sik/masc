open Agent_core_test_deps
open Llm_provider
open Pricing

let admit_fixture_catalogs ~models =
  match Catalog_snapshot.of_model_catalog models with
  | Ok snapshot -> snapshot
  | Error error -> failwith (Catalog_snapshot.error_to_string error)
;;

let close_enough a b = Float.abs (a -. b) < 1e-9

let option_close_enough expected = function
  | Some actual -> close_enough expected actual
  | None -> false
;;

let test_catalog_entry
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

let with_catalog entries f =
  let original = Catalog_snapshot.current () in
  let catalog =
    Model_catalog.of_toml_string ~source:"pricing inline fixture"
      (String.concat "\n" entries)
    |> Result.get_ok
  in
  Catalog_snapshot.publish (admit_fixture_catalogs ~models:(Some (catalog)));
  Fun.protect
    ~finally:(fun () ->
      Catalog_snapshot.publish original)
    f
;;

let rules =
  [ holds "catalog-declared pricing is returned" (fun () ->
      with_catalog
        [ test_catalog_entry
            ~input:3.0
            ~output:15.0
            ~cache_write:1.25
            ~cache_read:0.1
            "declared-model"
        ]
        (fun () ->
           match Agent_core_test_deps.declared_pricing "declared-model" with
           | None -> false
           | Some pricing ->
             close_enough pricing.input_per_million 3.0
             && close_enough pricing.output_per_million 15.0
             && option_close_enough 1.25 pricing.cache_write_multiplier
             && option_close_enough 0.1 pricing.cache_read_multiplier))
  ; holds "catalog miss remains absent" (fun () ->
      with_catalog
        [ test_catalog_entry ~input:1.0 ~output:2.0 "declared-model" ]
        (fun () -> Agent_core_test_deps.declared_pricing "unknown-model" = None))
  ; holds "partial catalog pricing remains absent" (fun () ->
      with_catalog
        [ test_catalog_entry ~input:1.0 "partial-model" ]
        (fun () -> Agent_core_test_deps.declared_pricing "partial-model" = None))
  ; holds "catalog pricing preserves absent cache multipliers" (fun () ->
      with_catalog
        [ test_catalog_entry ~input:1.0 ~output:2.0 "partial-cache-pricing" ]
        (fun () ->
           match Agent_core_test_deps.declared_pricing "partial-cache-pricing" with
           | Some
               { input_per_million = 1.0
               ; output_per_million = 2.0
               ; cache_write_multiplier = None
               ; long_context = None
               ; cache_write_1h_multiplier = None
               ; cache_write_12h_multiplier = None
               ; cache_read_multiplier = None
               } -> true
           | Some _ | None -> false))
  ; holds "exact provider pricing precedes provider-independent pricing" (fun () ->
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
             ( Agent_core_test_deps.declared_pricing "shared-model"
             , Agent_core_test_deps.declared_pricing ~provider:(Model_catalog.Declared_provider "deepseek") "shared-model" )
           with
           | Some generic, Some exact ->
             close_enough generic.input_per_million 9.0
             && close_enough exact.input_per_million 1.0
           | None, _ | _, None -> false))
  ; holds "an exact incomplete provider row does not fall through to generic pricing" (fun () ->
      with_catalog
        [ test_catalog_entry
            ~input:9.0
            ~output:90.0
            ~cache_write:1.0
            ~cache_read:1.0
            "shared-model"
        ; test_catalog_entry ~provider_name:"ollama_cloud" ~input:0.0 "shared-model"
        ]
        (fun () -> Agent_core_test_deps.declared_pricing ~provider:(Model_catalog.Declared_provider "ollama_cloud") "shared-model" = None))
  ; holds "unknown declared provider cannot borrow provider-independent pricing" (fun () ->
      with_catalog
        [ test_catalog_entry
            ~input:9.0
            ~output:90.0
            ~cache_write:1.0
            ~cache_read:1.0
            "shared-model"
        ]
        (fun () ->
           Agent_core_test_deps.declared_pricing ~provider:(Model_catalog.Declared_provider "unknown") "shared-model" = None))
  ; holds "explicit catalog zero is distinguishable from absence" (fun () ->
      with_catalog
        [ test_catalog_entry
            ~input:0.0
            ~output:0.0
            ~cache_write:1.0
            ~cache_read:1.0
            "declared-free-model"
        ]
        (fun () ->
           match Agent_core_test_deps.declared_pricing "declared-free-model" with
           | Some pricing ->
             close_enough pricing.input_per_million 0.0
             && close_enough pricing.output_per_million 0.0
           | None -> false))
  ; holds "estimate_cost uses declared rates" (fun () ->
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
      | Incomplete _ -> false)
  ; holds "absent cache prices do not block a non-cache estimate" (fun () ->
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
      | Incomplete _ -> false)
  (* 1M input tokens, all of them cache writes, at $3/MTok: $3.75 at the 1.25x
     five-minute price, $6 at the 2x one-hour price. *)
  ; holds "a cache write pays the price of the lifetime it asked for" (fun () ->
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
      | (Estimated _ | Incomplete _), (Estimated _ | Incomplete _) -> false)
  ; holds "cache write lifetimes are priced from their non-overlapping token breakdown" (fun () ->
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
        ; rejected_fields = []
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
      | Incomplete _ -> false)
  ; holds "Anthropic 5m and 1h writes in one response are priced separately" (fun () ->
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
        ; rejected_fields = []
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
      | Incomplete _ -> false)
  ; holds "a contradictory cache-write breakdown stays unpriced" (fun () ->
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
        ; rejected_fields = []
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
      | Estimated _ -> false)
  ; holds "long-context rates apply to the whole request and cache components" (fun () ->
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
        ; rejected_fields = []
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
      | Incomplete _ -> false)
  ; holds "a one-hour write on a row without its price stays unpriced" (fun () ->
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
      | (Estimated _ | Incomplete _), (Estimated _ | Incomplete _) -> false)
  (* The source a request config builds carries that request's lifetime, so the
     response it annotates pays the one-hour price; a source that names none
     pays the default one. *)
  ; holds "the response cost follows the lifetime its source carries" (fun () ->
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
           && option_close_enough 6.0 (cost (with_cache_writes One_hour source))))
  ; holds "observed cache tokens expose every missing cache price" (fun () ->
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
      | Estimated _ -> false)
  ]
;;

let suites = [ "pricing", rules ]
