open Alcotest

module L = Server_state_product_laws

let test_enumerations_and_initial () =
  check int "4 lifecycle phases" 4 (List.length L.all_lifecycle_phases);
  check int "3 lifecycle events" 3 (List.length L.all_lifecycle_events);
  check int "2 readiness phases" 2 (List.length L.all_readiness_phases);
  check int "2 readiness events" 2 (List.length L.all_readiness_events);
  check int "3 invariant violations" 3 (List.length L.all_invariant_violations);
  check int "4 startup phases" 4 (List.length L.all_startup_phases);
  check bool "initial ok" true (L.product_invariants_ok L.initial_product_core);
  check bool "initial violations empty" true
    (L.check_product_violations L.initial_product_core = [])

let test_lifecycle_and_readiness_edges () =
  let applied_count = ref 0 in
  List.iter
    (fun cur ->
       List.iter
         (fun ev ->
            match L.lifecycle_apply_event cur ev with
            | L.Lt_applied _ -> incr applied_count
            | L.Lt_ignored (p, e) ->
              check bool "ignored preserves cur" true (p = cur && e = ev))
         L.all_lifecycle_events)
    L.all_lifecycle_phases;
  check int "exact 3 applied lifecycle edges" 3 !applied_count;
  List.iter
    (fun ev ->
       check bool "stopped absorbs all events" true
         (L.lifecycle_apply_event L.Lp_stopped ev = L.Lt_ignored (L.Lp_stopped, ev)))
    L.all_lifecycle_events;
  check bool "not_ready -> ready" true
    (L.readiness_apply_event L.Rp_not_ready L.Re_set_ready = L.Rt_applied L.Rp_ready);
  check bool "ready -> not_ready" true
    (L.readiness_apply_event L.Rp_ready L.Re_set_not_ready = L.Rt_applied L.Rp_not_ready);
  check bool "ready ignores set_ready" true
    (L.readiness_apply_event L.Rp_ready L.Re_set_ready = L.Rt_ignored (L.Rp_ready, L.Re_set_ready))

let test_cross_dimension_invariants_and_steps () =
  let valid_count = ref 0 in
  List.iter
    (fun pc_lifecycle ->
       List.iter
         (fun pc_has_pending ->
            List.iter
              (fun pc_readiness ->
                 let s = { L.pc_lifecycle; pc_has_pending; pc_readiness; pc_has_error = false } in
                 let ok = L.product_invariants_ok s in
                 if ok then incr valid_count;
                 List.iter
                   (fun ev ->
                      match L.step_lifecycle_core s ev with
                      | L.Csr_ok s' -> check bool "step_lifecycle ok" true (L.product_invariants_ok s')
                      | L.Csr_err vs -> check bool "nonempty violations" true (vs <> []))
                   L.all_lifecycle_events;
                 List.iter
                   (fun ev ->
                      match L.step_readiness_core s ev with
                      | L.Csr_ok s' -> check bool "step_readiness ok" true (L.product_invariants_ok s')
                      | L.Csr_err vs -> check bool "nonempty violations" true (vs <> []))
                   L.all_readiness_events;
                 List.iter
                   (fun pend' ->
                      match L.step_lazy_core s pend' with
                      | L.Csr_ok s' -> check bool "step_lazy ok" true (L.product_invariants_ok s')
                      | L.Csr_err vs -> check bool "nonempty violations" true (vs <> []))
                   [ false; true ])
              L.all_readiness_phases)
         [ false; true ])
    L.all_lifecycle_phases;
  check int "exact 11 valid states out of 16 (2 Booting + 4 Serving + 4 Draining + 1 Stopped)" 11 !valid_count;
  (* Multi-violation ordering check: Stopped + Ready + Pending triggers I2 then I3 *)
  let bad =
    { L.pc_lifecycle = L.Lp_stopped
    ; pc_has_pending = true
    ; pc_readiness = L.Rp_ready
    ; pc_has_error = false
    }
  in
  check bool "exact multi-violation order [I2; I3]" true
    (L.check_product_violations bad = [ L.Iv_stopped_while_ready; L.Iv_pending_while_stopped ])

let test_derive_startup_phase_exhaustive () =
  List.iter
    (fun pc_lifecycle ->
       List.iter
         (fun pc_has_pending ->
            List.iter
              (fun pc_readiness ->
                 List.iter
                   (fun pc_has_error ->
                      let s = { L.pc_lifecycle; pc_has_pending; pc_readiness; pc_has_error } in
                      let p = L.derive_startup_phase s in
                      let expected =
                        match pc_lifecycle, pc_has_error, pc_has_pending, pc_readiness with
                        | L.Lp_booting, _, _, _ -> L.Sp_blocking
                        | L.Lp_serving, true, _, L.Rp_ready -> L.Sp_degraded
                        | L.Lp_serving, false, true, L.Rp_ready -> L.Sp_lazy
                        | L.Lp_serving, false, false, L.Rp_ready -> L.Sp_ready
                        | L.Lp_draining, _, _, L.Rp_ready -> L.Sp_ready
                        | L.Lp_draining, _, _, L.Rp_not_ready -> L.Sp_blocking
                        | L.Lp_stopped, _, _, _ -> L.Sp_blocking
                        | L.Lp_serving, _, _, L.Rp_not_ready -> L.Sp_blocking
                      in
                      check bool "derive_startup_phase exact match" true (p = expected))
                   [ false; true ])
              L.all_readiness_phases)
         [ false; true ])
    L.all_lifecycle_phases

let () =
  run "server_state_product_laws"
    [ ( "laws"
      , [ test_case "enumerations and initial" `Quick test_enumerations_and_initial
        ; test_case "lifecycle and readiness edges" `Quick test_lifecycle_and_readiness_edges
        ; test_case "cross-dimension invariants and steps" `Quick
            test_cross_dimension_invariants_and_steps
        ; test_case "derive_startup_phase exhaustive 32 cells" `Quick
            test_derive_startup_phase_exhaustive
        ] )
    ]
