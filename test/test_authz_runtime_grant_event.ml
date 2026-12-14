(* Pure body round-trip and strict-rejection checks for [Runtime_grant] and
   [Permission_revocation] records. No files, clock, or network. *)

open Authz_types
open Authz_records
module Ge = Authz_runtime_grant_event
module Re = Authz_revocation_event

let ok_or_fail = function
  | Ok v -> v
  | Error _ -> Alcotest.fail "fixture rejected"
;;

let body_of json =
  match Authz_body.of_yojson json with
  | Ok b -> b
  | Error e -> Alcotest.failf "body refused: %s" (Authz_body.error_to_string e)
;;

let grant_id = ok_or_fail (Grant_id.of_string "grant-1")
let runtime_id = ok_or_fail (Runtime_id.of_string "rt-1")
let grantee = ok_or_fail (User_id.of_string "bob")

let test_grant_round_trip () =
  let cases =
    [ ( "without expiry"
      , Ge.Delegated_granted
          { grant_id
          ; runtime_id
          ; grantee
          ; allowed_effects = Effect.Set.of_list [ Effect.Invoke_model; Effect.Use_tool ]
          ; expires_at_ms = None
          } )
    ; ( "with expiry"
      , Ge.Delegated_granted
          { grant_id
          ; runtime_id
          ; grantee
          ; allowed_effects = Effect.Set.of_list [ Effect.Read_state ]
          ; expires_at_ms = Some 1_800_000_000_000
          } )
    ]
  in
  List.iter
    (fun (label, event) ->
       let body = ok_or_fail (Ge.to_body event) in
       match Ge.of_body body with
       | Ok back -> Alcotest.(check bool) label true (Ge.equal event back)
       | Error err -> Alcotest.failf "%s: %s" label (Ge.error_to_string err))
    cases
;;

let test_grant_rejects_bad_bodies () =
  let check_err label json pred =
    match Ge.of_body (body_of json) with
    | Ok _ -> Alcotest.failf "%s: accepted bad body" label
    | Error err -> Alcotest.(check bool) (label ^ ": " ^ Ge.error_to_string err) true (pred err)
  in
  check_err "not an object" (`List []) (function Ge.Not_an_object -> true | _ -> false);
  check_err
    "unknown event"
    (`Assoc [ "event", `String "other" ])
    (function Ge.Unknown_event "other" -> true | _ -> false);
  check_err
    "wrong member order"
    (`Assoc
        [ "event", `String "delegated_granted"
        ; "runtime_id", `String "rt-1"
        ; "grant_id", `String "grant-1"
        ; "grantee", `String "bob"
        ; "allowed_effects", `List [ `String "read_state" ]
        ; "expires_at_ms", `Null
        ])
    (function Ge.Wrong_members -> true | _ -> false);
  check_err
    "bad expiry type"
    (`Assoc
        [ "event", `String "delegated_granted"
        ; "grant_id", `String "grant-1"
        ; "runtime_id", `String "rt-1"
        ; "grantee", `String "bob"
        ; "allowed_effects", `List [ `String "read_state" ]
        ; "expires_at_ms", `String "soon"
        ])
    (function Ge.Wrong_members -> true | _ -> false);
  check_err
    "empty effects"
    (`Assoc
        [ "event", `String "delegated_granted"
        ; "grant_id", `String "grant-1"
        ; "runtime_id", `String "rt-1"
        ; "grantee", `String "bob"
        ; "allowed_effects", `List []
        ; "expires_at_ms", `Null
        ])
    (function Ge.Empty_effects -> true | _ -> false);
  check_err
    "unsorted effects"
    (`Assoc
        [ "event", `String "delegated_granted"
        ; "grant_id", `String "grant-1"
        ; "runtime_id", `String "rt-1"
        ; "grantee", `String "bob"
        ; "allowed_effects", `List [ `String "use_tool"; `String "invoke_model" ]
        ; "expires_at_ms", `Null
        ])
    (function
      | Ge.Invalid_effects (Authz_scope_body.Not_ascending Authz_scope_body.Allowed_effects) ->
        true
      | _ -> false)
;;

let test_revocation_round_trip_and_rejects () =
  let event = { Re.subject = Subject.Grant grant_id } in
  let body = ok_or_fail (Re.to_body event) in
  (match Re.of_body body with
   | Ok back -> Alcotest.(check bool) "round trip grant subject" true (Re.equal event back)
   | Error err -> Alcotest.failf "round trip failed: %s" (Re.error_to_string err));
  (* Wire shape matches Authz_cancel_event / Authz_external_store. *)
  let expected_json = `Assoc [ "subject", `Assoc [ "type", `String "grant"; "id", `String "grant-1" ] ] in
  Alcotest.(check string)
    "canonical subject JSON"
    (Yojson.Safe.to_string expected_json)
    (Yojson.Safe.to_string (Authz_body.to_yojson body));
  (* A Slack link reads back, and its label is on disk. *)
  let slack_link = { Re.subject = Subject.Slack_link (ok_or_fail (Slack_link_id.of_string "link-1")) } in
  let slack_link_body = ok_or_fail (Re.to_body slack_link) in
  Alcotest.(check string)
    "the Slack link subject JSON"
    {|{"subject":{"type":"slack_link","id":"link-1"}}|}
    (Authz_body.to_string slack_link_body);
  (match Re.of_body slack_link_body with
   | Ok back -> Alcotest.(check bool) "round trip Slack link subject" true (Re.equal slack_link back)
   | Error err -> Alcotest.failf "round trip failed: %s" (Re.error_to_string err));
  (* A Slack guest grant reads back, and its label is on disk. *)
  let slack_guest =
    { Re.subject = Subject.Slack_guest_grant (ok_or_fail (Slack_guest_grant_id.of_string "guest-1")) }
  in
  let slack_guest_body = ok_or_fail (Re.to_body slack_guest) in
  Alcotest.(check string)
    "the Slack guest grant subject JSON"
    {|{"subject":{"type":"slack_guest_grant","id":"guest-1"}}|}
    (Authz_body.to_string slack_guest_body);
  (match Re.of_body slack_guest_body with
   | Ok back -> Alcotest.(check bool) "round trip Slack guest grant subject" true (Re.equal slack_guest back)
   | Error err -> Alcotest.failf "round trip failed: %s" (Re.error_to_string err));
  (match Re.of_body (body_of (`String "x")) with
   | Error Re.Not_an_object -> ()
   | Ok _ | Error (Re.Wrong_members | Re.Invalid_subject) -> Alcotest.fail "expected Not_an_object");
  (match Re.of_body (body_of (`Assoc [ "subject", `String "grant-1" ])) with
   | Error Re.Wrong_members -> ()
   | Ok _ | Error (Re.Not_an_object | Re.Invalid_subject) -> Alcotest.fail "expected Wrong_members");
  match Re.of_body (body_of (`Assoc [ "subject", `Assoc [ "type", `String "unknown"; "id", `String "x" ] ])) with
  | Error Re.Invalid_subject -> ()
  | Ok _ | Error (Re.Not_an_object | Re.Wrong_members) -> Alcotest.fail "expected Invalid_subject"
;;

let () =
  Alcotest.run
    "authz_runtime_grant_event"
    [ ( "events"
      , [ Alcotest.test_case "delegated grant round trip" `Quick test_grant_round_trip
        ; Alcotest.test_case "delegated grant strict rejections" `Quick test_grant_rejects_bad_bodies
        ; Alcotest.test_case "permission revocation round trip and rejections" `Quick
            test_revocation_round_trip_and_rejects
        ] )
    ]
;;
