open Alcotest
module Limit = Masc.Broadcast_limit

(* Sends as many as one minute takes, one second apart from [0]. *)
let filled () =
  let limit = Limit.create () in
  for second = 0 to Limit.per_minute - 1 do
    check (result unit int) "within the limit" (Ok ())
      (Limit.admit limit ~agent_name:"alice" ~now:(float_of_int second))
  done;
  limit
;;

let test_the_next_one_waits_for_the_oldest () =
  let limit = filled () in
  check (result unit int) "until the first is a minute old" (Error 40)
    (Limit.admit limit ~agent_name:"alice" ~now:20.0);
  check (result unit int) "just before" (Error 1)
    (Limit.admit limit ~agent_name:"alice" ~now:59.5);
  check (result unit int) "a minute after the first" (Ok ())
    (Limit.admit limit ~agent_name:"alice" ~now:60.0);
  check (result unit int) "which takes the freed place" (Error 1)
    (Limit.admit limit ~agent_name:"alice" ~now:60.0)
;;

let test_agents_do_not_share_a_limit () =
  let limit = filled () in
  check (result unit int) "another agent still sends" (Ok ())
    (Limit.admit limit ~agent_name:"bob" ~now:20.0)
;;

let () =
  run "Broadcast limit"
    [ ( "a minute"
      , [ test_case "the next one waits for the oldest" `Quick
            test_the_next_one_waits_for_the_oldest
        ; test_case "agents do not share a limit" `Quick test_agents_do_not_share_a_limit
        ] )
    ]
;;
