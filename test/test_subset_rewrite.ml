(** The shell runs the line, so most constructs need no advice at all.

    Exactly one construct has a move, and inventing one for the rest sends a
    caller to rewrite code that works -- which happened on 2026-08-31 to a
    keeper told "this tool runs no shell" about a working [$PWD]. *)

module Rewrite = Keeper_tooling.Subset_rewrite
module Gate = Masc_exec_command_gate.Shell_command_gate

(* The advice sentences this suite asserts moved out of the .ml sources into
   config/prompts/subset_rewrite.md, rendered through the prompt registry. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let every_construct : Masc_exec.Parsed.reason_too_complex list =
  [ `Heredoc
  ; `Here_string
  ; `Cmd_subst
  ; `Shell_builtin "eval"
  ; `Proc_subst
  ; `Subshell
  ; `Arith_expansion
  ; `Param_expansion
  ; `Control_flow
  ; `Function_def
  ; `Glob_brace
  ; `Background
  ; `Redirect
  ]
;;

(* [every_construct] is written by hand, so an arm added to the reason type
   would be checked everywhere the compiler looks and skipped here, which is
   the one place that claims to cover all of them. This witness makes that a
   compile error: add the arm below and to the list above together. *)
let _every_construct_is_listed : Masc_exec.Parsed.reason_too_complex -> unit
  = function
  | `Heredoc
  | `Here_string
  | `Cmd_subst
  | `Shell_builtin _
  | `Proc_subst
  | `Subshell
  | `Arith_expansion
  | `Param_expansion
  | `Control_flow
  | `Function_def
  | `Glob_brace
  | `Background
  | `Redirect
  (* Deliberately not in [every_construct]: the test below asserts it is the
     one construct with no rewrite, so it is applied separately. *)
  | `Unknown_construct _ -> ()
;;

let rewrite_of construct = Rewrite.of_reason (Gate.Unsupported_construct construct)

let test_no_construct_has_a_move () =
  List.iter
    (fun construct ->
       match rewrite_of construct with
       | Rewrite.Unrepresentable _ -> ()
       | other ->
         Alcotest.failf
           "a shell runs this construct, so advising %s sends the caller to \
            rewrite working code"
           (Rewrite.tag other))
    every_construct;
  match rewrite_of (`Unknown_construct "whatever this is") with
  | Rewrite.Unrepresentable _ -> ()
  | other ->
    Alcotest.failf
      "a construct the parser could not name has nothing to suggest, got %s"
      (Rewrite.tag other)
;;

let tag_is construct expected =
  Alcotest.(check string) (Rewrite.to_string (rewrite_of construct)) expected
    (Rewrite.tag (rewrite_of construct))
;;

let test_each_rewrite_names_the_right_move () =
  (* A shell runs each of these, so there is no other call to name. *)
  List.iter
    (fun construct -> tag_is construct "unrepresentable")
    [ `Background
    ; `Heredoc
    ; `Here_string
    ; `Cmd_subst
    ; `Shell_builtin "eval"
    ; `Param_expansion
    ; `Arith_expansion
    ; `Glob_brace
    ; `Subshell
    ; `Proc_subst
    ; `Control_flow
    ; `Function_def
    ; `Redirect
    ]
;;

let test_a_nested_pipeline_is_flattened_not_refused () =
  match Rewrite.of_reason Gate.Unsupported_nested_pipeline with
  | Rewrite.Move_to_field { field = Rewrite.Connector; _ } -> ()
  | other ->
    Alcotest.failf
      "a nested pipeline is written as one flat pipeline, got %s"
      (Rewrite.tag other)
;;

let () =
  Alcotest.run
    "subset_rewrite"
    [ ( "taxonomy"
      , [ Alcotest.test_case
            "no construct has a move"
            `Quick
            test_no_construct_has_a_move
        ; Alcotest.test_case
            "each rewrite names the right move"
            `Quick
            test_each_rewrite_names_the_right_move
        ; Alcotest.test_case
            "a nested pipeline is flattened, not refused"
            `Quick
            test_a_nested_pipeline_is_flattened_not_refused
        ] )
    ]
;;
