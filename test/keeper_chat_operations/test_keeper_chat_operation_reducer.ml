open Alcotest

module Operation = Keeper_chat_operation
module Reducer = Keeper_chat_operation_reducer

let id_exn raw =
  match Operation.Operation_id.of_string raw with
  | Ok id -> id
  | Error detail -> fail detail
;;

let valid_digest_initial = String.make 64 'a'
let valid_digest_edited = String.make 64 'b'
let invalid_digest_short = String.make 63 'c'
let initial_input = `Assoc [ "text", `String "initial" ]
let edited_input = `Assoc [ "text", `String "edited" ]
let source_json = `Assoc [ "kind", `String "dashboard"; "identity", `String "alice" ]

let base_failure kind detail : Operation.failure =
  { kind; detail; outcome_ref = Some "trace-err" }
;;

let test_failure_kinds_and_terminal_classification () =
  let expected_failure_kinds =
    [ Operation.Interrupted_by_restart
    ; Operation.Turn_cancelled
    ; Operation.Turn_exception
    ; Operation.Store_unavailable
    ; Operation.No_queued_operation
    ; Operation.Invalid_input
    ; Operation.Turn_invariant
    ; Operation.Delivery_failed
    ]
  in
  check
    (list string)
    "exact 8 failure kinds in canonical order"
    (List.map Operation.failure_kind_to_string expected_failure_kinds)
    (List.map Operation.failure_kind_to_string Operation.all_failure_kinds);
  List.iter
    (fun (label, state, expected_terminal) ->
      check bool label expected_terminal (Operation.is_terminal state))
    [ "Queued is non-terminal", Operation.Queued, false
    ; "Running is non-terminal", Operation.Running { started_at = 10.0 }, false
    ; ( "Succeeded is terminal"
      , Operation.Succeeded { completed_at = 20.0; outcome_ref = "ok-1" }
      , true )
    ; ( "Failed is terminal"
      , Operation.Failed
          { completed_at = 20.0; failure = base_failure Operation.Turn_exception "boom" }
      , true )
    ; "Cancelled is terminal", Operation.Cancelled { completed_at = 20.0 }, true
    ]
;;

type role_spec =
  | Spec_standalone
  | Spec_leader
  | Spec_member

type state_spec =
  | Spec_queued
  | Spec_running
  | Spec_succeeded
  | Spec_failed
  | Spec_cancelled

type cmd_spec =
  | Spec_start of bool
  | Spec_requeue
  | Spec_edit of bool
  | Spec_move of bool
  | Spec_cancel of bool
  | Spec_succeed of bool * bool
  | Spec_fail of bool * bool

type expected_outcome =
  | Exp_ok of
      { next_state : state_spec
      ; expected_input : Yojson.Safe.t option
      ; expected_digest : string
      ; expected_sequence : int64
      }
  | Exp_err of Reducer.error

let mk_operation role state_spec : Operation.t =
  let op_id = id_exn "op-leader-1" in
  let member_id = id_exn "op-member-2" in
  let operation_id, batch_membership =
    match role with
    | Spec_standalone -> op_id, None
    | Spec_leader ->
      op_id, Some { Operation.execution_id = op_id; input_digest = valid_digest_initial }
    | Spec_member ->
      member_id, Some { Operation.execution_id = op_id; input_digest = valid_digest_initial }
  in
  let state, input =
    match state_spec with
    | Spec_queued -> Operation.Queued, Some initial_input
    | Spec_running -> Operation.Running { started_at = 100.0 }, Some initial_input
    | Spec_succeeded ->
      Operation.Succeeded { completed_at = 110.0; outcome_ref = "done-0" }, None
    | Spec_failed ->
      ( Operation.Failed
          { completed_at = 110.0
          ; failure = base_failure Operation.Turn_exception "prior"
          }
      , None )
    | Spec_cancelled -> Operation.Cancelled { completed_at = 110.0 }, None
  in
  { operation_id
  ; batch_membership
  ; admission_digest = "admission-fixed"
  ; execution_digest = valid_digest_initial
  ; sequence = 5L
  ; source = source_json
  ; input
  ; state
  ; created_at = 50.0
  }
;;

let mk_command = function
  | Spec_start true -> Reducer.Start { started_at = 120.0 }
  | Spec_start false -> Reducer.Start { started_at = -1.0 }
  | Spec_requeue -> Reducer.Requeue_continuation
  | Spec_edit true ->
    Reducer.Edit_queued { input = edited_input; execution_digest = valid_digest_edited }
  | Spec_edit false ->
    Reducer.Edit_queued { input = edited_input; execution_digest = invalid_digest_short }
  | Spec_move true -> Reducer.Move_queued { sequence = 42L }
  | Spec_move false -> Reducer.Move_queued { sequence = -1L }
  | Spec_cancel true -> Reducer.Cancel_queued { completed_at = 130.0 }
  | Spec_cancel false -> Reducer.Cancel_queued { completed_at = Float.nan }
  | Spec_succeed (t_ok, s_ok) ->
    Reducer.Succeed_running
      { completed_at = (if t_ok then 140.0 else Float.infinity)
      ; outcome_ref = (if s_ok then " outcome-ok " else "   \t\n")
      }
  | Spec_fail (t_ok, s_ok) ->
    Reducer.Fail_running
      { completed_at = (if t_ok then 150.0 else Float.neg_infinity)
      ; failure =
          base_failure
            Operation.Delivery_failed
            (if s_ok then " detail-ok " else "")
      }
;;

(* Independent specification oracle (does not reference Keeper_chat_operation_reducer_laws). *)
let independent_oracle role state_spec cmd_spec : expected_outcome =
  match role with
  | Spec_member ->
    Exp_err
      (Reducer.Invalid_input
         "message belongs to a shared execution; operate on batch_execution_id")
  | Spec_leader ->
    (match cmd_spec with
     | Spec_edit _ ->
       Exp_err (Reducer.Invalid_input "shared execution input is already frozen")
     | _ ->
       (match cmd_spec, state_spec with
        | Spec_start true, Spec_queued ->
          Exp_ok
            { next_state = Spec_running
            ; expected_input = Some initial_input
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 5L
            }
        | Spec_start false, Spec_queued ->
          Exp_err (Reducer.Invalid_input "started_at must be a finite non-negative timestamp")
        | Spec_requeue, Spec_running ->
          Exp_ok
            { next_state = Spec_queued
            ; expected_input = Some initial_input
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 5L
            }
        | Spec_move true, Spec_queued ->
          Exp_ok
            { next_state = Spec_queued
            ; expected_input = Some initial_input
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 42L
            }
        | Spec_move false, Spec_queued ->
          Exp_err (Reducer.Invalid_input "sequence must be non-negative")
        | Spec_cancel true, Spec_queued ->
          Exp_ok
            { next_state = Spec_cancelled
            ; expected_input = None
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 5L
            }
        | Spec_cancel false, Spec_queued ->
          Exp_err
            (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
        | Spec_succeed (false, _), Spec_running ->
          Exp_err
            (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
        | Spec_succeed (true, false), Spec_running ->
          Exp_err (Reducer.Invalid_input "outcome_ref must not be blank")
        | Spec_succeed (true, true), Spec_running ->
          Exp_ok
            { next_state = Spec_succeeded
            ; expected_input = None
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 5L
            }
        | Spec_fail (false, _), Spec_running ->
          Exp_err
            (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
        | Spec_fail (true, false), Spec_running ->
          Exp_err (Reducer.Invalid_input "failure.detail must not be blank")
        | Spec_fail (true, true), Spec_running ->
          Exp_ok
            { next_state = Spec_failed
            ; expected_input = None
            ; expected_digest = valid_digest_initial
            ; expected_sequence = 5L
            }
        | (Spec_start _ | Spec_move _ | Spec_cancel _), _ -> Exp_err Reducer.Not_queued
        | (Spec_requeue | Spec_succeed _ | Spec_fail _), _ -> Exp_err Reducer.Not_running
        | Spec_edit _, _ -> assert false))
  | Spec_standalone ->
    (match cmd_spec, state_spec with
     | Spec_start true, Spec_queued ->
       Exp_ok
         { next_state = Spec_running
         ; expected_input = Some initial_input
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 5L
         }
     | Spec_start false, Spec_queued ->
       Exp_err (Reducer.Invalid_input "started_at must be a finite non-negative timestamp")
     | Spec_requeue, Spec_running ->
       Exp_ok
         { next_state = Spec_queued
         ; expected_input = Some initial_input
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 5L
         }
     | Spec_edit true, Spec_queued ->
       Exp_ok
         { next_state = Spec_queued
         ; expected_input = Some edited_input
         ; expected_digest = valid_digest_edited
         ; expected_sequence = 5L
         }
     | Spec_edit false, Spec_queued ->
       Exp_err (Reducer.Invalid_input "execution_digest must be lowercase SHA-256 hex")
     | Spec_move true, Spec_queued ->
       Exp_ok
         { next_state = Spec_queued
         ; expected_input = Some initial_input
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 42L
         }
     | Spec_move false, Spec_queued ->
       Exp_err (Reducer.Invalid_input "sequence must be non-negative")
     | Spec_cancel true, Spec_queued ->
       Exp_ok
         { next_state = Spec_cancelled
         ; expected_input = None
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 5L
         }
     | Spec_cancel false, Spec_queued ->
       Exp_err
         (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
     | Spec_succeed (false, _), Spec_running ->
       Exp_err
         (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
     | Spec_succeed (true, false), Spec_running ->
       Exp_err (Reducer.Invalid_input "outcome_ref must not be blank")
     | Spec_succeed (true, true), Spec_running ->
       Exp_ok
         { next_state = Spec_succeeded
         ; expected_input = None
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 5L
         }
     | Spec_fail (false, _), Spec_running ->
       Exp_err
         (Reducer.Invalid_input "completed_at must be a finite non-negative timestamp")
     | Spec_fail (true, false), Spec_running ->
       Exp_err (Reducer.Invalid_input "failure.detail must not be blank")
     | Spec_fail (true, true), Spec_running ->
       Exp_ok
         { next_state = Spec_failed
         ; expected_input = None
         ; expected_digest = valid_digest_initial
         ; expected_sequence = 5L
         }
     | (Spec_start _ | Spec_edit _ | Spec_move _ | Spec_cancel _), _ ->
       Exp_err Reducer.Not_queued
     | (Spec_requeue | Spec_succeed _ | Spec_fail _), _ -> Exp_err Reducer.Not_running)
;;

let expected_state_value = function
  | Spec_queued -> Operation.Queued
  | Spec_running -> Operation.Running { started_at = 120.0 }
  | Spec_succeeded ->
    Operation.Succeeded { completed_at = 140.0; outcome_ref = " outcome-ok " }
  | Spec_failed ->
    Operation.Failed
      { completed_at = 150.0
      ; failure = base_failure Operation.Delivery_failed " detail-ok "
      }
  | Spec_cancelled -> Operation.Cancelled { completed_at = 130.0 }
;;

let test_exhaustive_255_cell_matrix () =
  let roles = [ Spec_standalone; Spec_leader; Spec_member ] in
  let states =
    [ Spec_queued; Spec_running; Spec_succeeded; Spec_failed; Spec_cancelled ]
  in
  let cmds =
    [ Spec_start false
    ; Spec_start true
    ; Spec_requeue
    ; Spec_edit false
    ; Spec_edit true
    ; Spec_move false
    ; Spec_move true
    ; Spec_cancel false
    ; Spec_cancel true
    ; Spec_succeed (false, false)
    ; Spec_succeed (false, true)
    ; Spec_succeed (true, false)
    ; Spec_succeed (true, true)
    ; Spec_fail (false, false)
    ; Spec_fail (false, true)
    ; Spec_fail (true, false)
    ; Spec_fail (true, true)
    ]
  in
  let count = ref 0 in
  List.iter
    (fun role ->
      List.iter
        (fun st ->
          List.iter
            (fun cmd_spec ->
              incr count;
              let op = mk_operation role st in
              let cmd = mk_command cmd_spec in
              match independent_oracle role st cmd_spec, Reducer.apply op cmd with
              | Exp_err expected_err, Error actual_err ->
                check
                  string
                  "exact error message"
                  (Reducer.error_to_string expected_err)
                  (Reducer.error_to_string actual_err);
                check bool "exact error variant" true (expected_err = actual_err)
              | Exp_ok exp, Ok next ->
                check
                  bool
                  "exact next state and payload"
                  true
                  (next.state = expected_state_value exp.next_state);
                check bool "input policy applied" true (next.input = exp.expected_input);
                check string "execution_digest" exp.expected_digest next.execution_digest;
                check int64 "sequence" exp.expected_sequence next.sequence;
                check
                  bool
                  "immutable operation_id"
                  true
                  (Operation.Operation_id.equal op.operation_id next.operation_id);
                check
                  bool
                  "immutable batch_membership"
                  true
                  (op.batch_membership = next.batch_membership);
                check string "immutable admission_digest" op.admission_digest next.admission_digest;
                check bool "immutable source" true (op.source = next.source);
                check (float 0.0) "immutable created_at" op.created_at next.created_at;
                if Operation.is_terminal next.state
                then check bool "terminal input scrubbed" true (next.input = None)
              | Exp_ok _, Error err ->
                failf "expected Ok but got Error (%s)" (Reducer.error_to_string err)
              | Exp_err expected_err, Ok _ ->
                failf
                  "expected Error (%s) but got Ok"
                  (Reducer.error_to_string expected_err))
            cmds)
        states)
    roles;
  check int "full 3x5x17 reducer matrix cells" 255 !count
;;

let test_precedence_and_nonblank_preservation () =
  (* 1. Batch leader + Edit_queued fails as frozen BEFORE state/digest checks. *)
  List.iter
    (fun st ->
      let op = mk_operation Spec_leader st in
      let cmd =
        Reducer.Edit_queued
          { input = edited_input; execution_digest = invalid_digest_short }
      in
      check
        bool
        "batch leader edit always frozen regardless of state or digest"
        true
        (Reducer.apply op cmd
         = Error (Reducer.Invalid_input "shared execution input is already frozen")))
    [ Spec_queued; Spec_running; Spec_succeeded; Spec_failed; Spec_cancelled ];
  (* 2. Succeed_running & Fail_running check completed_at BEFORE nonblank text. *)
  let running = mk_operation Spec_standalone Spec_running in
  List.iter
    (fun bad_ts ->
      check
        bool
        "Succeed_running invalid timestamp takes precedence over blank outcome_ref"
        true
        (Reducer.apply
           running
           (Reducer.Succeed_running { completed_at = bad_ts; outcome_ref = "   " })
         = Error
             (Reducer.Invalid_input
                "completed_at must be a finite non-negative timestamp"));
      check
        bool
        "Fail_running invalid timestamp takes precedence over blank failure.detail"
        true
        (Reducer.apply
           running
           (Reducer.Fail_running
              { completed_at = bad_ts
              ; failure = base_failure Operation.Turn_invariant ""
              })
         = Error
             (Reducer.Invalid_input
                "completed_at must be a finite non-negative timestamp")))
    [ Float.nan; -1.0; Float.infinity; Float.neg_infinity ];
  (* 3. Valid nonblank strings preserve surrounding whitespace unchanged. *)
  (match
     Reducer.apply
       running
       (Reducer.Succeed_running { completed_at = 0.0; outcome_ref = "  keep-pad  " })
   with
   | Ok { state = Operation.Succeeded { completed_at; outcome_ref }; input = None; _ } ->
     check (float 0.0) "completed_at 0.0 accepted" 0.0 completed_at;
     check string "outcome_ref preserves original text" "  keep-pad  " outcome_ref
   | Ok _ -> fail "unexpected state or non-None input for Succeed_running"
   | Error err -> fail (Reducer.error_to_string err));
  (match
     Reducer.apply
       running
       (Reducer.Fail_running
          { completed_at = -0.0
          ; failure = base_failure Operation.Turn_cancelled "  keep-detail  "
          })
   with
   | Ok
       { state = Operation.Failed { completed_at; failure = { detail; _ } }
       ; input = None
       ; _
       } ->
     check (float 0.0) "completed_at -0.0 accepted" 0.0 completed_at;
     check string "failure.detail preserves original text" "  keep-detail  " detail
   | Ok _ -> fail "unexpected state or non-None input for Fail_running"
   | Error err -> fail (Reducer.error_to_string err));
  (* 4. Boundary cases: Move_queued at sequence 0L accepted; 65-char digest rejected. *)
  let queued = mk_operation Spec_standalone Spec_queued in
  (match Reducer.apply queued (Reducer.Move_queued { sequence = 0L }) with
   | Ok { sequence = 0L; state = Operation.Queued; input; _ } ->
     check bool "Move_queued 0L preserves input" true (input = Some initial_input)
   | Ok _ -> fail "unexpected operation shape for Move_queued 0L"
   | Error err -> fail (Reducer.error_to_string err));
  check
    bool
    "65-char overlong execution_digest rejected"
    true
    (Reducer.apply
       queued
       (Reducer.Edit_queued
          { input = edited_input; execution_digest = String.make 65 'd' })
     = Error
         (Reducer.Invalid_input "execution_digest must be lowercase SHA-256 hex"))
;;

let () =
  run
    "keeper-chat-operation-reducer"
    [ ( "operation-laws"
      , [ test_case
            "failure kinds and terminal state classification"
            `Quick
            test_failure_kinds_and_terminal_classification
        ] )
    ; ( "reducer-matrix"
      , [ test_case
            "exhaustive 255-cell (role x state x cmd) oracle"
            `Quick
            test_exhaustive_255_cell_matrix
        ; test_case
            "precedence rules and untrimmed nonblank preservation"
            `Quick
            test_precedence_and_nonblank_preservation
        ] )
    ]
;;
