(* Per-keeper LLM runtime routing via runtime.toml [[runtime.assignments]].

   runtime.toml is the sole SSOT for keeper→runtime
   assignment, keyed by keeper name.  [Keeper_meta_contract.runtime_id_of_meta]
   resolves a keeper's assignment via [Runtime.runtime_id_for_keeper] so it
   reaches the turn driver; an unassigned keeper falls through to
   [[runtime].default]; and the driver's [Runtime.get_runtime_by_id] returns
   [None] for an id that does not materialize, so dispatch fails fast (no silent
   substitution). *)

let () =
  (match Llm_provider.Model_catalog.load_default () with
   | Error msg -> Alcotest.failf "packaged AGENT_CORE models.toml should load: %s" msg
   | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)))));
  Alcotest.run
    "runtime_per_keeper_routing"
    (List.concat
       [ Test_runtime_per_keeper_routing_assignment.suites
       ; Test_runtime_per_keeper_routing_capacity.suites
       ; Test_runtime_per_keeper_routing_inventory.suites
       ; Test_runtime_per_keeper_routing_orders.suites
       ])
