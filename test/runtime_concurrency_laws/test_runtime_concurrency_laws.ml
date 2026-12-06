open Alcotest
open Runtime_concurrency_laws

let switch_resolution_to_string = function
  | Sr_turn_switch -> "Sr_turn_switch"
  | Sr_root_switch -> "Sr_root_switch"
  | Sr_no_switch -> "Sr_no_switch"

let claim_holder_to_string = function
  | Ch_unclaimed -> "Ch_unclaimed"
  | Ch_owner_job -> "Ch_owner_job"
  | Ch_waiting_job -> "Ch_waiting_job"
  | Ch_abandoned -> "Ch_abandoned"

let claim_actor_to_string = function
  | Ca_owner -> "Ca_owner"
  | Ca_waiter -> "Ca_waiter"

let abandon_decision_to_string = function
  | Ad_abandoned_and_clear -> "Ad_abandoned_and_clear"
  | Ad_keep_for_runner -> "Ad_keep_for_runner"

let stale_origin_to_string = function
  | So_seeded -> "So_seeded"
  | So_computed -> "So_computed"
  | So_timeout -> "So_timeout"

let unfinished_kind_to_string pp_payload = function
  | Uk_gave_up -> "Uk_gave_up"
  | Uk_timed_out p -> Printf.sprintf "Uk_timed_out(%s)" (pp_payload p)
  | Uk_raised -> "Uk_raised"

let stale_restore_action_to_string pp_payload = function
  | Sra_keep_with_backoff -> "Sra_keep_with_backoff"
  | Sra_replace_with_timeout p ->
      Printf.sprintf "Sra_replace_with_timeout(%s)" (pp_payload p)
  | Sra_expire_immediately -> "Sra_expire_immediately"

let switch_resolution_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (switch_resolution_to_string x))
    ( = )

let claim_holder_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (claim_holder_to_string x))
    ( = )

let claim_actor_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (claim_actor_to_string x))
    ( = )

let abandon_decision_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (abandon_decision_to_string x))
    ( = )

let stale_origin_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (stale_origin_to_string x))
    ( = )

let unfinished_unit_t =
  testable
    (fun ppf x ->
      Format.pp_print_string ppf (unfinished_kind_to_string (fun () -> "()") x))
    ( = )

let stale_restore_unit_t =
  testable
    (fun ppf x ->
      Format.pp_print_string ppf
        (stale_restore_action_to_string (fun () -> "()") x))
    ( = )

let stale_restore_pair_t =
  testable
    (fun ppf x ->
      Format.pp_print_string ppf
        (stale_restore_action_to_string
           (fun (role, sec) -> Printf.sprintf "%s,%.1f" role sec)
           x))
    ( = )

let rec is_nodup = function
  | [] -> true
  | x :: xs -> (not (List.mem x xs)) && is_nodup xs

let test_enumerations () =
  check int "all_switch_resolutions length" 3
    (List.length all_switch_resolutions);
  check (list switch_resolution_t) "all_switch_resolutions order"
    [ Sr_turn_switch; Sr_root_switch; Sr_no_switch ]
    all_switch_resolutions;
  check bool "all_switch_resolutions nodup" true
    (is_nodup all_switch_resolutions);

  check int "all_claim_holders length" 4 (List.length all_claim_holders);
  check (list claim_holder_t) "all_claim_holders order"
    [ Ch_unclaimed; Ch_owner_job; Ch_waiting_job; Ch_abandoned ]
    all_claim_holders;
  check bool "all_claim_holders nodup" true (is_nodup all_claim_holders);

  check int "all_claim_actors length" 2 (List.length all_claim_actors);
  check (list claim_actor_t) "all_claim_actors order"
    [ Ca_owner; Ca_waiter ] all_claim_actors;
  check bool "all_claim_actors nodup" true (is_nodup all_claim_actors);

  check int "all_abandon_decisions length" 2 (List.length all_abandon_decisions);
  check (list abandon_decision_t) "all_abandon_decisions order"
    [ Ad_abandoned_and_clear; Ad_keep_for_runner ]
    all_abandon_decisions;
  check bool "all_abandon_decisions nodup" true (is_nodup all_abandon_decisions);

  check int "all_stale_origins length" 3 (List.length all_stale_origins);
  check (list stale_origin_t) "all_stale_origins order"
    [ So_seeded; So_computed; So_timeout ]
    all_stale_origins;
  check bool "all_stale_origins nodup" true (is_nodup all_stale_origins);

  check int "all_unfinished_unit length" 3 (List.length all_unfinished_unit);
  check (list unfinished_unit_t) "all_unfinished_unit order"
    [ Uk_gave_up; Uk_timed_out (); Uk_raised ]
    all_unfinished_unit;
  check bool "all_unfinished_unit nodup" true (is_nodup all_unfinished_unit);

  check int "all_stale_restore_unit length" 3
    (List.length all_stale_restore_unit);
  check (list stale_restore_unit_t) "all_stale_restore_unit order"
    [ Sra_keep_with_backoff; Sra_replace_with_timeout (); Sra_expire_immediately ]
    all_stale_restore_unit;
  check bool "all_stale_restore_unit nodup" true
    (is_nodup all_stale_restore_unit)

let test_switch_resolution () =
  check switch_resolution_t "(true, true) -> turn" Sr_turn_switch
    (resolve_switch_source true true);
  check switch_resolution_t "(true, false) -> turn" Sr_turn_switch
    (resolve_switch_source true false);
  check switch_resolution_t "(false, true) -> root" Sr_root_switch
    (resolve_switch_source false true);
  check switch_resolution_t "(false, false) -> none" Sr_no_switch
    (resolve_switch_source false false);

  let calls = ref 0 in
  let read_root () =
    incr calls;
    Some "root"
  in
  check (option string) "Some turn skips root thunk" (Some "turn")
    (resolve_switch_lazy (Some "turn") read_root);
  check int "read_root call count stays 0" 0 !calls;

  check (option string) "None evaluates root thunk" (Some "root")
    (resolve_switch_lazy None read_root);
  check int "read_root call count is 1" 1 !calls;

  let none_calls = ref 0 in
  let read_none () =
    incr none_calls;
    None
  in
  check (option string) "None with absent root returns None" None
    (resolve_switch_lazy None read_none);
  check int "read_none call count is 1" 1 !none_calls

let test_claim_holder_and_abandon () =
  check claim_holder_t "owner actor maps to Ch_owner_job" Ch_owner_job
    (holder_of_actor Ca_owner);
  check claim_holder_t "waiter actor maps to Ch_waiting_job" Ch_waiting_job
    (holder_of_actor Ca_waiter);

  List.iter
    (fun cur ->
      List.iter
        (fun actor ->
          let expected =
            match cur with
            | Ch_unclaimed -> Some (holder_of_actor actor)
            | Ch_owner_job | Ch_waiting_job | Ch_abandoned -> None
          in
          let label =
            Printf.sprintf "try_claim_holder (%s, %s)"
              (claim_holder_to_string cur)
              (claim_actor_to_string actor)
          in
          check (option claim_holder_t) label expected
            (try_claim_holder cur actor))
        all_claim_actors)
    all_claim_holders;

  check abandon_decision_t "abandon Ch_unclaimed clears" Ad_abandoned_and_clear
    (decide_owner_abandon Ch_unclaimed);
  check abandon_decision_t "abandon Ch_owner_job keeps" Ad_keep_for_runner
    (decide_owner_abandon Ch_owner_job);
  check abandon_decision_t "abandon Ch_waiting_job keeps" Ad_keep_for_runner
    (decide_owner_abandon Ch_waiting_job);
  check abandon_decision_t "abandon Ch_abandoned keeps" Ad_keep_for_runner
    (decide_owner_abandon Ch_abandoned);

  List.iter
    (fun a1 ->
      match try_claim_holder Ch_unclaimed a1 with
      | None -> fail "unclaimed slot must admit first actor"
      | Some h1 ->
          check abandon_decision_t "winner protected from abandon"
            Ad_keep_for_runner (decide_owner_abandon h1);
          List.iter
            (fun a2 ->
              check (option claim_holder_t) "second claim rejected" None
                (try_claim_holder h1 a2))
            all_claim_actors)
    all_claim_actors

let test_decide_stale_restore () =
  let payload = ("owner", 5.0) in
  let inputs = [ Uk_gave_up; Uk_timed_out payload; Uk_raised ] in
  List.iter
    (fun origin ->
      List.iter
        (fun unfinished ->
          let expected =
            match origin, unfinished with
            | (So_computed | So_timeout), (Uk_gave_up | Uk_timed_out _ | Uk_raised)
            | So_seeded, Uk_gave_up ->
                Sra_keep_with_backoff
            | So_seeded, Uk_timed_out p -> Sra_replace_with_timeout p
            | So_seeded, Uk_raised -> Sra_expire_immediately
          in
          let label =
            Printf.sprintf "decide_stale_restore (%s, %s)"
              (stale_origin_to_string origin)
              (unfinished_kind_to_string
                 (fun (role, sec) -> Printf.sprintf "%s,%.1f" role sec)
                 unfinished)
          in
          let actual = decide_stale_restore origin unfinished in
          check stale_restore_pair_t label expected actual;
          let is_expire =
            match actual with
            | Sra_expire_immediately -> true
            | Sra_keep_with_backoff | Sra_replace_with_timeout _ -> false
          in
          check bool (label ^ " expire iff (So_seeded, Uk_raised)")
            (origin = So_seeded && unfinished = Uk_raised)
            is_expire)
        inputs)
    all_stale_origins

let () =
  run "Runtime_concurrency_laws"
    [
      ("enumerations", [ test_case "complete and nodup" `Quick test_enumerations ]);
      ("switch", [ test_case "source and lazy fallback" `Quick test_switch_resolution ]);
      ("claim_holder", [ test_case "single winner and abandon" `Quick test_claim_holder_and_abandon ]);
      ("stale_restore", [ test_case "3x3 matrix and payload" `Quick test_decide_stale_restore ]);
    ]
