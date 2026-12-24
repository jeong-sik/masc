(* RFC librarian-call-only-proposes §7.6: the writer narrows what the lane
   refused and widens again as commits pass it. These examples exercise the OCaml caller
   of the decisions extracted from LibrarianWidthLaws.v. *)

open Alcotest
module Width = Masc.Librarian_width

let width_text : Width.width -> string = function
  | All -> "all"
  | Units count -> Printf.sprintf "%d units" (count :> int)
  | Items count -> Printf.sprintf "%d items" (count :> int)
;;

(* What one question carried, and what became of it. *)
type step =
  | Refused of Width.offered
  | Committed of Width.offered * Masc.Librarian_log.within

let item = Masc.Librarian_log.Item { store = Agent_core; at = 0 }

(* The width each step leaves for the next ask. A refusal is of a question
   asked at the width the step before left. *)
let widths steps =
  let step (t, seen) = function
    | Refused offered ->
      let wider =
        match Width.breadth offered with
        | Wider wider -> wider
        | One_item -> failf "a question of %d units carried one item" offered.units
      in
      let t = Width.refused t ~asked:(Width.next t) wider in
      t, width_text (Width.next t) :: seen
    | Committed (offered, within) ->
      let t = Width.committed t (Width.passed offered within) in
      t, width_text (Width.next t) :: seen
  in
  List.rev (snd (List.fold_left step (Width.empty, []) steps))
;;

let carried units head_items : Width.offered = { units; head_items }

(* Halves the units refused, then asks what is left of each range. *)
let test_units_narrow_and_widen () =
  check (list string) "half, half, the rest of the inner range, the rest of the outer, all"
    [ "5 units"; "2 units"; "3 units"; "5 units"; "all" ]
    (widths
       [ Refused (carried 10 3)
       ; Refused (carried 5 3)
       ; Committed (carried 2 3, Whole)
       ; Committed (carried 3 3, Whole)
       ; Committed (carried 5 3, Whole)
       ])
;;

(* A question of one unit goes on to its items, and reading that unit to
   its end empties the items level. *)
let test_one_unit_goes_to_its_items () =
  check (list string) "half the items, half again, the rest, the rest of the outer, all"
    [ "4 items"; "2 items"; "2 items"; "4 items"; "all" ]
    (widths
       [ Refused (carried 1 8)
       ; Refused (carried 1 4)
       ; Committed (carried 1 2, item)
       ; Committed (carried 1 2, item)
       ; Committed (carried 1 4, Whole)
       ])
;;

(* A range partly committed and refused for what is left is another range:
   the next ask is narrower, not the same width again. *)
let test_rest_refused_is_another_range () =
  check (list string) "the rest is refused, so half of the rest"
    [ "4 items"; "4 items"; "2 items" ]
    (widths [ Refused (carried 1 8); Committed (carried 1 4, item); Refused (carried 1 4) ])
;;

(* The bottom is one item: no width is narrower, and the writer does not
   push it. *)
let test_one_item_is_the_bottom () =
  let breadth offered =
    match Width.breadth offered with
    | One_item -> "one item"
    | Wider (_ : Width.wider) -> "wider"
  in
  check (list string) "one unit of one item, then the wider ones"
    [ "one item"; "wider"; "wider" ]
    (List.map breadth [ carried 1 1; carried 1 2; carried 2 1 ])
;;

let test_no_progress_keeps_ranges () =
  let question = carried 1 7 in
  let state =
    match Width.breadth question with
    | One_item -> fail "expected a wider range"
    | Wider wider -> Width.refused Width.empty ~asked:All wider
  in
  List.iter
    (fun passed ->
      let next = Width.next (Width.committed state passed) in
      check string "no progress preserves the item range" "3 items" (width_text next))
    [ Width.Whole_units 0; Head_items 0; Whole_units min_int; Head_items min_int ]
;;

let test_in_flight_after_change () =
  let reject state asked q =
    match Width.breadth q with
    | One_item -> fail "expected wider"
    | Wider wider -> Width.refused state ~asked wider
  in
  let start = reject Width.empty All (carried 1 6) in
  let issued = Width.next start in
  let changed = reject Width.empty issued (carried 1 3) in
  check string "an old item offer can narrow after a declaration" "1 items"
    (width_text (Width.next changed));
  let after = Width.committed changed (Head_items 1) in
  check string "remaining items" "2 items" (width_text (Width.next after));
  let done_ = Width.committed after (Head_items 2) in
  check string "no phantom unit level" "all" (width_text (Width.next done_))
;;

let test_counter_limit () =
  let n = max_int in
  let half = max_int / 2 in
  check (list string) "odd widths and exact positive remainder"
    [ Printf.sprintf "%d units" half; Printf.sprintf "%d units" (n - half); "all" ]
    (widths [ Refused (carried n 1)
            ; Committed (carried half 1, Whole)
            ; Committed (carried (n - half) 1, Whole) ])
;;

(* A backlog is asked in parts, and a refusal inside a part narrows as any
   other does. *)
let test_a_part_carries_at_most_the_setting () =
  let asked t = Width.within ~most:20 (Width.next t) in
  let refuse t offered =
    match Width.breadth offered with
    | One_item -> fail "expected a wider range"
    | Wider wider -> Width.refused t ~asked:(asked t) wider
  in
  let pass t units = Width.committed t (Width.passed (carried units 3) Whole) in
  check string "nothing refused: the first part" "20 units" (width_text (asked Width.empty));
  let narrowed = refuse Width.empty (carried 20 3) in
  check string "the part refused: half of it" "10 units" (width_text (asked narrowed));
  check string "the half passed: the rest of the part" "10 units"
    (width_text (asked (pass narrowed 10)));
  check string "the part passed: the next part" "20 units"
    (width_text (asked (pass (pass narrowed 10) 10)));
  let wide = refuse Width.empty (carried 100 3) in
  check string "a wider range left from before stays within the setting" "20 units"
    (width_text (asked wide));
  let one = refuse Width.empty (carried 1 8) in
  check string "items are inside one unit already" "4 items" (width_text (asked one))
;;

let () =
  run "librarian_width"
    [ ( "width"
      , [ test_case "units narrow and widen" `Quick test_units_narrow_and_widen
        ; test_case "one unit goes to its items" `Quick test_one_unit_goes_to_its_items
        ; test_case "the rest refused is another range" `Quick test_rest_refused_is_another_range
        ; test_case "one item is the bottom" `Quick test_one_item_is_the_bottom
        ; test_case "no progress keeps ranges" `Quick test_no_progress_keeps_ranges
        ; test_case "machine count limit" `Quick test_counter_limit
        ; test_case "a part carries at most the setting" `Quick
            test_a_part_carries_at_most_the_setting
        ; test_case "declaration during item walk" `Quick test_in_flight_after_change
        ] )
    ]
;;
