module Q = Keeper_event_queue

let stimulus n urgency : Q.stimulus =
  { post_id = string_of_int n; urgency; arrived_at = float_of_int n; payload = Bootstrap }

let item =
  Alcotest.testable
    (fun fmt (s : Q.stimulus) -> Format.pp_print_string fmt s.post_id)
    ( = )

let check_view q expected =
  let first = match expected with [] -> None | x :: _ -> Some x in
  Alcotest.(check (option item)) "the first pending item" first (Q.peek q);
  Alcotest.(check (option item)) "same item on dequeue" first
    (Option.map fst (Q.dequeue q));
  Alcotest.(check int) "count" (List.length expected) (Q.length q);
  Alcotest.(check bool) "empty" (List.is_empty expected) (Q.is_empty q);
  Alcotest.(check (list item)) "read leaves the queue intact" expected (Q.to_list q)
;;

let restore q =
  match Q.queue_of_yojson (Q.queue_to_yojson q) with
  | Ok saved -> saved
  | Error error -> Alcotest.fail error
;;

(* Explore both successors of the same immutable queue. Keeping the
   original catches accidental consumption when a caller only observes. *)
let rec exercise remaining q expected =
  check_view q expected;
  check_view (restore q) expected;
  if remaining > 0 then (
    let next = stimulus remaining Q.Normal in
    exercise (remaining - 1) (Q.enqueue q next) (expected @ [next]);
    (match Q.dequeue q, expected with
     | Some (_, rest), _ :: tail -> exercise (remaining - 1) rest tail
     | None, [] -> ()
     | Some _, [] | None, _ :: _ -> Alcotest.fail "dequeue disagrees with the model");
    check_view q expected)
;;

let priority () =
  let a = stimulus 1 Q.Low in
  let b = stimulus 2 Q.Immediate in
  let c = stimulus 3 Q.Immediate in
  let q = Q.enqueue (Q.enqueue (Q.enqueue Q.empty a) b) c in
  check_view q [a; b; c];
  check_view (Q.sort_by_urgency q) [b; c; a];
  let more = Q.enqueue (restore q) (stimulus 4 Q.Normal) in
  check_view more [a; b; c; stimulus 4 Q.Normal];
  check_view q [a; b; c]
;;

let () =
  Alcotest.run "Keeper pending FIFO"
    [ "observations",
      [ Alcotest.test_case "fork, rotate, restore" `Quick (fun () -> exercise 10 Q.empty [])
      ; Alcotest.test_case "FIFO inspection and urgency selection" `Quick priority
      ] ]
