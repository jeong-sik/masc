(* Typed tool dispatch outcome.
   See dispatch_outcome.mli for the contract.

   Collapsed from a 5-arm sum to the two arms the system actually
   produces ([Handled] / [No_handler]).  The dropped arms
   ([Rejected_by_capability], [Rejected_by_pre_hook], [Handler_error])
   had zero producers: capability rejection returns an error result
   (classified [Handled]), a pre-hook [Reject] becomes [Some error]
   (classified [Handled]), and handler exceptions are captured as
   [Some (make_err_of_exn ...)] (classified [Handled]).  Keeping
   unproduced arms made illegal states representable but never reached
   (CLAUDE.md anti-pattern #4). *)

type t =
  | Handled
  | No_handler
[@@deriving show, eq]

let to_law = function
  | Handled -> Tool_dispatch_laws.Outcome_handled
  | No_handler -> Tool_dispatch_laws.Outcome_no_handler
;;

let of_law = function
  | Tool_dispatch_laws.Outcome_handled -> Handled
  | Tool_dispatch_laws.Outcome_no_handler -> No_handler
;;

let all_arms = List.map of_law Tool_dispatch_laws.all_dispatch_outcomes

let () =
  assert (List.length all_arms = 2);
  assert (List.for_all (fun arm -> equal (of_law (to_law arm)) arm) all_arms);
  assert (
    List.for_all
      (fun law -> to_law (of_law law) = law)
      Tool_dispatch_laws.all_dispatch_outcomes)
;;

(* The dispatch paths all decide the outcome from the same thing: whether
   the handler produced a result. Delegating to [Tool_dispatch_laws] keeps
   that decision anchored in the verified Rocq proof suite. *)
let of_result_option r = of_law (Tool_dispatch_laws.outcome_of_option r)

let to_string = function
  | Handled -> "handled"
  | No_handler -> "no_handler"
;;

let of_string = function
  | "handled" -> Some Handled
  | "no_handler" -> Some No_handler
  | _unknown -> None
;;
