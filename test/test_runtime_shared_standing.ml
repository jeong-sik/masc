(* The server decides what is held of an account, by the order in which notes
   reach it. Whatever another process saw before, it holds the same once the
   server has told it: also over the wire, and from nothing. *)
module Quota = Runtime_quota_window
module Credential = Runtime_credential_refusal
module Shared = Runtime_shared_standing
module Codec = Server_keeper_lending_codec
module Wire = Keeper_process_lending_wire

let scope = Quota.scope_of_provider_row ~provider_id:"shared"

(* Between the steps, which are 10 apart, and long after them. *)
let moments = 1.0e6 :: List.init 14 (fun index -> float_of_int (index * 7))
let nobody_refused = Credential.For_testing.snapshot ()

let forget () =
  Quota.reset_for_testing ();
  Credential.For_testing.restore nobody_refused
;;

(* What a walk and the screens read. *)
let view () =
  ( List.map (fun now -> Quota.rest ~scope ~now, Quota.read ~scope ~now) moments
  , Credential.refused ~scope
  , Credential.held_for_person ~scope )
;;

let over_the_wire standing =
  Codec.standing_to_wire standing |> Wire.standing_to_yojson |> Yojson.Safe.to_string
  |> Yojson.Safe.from_string |> Wire.standing_of_yojson
  |> Fun.flip Result.bind Codec.standing_of_wire
  |> function
  | Ok standing -> standing
  | Error detail -> Alcotest.fail detail
;;

(* Whether the account is told of again is decided by what is held against it. *)
let apply noted =
  let before = view () in
  let changed = Shared.apply noted in
  if (not changed) && view () <> before
  then Alcotest.fail "a note changed the standing and did not say so"
;;

let rec orders = function
  | [] -> [ [] ]
  | notes ->
    List.concat_map
      (fun first ->
         List.map (List.cons first) (orders (List.filter (fun note -> note != first) notes)))
      notes
;;

let steps =
  let spent source now = Quota.note_observed_exhausted_at ~now ~scope ~source in
  let refused refusal at = Credential.note_refused ~scope ~at refusal in
  [ "payment refused", spent Payment_refused
  ; "quota refused", spent Provider_quota_refused
  ; ( "a reset far off"
    , fun now -> Quota.note_exhausted ~scope ~source:Provider_quota_refused ~resets_at:(now +. 25.)
    )
  ; "a reset soon", (fun now -> Quota.note_read_spent_until ~scope ~resets_at:(now +. 8.))
  ; "read as spent", (fun now -> Quota.note_read_without_reset_at ~now ~scope)
  ; "read with room", (fun now -> Quota.note_read_room_left_at ~now ~scope)
  ; "answered", (fun answered_at -> Quota.note_succeeded_at ~answered_at ~scope)
  ; "a small request answered", (fun sent_at -> Quota.note_small_request_answered ~sent_at ~scope)
  ; "credential rejected", refused Credential_rejected
  ; "refused without a reason", refused Refused_without_reason
  ; "every request refused", refused Every_request_refused
  ; "credential accepted", (fun answered_at -> Credential.note_answered_at ~answered_at ~scope)
  ]
;;

let histories =
  List.concat_map
    (fun one ->
       List.concat_map
         (fun two -> [ one; two ] :: List.map (fun three -> [ one; two; three ]) steps)
         steps)
    steps
;;

let test_adopted () =
  let made = ref [] in
  Shared.observe (fun noted ~changed:_ -> made := noted :: !made);
  let check history =
    forget ();
    made := [];
    List.iteri (fun index (_, step) -> step (float_of_int ((index + 1) * 10))) history;
    let all_orders = orders (List.rev !made) in
    let as_the_server_has_it =
      List.map
        (fun order ->
           forget ();
           List.iter apply order;
           Option.get (Shared.standing_of (Account scope)), view ())
        all_orders
    in
    List.iter
      (fun (standing, expected) ->
         let same what =
           if view () <> expected
           then
             Alcotest.failf "%s: %s sees it otherwise" (String.concat ", " (List.map fst history))
               what
         in
         let standing = over_the_wire standing in
         forget ();
         ignore (Shared.join standing : bool);
         same "a process that knew nothing";
         List.iter
           (fun order ->
              forget ();
              List.iter apply order;
              Shared.adopt standing;
              same "a process with another order")
           all_orders)
      as_the_server_has_it
  in
  List.iter check histories
;;

let test_worth_telling () =
  forget ();
  let apply noted = Shared.apply (Quota (scope, noted)) in
  let check what expected changed = Alcotest.(check bool) what expected changed in
  check "a first answer" false (apply (Succeeded 10.));
  check "one more" false (apply (Succeeded 20.));
  let refused noted_at : Quota.noted =
    Spent { cause = Refused Payment_refused; noted_at; rests_until = noted_at +. 100. }
  in
  check "a refusal from before the answer" false (apply (refused 15.));
  check "a refusal" true (apply (refused 30.));
  check "the same refusal" false (apply (refused 30.));
  check "an answer that settles it" true (apply (Succeeded 40.))
;;

let test_candidate_over_the_wire () =
  let open Runtime_candidate_backpressure in
  let standing =
    Shared.Of_runtime
      { runtime_id = "main"
      ; candidate =
          { backpressure =
              { rate_limit = Some (Unknown_scope_rate_limit { noted_at = 10.; retry_after = Some 5. })
              ; failed_attempt =
                  Some
                    (Failed_attempt
                       { noted_at = 12.
                       ; failure = Provider_capacity
                       ; recorded_by = keeper_recorder ~keeper_name:"one"
                       })
              }
          ; waits = [ { noted_at = 9.; seconds = 90. }; { noted_at = 10.; seconds = 5. } ]
          ; cleared_before = Some 8.
          ; answered = Some { started_at = Some 8.; at = 9.5 }
          }
      }
  in
  Alcotest.(check bool) "it is the same" true (over_the_wire standing = standing)
;;

let () =
  Alcotest.run "one standing for several processes"
    [ ( "accounts"
      , [ Alcotest.test_case "the order of the server holds everywhere" `Quick test_adopted
        ; Alcotest.test_case "what changed is told, one more answer is not" `Quick
            test_worth_telling
        ; Alcotest.test_case "a candidate over the wire" `Quick test_candidate_over_the_wire
        ] )
    ]
;;
