(** Test-only dependency bundle for the imported agent core suites. *)

(** One case that passes when [rule ()] is true. *)
let holds name rule =
  Alcotest.test_case name `Quick (fun () -> Alcotest.(check bool) name true (rule ()))
;;

(** Set [name] while [f] runs, then put back what it held. *)
let with_env name value f =
  let original = Sys.getenv_opt name in
  let restore () =
    match original with
    | None -> Unix.unsetenv name
    | Some value -> Unix.putenv name value
  in
  Fun.protect ~finally:restore (fun () ->
    Unix.putenv name value;
    f ())
;;

let admit_catalogs ~models =
  match Llm_provider.Catalog_snapshot.of_model_catalog models with
  | Ok snapshot -> snapshot
  | Error error -> failwith (Llm_provider.Catalog_snapshot.error_to_string error)

(** The config a runtime makes for a provider [snapshot] declares: the row's
    connection with the policy resolved from that same snapshot. *)
let selected_config ~model_id snapshot provider_id =
  let open Llm_provider in
  match Catalog_snapshot.find snapshot provider_id with
  | None -> Alcotest.failf "no provider %S in the catalog" provider_id
  | Some entry ->
    Provider_config.make
      ~kind:entry.kind
      ~provider_id:entry.id
      ~model_id
      ~base_url:entry.base_url
      ~request_path:entry.request_path
      ()
    |> Provider_config.with_request_policy
         (Capabilities.resolve_snapshot_request_policy
            ~snapshot
            ~wire:entry.kind
            ~provider_id:entry.id
            ~model_id)
;;

(** What the published catalog charges for [model_id] when [provider] serves it.
    An anonymous native wire, the default, reads the rows no provider owns. *)
let declared_pricing
      ?(provider = Llm_provider.Model_catalog.Anonymous_wire Llm_provider.Provider_kind.Anthropic)
      model_id
  =
  let open Llm_provider in
  Capabilities.resolve_request_policy ~wire:Provider_kind.Anthropic ~provider ~model_id
  |> Capabilities.request_policy_pricing_source
  |> fun source -> Pricing.pricing_for_model source model_id
;;
