(* What a process tells another of an account gives the other the same view of
   it: in whatever order the notes arrive, more than once, over the wire, and
   as the summary a new connection starts with. *)
module Quota = Runtime_quota_window
module Credential = Runtime_credential_refusal
module Shared = Runtime_shared_standing
module Codec = Server_keeper_lending_codec
module Wire = Keeper_process_lending_wire

let scope = Quota.scope_of_provider_row ~provider_id:"shared"
let moments = [ 0.; 10.; 15.; 20.; 25.; 30.; 40.; 1.0e6 ]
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

let over_the_wire noted =
  Codec.note_to_wire noted |> Wire.note_to_yojson |> Yojson.Safe.to_string
  |> Yojson.Safe.from_string |> Wire.note_of_yojson
  |> Fun.flip Result.bind Codec.note_of_wire
  |> function
  | Ok noted -> noted
  | Error detail -> Alcotest.fail detail
;;

let rec orders = function
  | [] -> [ [] ]
  | notes ->
    List.concat_map
      (fun first ->
         List.map (List.cons first) (orders (List.filter (fun note -> note != first) notes)))
      notes
;;

let check_same what expected notes =
  forget ();
  List.iter (fun noted -> Shared.apply (over_the_wire noted)) notes;
  if view () <> expected then Alcotest.failf "%s: the other process sees it otherwise" what
;;

(* [Shared.all] for the one scope, which no configuration here names. *)
let summary () =
  List.map (fun noted -> Shared.Quota (scope, noted)) (Quota.notes_of ~scope)
  @ List.map (fun noted -> Shared.Credential (scope, noted)) (Credential.notes_of ~scope)
;;

let refused at refusal = Credential.note_refused ~scope ~at refusal
let answered answered_at = Credential.note_answered_at ~answered_at ~scope
let spent now source = Quota.note_observed_exhausted_at ~now ~scope ~source

let histories =
  [ "spent until a stated reset", (fun () -> Quota.note_exhausted ~scope ~source:Payment_refused ~resets_at:20.)
  ; ( "spent, then answered"
    , fun () ->
        spent 10. Payment_refused;
        Quota.note_succeeded_at ~answered_at:20. ~scope )
  ; ( "answered, then spent"
    , fun () ->
        Quota.note_succeeded_at ~answered_at:10. ~scope;
        spent 20. Provider_quota_refused )
  ; ( "a usage read without a reset, then room"
    , fun () ->
        Quota.note_read_without_reset_at ~now:10. ~scope;
        Quota.note_read_room_left_at ~now:20. ~scope )
  ; ( "refused during the rest of a usage read"
    , fun () ->
        spent 5. Payment_refused;
        Quota.note_read_without_reset_at ~now:10. ~scope;
        spent 15. Payment_refused )
  ; ( "two reasons to rest"
    , fun () ->
        spent 10. Provider_quota_refused;
        Quota.note_read_spent_until ~scope ~resets_at:30.;
        Quota.note_read_without_reset_at ~now:15. ~scope )
  ; ( "a small request answered after a refused payment"
    , fun () ->
        spent 10. Payment_refused;
        Quota.note_small_request_answered ~sent_at:15. ~scope;
        spent 20. Provider_quota_refused )
  ; "a rejected credential", (fun () -> refused 10. Credential_rejected)
  ; ( "a rejected credential that was replaced"
    , fun () ->
        refused 10. Credential_rejected;
        answered 20. )
  ; ( "refused again after an answer"
    , fun () ->
        refused 10. Credential_rejected;
        answered 15.;
        refused 20. Refused_without_reason )
  ]
;;

let () =
  let made = ref [] in
  Shared.observe (fun noted -> made := noted :: !made);
  let case (what, history) =
    Alcotest.test_case what `Quick (fun () ->
      forget ();
      made := [];
      history ();
      let expected = view () and notes = List.rev !made and summary = summary () in
      Alcotest.(check bool) "it left a trace" true (notes <> [] && summary <> []);
      List.iter
        (fun order ->
           check_same what expected order;
           check_same (what ^ ", told twice") expected (order @ order);
           check_same (what ^ ", after the summary") expected (summary @ order))
        (orders notes);
      check_same (what ^ ", by the summary") expected summary)
  in
  Alcotest.run "one standing for several processes" [ "histories", List.map case histories ]
;;
