(** Non-circular exhaustive tests for [Keeper_registry_types_turn_phase] and
    [Keeper_registry_types_decision], verifying all 36 [(from, target)]
    transition pairs, state classifications, active decision
    embedding, and exception formatting against independent literal oracles. *)

open Alcotest
module TP = Keeper_registry_types_turn_phase
module Dec = Keeper_registry_types_decision

let expected_turn_phases : TP.turn_phase list =
  [ TP.Turn_idle
  ; TP.Turn_prompting
  ; TP.Turn_routing
  ; TP.Turn_executing
  ; TP.Turn_finalizing
  ; TP.Turn_exhausted
  ]
;;

let expected_packed_phases : (string * TP.packed_turn_phase) list =
  [ "idle", TP.Packed TP.Turn_idle
  ; "prompting", TP.Packed TP.Turn_prompting
  ; "routing", TP.Packed TP.Turn_routing
  ; "executing", TP.Packed TP.Turn_executing
  ; "finalizing", TP.Packed TP.Turn_finalizing
  ; "exhausted", TP.Packed TP.Turn_exhausted
  ]
;;

let expected_decision_stages : Dec.decision_stage list =
  [ Dec.Decision_undecided
  ; Dec.Decision_guard_ok
  ; Dec.Decision_tool_policy_selected
  ]
;;

let test_turn_phase_enumerations_and_classification () =
  check bool "all_states structural equality" true (TP.all_states = expected_turn_phases);
  List.iteri
    (fun index (phase : TP.turn_phase) ->
      let sym = Printf.sprintf "phase %d" index in
      let exp_idle, exp_active, exp_term =
        match phase with
        | TP.Turn_idle -> true, false, false
        | TP.Turn_prompting | TP.Turn_routing | TP.Turn_executing | TP.Turn_finalizing ->
          false, true, false
        | TP.Turn_exhausted -> false, false, true
      in
      check bool (sym ^ " is_idle") exp_idle (TP.is_idle phase);
      check bool (sym ^ " is_active") exp_active (TP.is_active phase);
      check bool (sym ^ " is_terminal") exp_term (TP.is_terminal phase))
    expected_turn_phases;
  let expected_labels =
    [ "Turn_idle"
    ; "Turn_prompting"
    ; "Turn_routing"
    ; "Turn_executing"
    ; "Turn_finalizing"
    ; "Turn_exhausted"
    ]
  in
  check
    (list string)
    "packed_turn_phase_label"
    expected_labels
    (List.map (fun (_, p) -> TP.packed_turn_phase_label p) expected_packed_phases)
;;

let test_decision_stage_enumerations_and_active_embedding () =
  check bool "all_states structural equality" true (Dec.all_states = expected_decision_stages);
  List.iteri
    (fun index (stage : Dec.decision_stage) ->
      let sym = Printf.sprintf "stage %d" index in
      let exp_idle, exp_active =
        match stage with
        | Dec.Decision_undecided -> true, false
        | Dec.Decision_guard_ok | Dec.Decision_tool_policy_selected -> false, true
      in
      check bool (sym ^ " is_idle") exp_idle (Dec.is_idle stage);
      check bool (sym ^ " is_active") exp_active (Dec.is_active stage);
      check bool (sym ^ " is_terminal") false (Dec.is_terminal stage))
    expected_decision_stages;
  let packed_eq (Dec.Packed a) (Dec.Packed b) =
    match a, b with
    | Dec.Decision_undecided, Dec.Decision_undecided -> true
    | Dec.Decision_guard_ok, Dec.Decision_guard_ok -> true
    | Dec.Decision_tool_policy_selected, Dec.Decision_tool_policy_selected -> true
    | ( Dec.Decision_undecided
      , (Dec.Decision_guard_ok | Dec.Decision_tool_policy_selected) )
    | ( Dec.Decision_guard_ok
      , (Dec.Decision_undecided | Dec.Decision_tool_policy_selected) )
    | ( Dec.Decision_tool_policy_selected
      , (Dec.Decision_undecided | Dec.Decision_guard_ok) ) -> false
  in
  let policy_packed =
    Dec.decision_stage_active_to_packed Dec.Decision_active_tool_policy_selected
  in
  check
    bool
    "Decision_active_tool_policy_selected -> Packed Decision_tool_policy_selected"
    true
    (packed_eq policy_packed (Dec.Packed Dec.Decision_tool_policy_selected));
  check
    bool
    "active decision targets never map to Decision_undecided"
    false
    (packed_eq policy_packed (Dec.Packed Dec.Decision_undecided))
;;

type expected_cell =
  | Exp_idempotent
  | Exp_transition of string
  | Exp_violation of string

let expected_matrix_cell (from_name : string) (to_name : string) : expected_cell =
  if String.equal from_name to_name
  then Exp_idempotent
  else
    let tag = from_name ^ "->" ^ to_name in
    match from_name, to_name with
    | "idle", "prompting" -> Exp_transition tag
    | "idle", ("routing" | "executing" | "finalizing" | "exhausted") -> Exp_violation tag
    | ("prompting" | "routing" | "executing" | "finalizing" | "exhausted"), "idle" ->
      Exp_violation tag
    | "routing", "finalizing" | "exhausted", "finalizing" -> Exp_violation tag
    | "prompting", ("routing" | "executing" | "finalizing" | "exhausted")
    | "routing", ("prompting" | "executing" | "exhausted")
    | "executing", ("prompting" | "routing" | "finalizing" | "exhausted")
    | "finalizing", ("prompting" | "routing" | "executing" | "exhausted")
    | "exhausted", ("prompting" | "routing" | "executing") -> Exp_transition tag
    | _ -> fail ("unexpected phase pair: " ^ tag)
;;

let test_exhaustive_36_cell_transition_matrix () =
  let idempotent_count = ref 0 in
  let transition_count = ref 0 in
  let violation_count = ref 0 in
  List.iter
    (fun (from_name, from_packed) ->
      List.iter
        (fun (to_name, to_packed) ->
          let label = from_name ^ "->" ^ to_name in
          let observed =
            TP.resolve_turn_phase_transition ~from:from_packed ~target:to_packed
          in
          match expected_matrix_cell from_name to_name, observed with
          | Exp_idempotent, TP.Resolved_turn_idempotent -> incr idempotent_count
          | Exp_transition exp_tag, TP.Resolved_turn_transition (Packed_transition tr) ->
            incr transition_count;
            check string ("transition tag " ^ label) exp_tag (TP.Turn_phase_transition.to_tag tr)
          | Exp_violation exp_tag, TP.Resolved_turn_violation v ->
            incr violation_count;
            check
              string
              ("violation tag " ^ label)
              exp_tag
              (TP.turn_phase_transition_spec_violation_to_tag v)
          | Exp_idempotent, (TP.Resolved_turn_transition _ | TP.Resolved_turn_violation _) ->
            fail ("expected idempotent for " ^ label)
          | Exp_transition exp_tag, (TP.Resolved_turn_idempotent | TP.Resolved_turn_violation _) ->
            fail ("expected transition " ^ exp_tag ^ " for " ^ label)
          | Exp_violation exp_tag, (TP.Resolved_turn_idempotent | TP.Resolved_turn_transition _) ->
            fail ("expected violation " ^ exp_tag ^ " for " ^ label))
        expected_packed_phases)
    expected_packed_phases;
  check int "6 idempotent self-loops" 6 !idempotent_count;
  check int "19 valid cross-state transitions" 19 !transition_count;
  check int "11 spec violations" 11 !violation_count;
  check int "36 total matrix cells" 36 (!idempotent_count + !transition_count + !violation_count)
;;

let test_algebraic_gates_and_exception_printer () =
  (* No non-idle phase may transition back to Turn_idle via resolve_turn_phase_transition. *)
  List.iter
    (fun (from_name, from_packed) ->
      if not (String.equal from_name "idle")
      then (
        match
          TP.resolve_turn_phase_transition ~from:from_packed ~target:(TP.Packed TP.Turn_idle)
        with
        | TP.Resolved_turn_violation _ -> ()
        | TP.Resolved_turn_idempotent | TP.Resolved_turn_transition _ ->
          fail (from_name ^ "->idle must be a spec violation")))
    expected_packed_phases;
  (* Finalizing is entered only from Prompting or Executing. *)
  List.iter
    (fun (from_name, from_packed) ->
      if not (String.equal from_name "finalizing")
      then (
        let allowed =
          match
            TP.resolve_turn_phase_transition
              ~from:from_packed
              ~target:(TP.Packed TP.Turn_finalizing)
          with
          | TP.Resolved_turn_transition _ -> true
          | TP.Resolved_turn_idempotent | TP.Resolved_turn_violation _ -> false
        in
        let expected =
          String.equal from_name "prompting" || String.equal from_name "executing"
        in
        check bool ("enter finalizing from " ^ from_name) expected allowed))
    expected_packed_phases;
  (* Registered Printexc printer formats typed violation identically. *)
  let formatted =
    try
      TP.raise_turn_phase_transition_violation
        ~where:"set_turn_phase"
        ~from:(TP.Packed TP.Turn_idle)
        ~to_:(TP.Packed TP.Turn_executing)
        ~violation:TP.Idle_to_executing
    with
    | exn -> Printexc.to_string exn
  in
  check
    string
    "Printexc printer message"
    "set_turn_phase: invalid turn_phase transition Turn_idle -> Turn_executing (spec_violation=idle->executing)"
    formatted
;;

let () =
  run
    "keeper_turn_phase"
    [ ( "enumerations"
      , [ test_case
            "turn phase enumeration and three-way partition"
            `Quick
            test_turn_phase_enumerations_and_classification
        ; test_case
            "decision stage enumeration and active embedding"
            `Quick
            test_decision_stage_enumerations_and_active_embedding
        ] )
    ; ( "transitions"
      , [ test_case
            "exhaustive 6x6 = 36-cell transition matrix oracle"
            `Quick
            test_exhaustive_36_cell_transition_matrix
        ; test_case
            "idle/finalizing algebraic gates and Printexc violation printer"
            `Quick
            test_algebraic_gates_and_exception_printer
        ] )
    ]
;;
