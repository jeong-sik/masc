open Alcotest

module Public = Server_keeper_chat_public_error
module Control = Server_routes_http_keeper_control.For_testing

let secret = "orchid river seventy nine"
let base_path = "/private/keeper-runtime"
let diagnostic = "provider failure: " ^ secret ^ " at " ^ base_path ^ "/error.trace"

let contains = String_util.contains_substring
let member key json = Yojson.Safe.Util.member key json

let check_private_absent body =
  let wire = Yojson.Safe.to_string body in
  List.iter (fun text ->
    check bool "private diagnostic stays out of reply" false (contains wire text))
    [secret; base_path; diagnostic]

let private_failure kind =
  let before = (Log.Ring.bounds ()).total in
  let error = Control.control_public_error kind diagnostic in
  let entries = Log.Ring.recent ~since_seq:(before - 1) () in
  check int "one diagnostic incident" 1 (List.length entries);
  let entry = List.hd entries in
  check bool "operator keeps original diagnostic" true
    (contains entry.message diagnostic);
  check bool "same incident correlates public and private facts" true
    (contains entry.message error.Public.incident_id);
  check bool "incident is server generated" true
    (String.length error.incident_id > 0 && error.incident_id <> diagnostic);
  error

let test_priority_keeps_queue_effect_when_interrupt_fails () =
  let error = private_failure Public.Interrupt_failed in
  let body = Public.prioritized_operation_json ~keeper_name:"actual-keeper" ~request_id:"actual-operation-7"
      ~signalled:false ~interrupt_error:(Some error) in
  check bool "priority was applied" true
    (Yojson.Safe.Util.to_bool (member "prioritized" body));
  check bool "no cancellation is invented" false
    (Yojson.Safe.Util.to_bool (member "signalled" body));
  check string "same actual Keeper" "actual-keeper"
    (Yojson.Safe.Util.to_string (member "keeper_name" body));
  check string "same actual request" "actual-operation-7"
    (Yojson.Safe.Util.to_string (member "request_id" body));
  check string "fixed safe detail" "The active turn could not be interrupted."
    (Yojson.Safe.Util.to_string (member "detail" body));
  check string "owned failure code" "interrupt_failed"
    (Yojson.Safe.Util.to_string (member "error_code" body));
  check string "same actual diagnostic incident" error.incident_id
    (Yojson.Safe.Util.to_string (member "incident_id" body));
  check_private_absent body

let test_interrupt_failure_fields_are_safe () =
  let error = private_failure Public.Interrupt_failed in
  let body = `Assoc
      (["signalled", `Bool false; "reason", `String "cancel_failed";
        "turn_id", `Int 7] @ Public.failure_fields error) in
  check string "actual refusal reason retained" "cancel_failed"
    (Yojson.Safe.Util.to_string (member "reason" body));
  check int "actual turn identity retained" 7
    (Yojson.Safe.Util.to_int (member "turn_id" body));
  check string "same diagnostic incident" error.incident_id
    (Yojson.Safe.Util.to_string (member "incident_id" body));
  check_private_absent body

let test_healthy_priority_has_no_error_incident () =
  let before = (Log.Ring.bounds ()).total in
  List.iter (fun signalled ->
    let body = Public.prioritized_operation_json ~keeper_name:"actual-keeper" ~request_id:"actual-operation-7"
        ~signalled ~interrupt_error:None in
    check bool "actual signal effect preserved" signalled
      (Yojson.Safe.Util.to_bool (member "signalled" body));
    match body with
    | `Assoc fields ->
      check bool "no failure code without failure" false (List.mem_assoc "error_code" fields);
      check bool "no fabricated incident" false (List.mem_assoc "incident_id" fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
    | `List _ -> fail "expected public response object")
    [false; true];
  check int "healthy control emits no failure log" before (Log.Ring.bounds ()).total

let test_non_success_error_retains_only_public_facts () =
  List.iter (fun (kind, status, code) ->
    let error = private_failure kind in
    check bool "owned HTTP status" true (error.Public.status = status);
    let body = Public.to_json error in
    check string "owned public code" code
      (Yojson.Safe.Util.to_string (member "error" body));
    check string "public/private correlation" error.incident_id
      (Yojson.Safe.Util.to_string (member "incident_id" body));
    check_private_absent body)
    [Public.Invalid_input, `Bad_request, "invalid_input";
     Public.Store_fenced, `Service_unavailable, "store_fenced";
     Public.Store_commit_unknown, `Service_unavailable, "store_commit_unknown";
     Public.Store_unreadable, `Service_unavailable, "store_unreadable"]

(* 2026-10-22: every Keeper Owner refused its journal at boot, and each TUI
   message was answered store_unavailable, which the TUI must treat as a
   possibly admitted request and resent every 0.5s. A command that never
   reached an Owner admitted nothing, so it is answered owner_unavailable,
   which the shared vocabulary marks as not accepted. *)
let test_a_command_that_reached_no_owner_was_not_accepted () =
  let module Shared = Masc.Keeper_chat_public_error in
  let module Registry = Masc.Keeper_owner_registry in
  let module Keeper_owner_error = Masc.Keeper_owner_error in
  let registry =
    [ Registry.Command_lookup_failed (Registry.Inventory_not_installed diagnostic)
    ; Registry.Command_lookup_failed (Registry.Owner_not_found diagnostic)
    ; Registry.Command_lookup_failed (Registry.Owner_unavailable diagnostic)
    ; Registry.Command_lookup_failed
        (Registry.Owner_initialization_failed (Keeper_owner_error.Store_unavailable diagnostic)) ] in
  List.iter (fun cause ->
    let kind = Shared.of_command_error cause in
    check bool "answered as an unavailable owner" true (kind = Public.Owner_unavailable);
    check bool "nothing was admitted" true
      (Shared.pre_acceptance kind = Shared.Not_accepted);
    let error = private_failure kind in
    check bool "the owner is unavailable, not the request" true
      (error.Public.status = `Service_unavailable);
    check_private_absent (Public.to_json error))
    registry;
  let store_failure = Registry.Command_rejected (Keeper_owner_error.Store_unavailable diagnostic) in
  check bool "a store failure inside the Owner stays possibly admitted" true
    (Shared.of_command_error store_failure = Public.Store_commit_unknown
     && Shared.pre_acceptance (Shared.of_command_error store_failure)
        = Shared.Acceptance_unknown);
  (* #36205: a fenced Owner refuses before it touches the store, so the
     attempt wrote nothing and the client must not resend it blindly. *)
  let fenced = Registry.Command_rejected (Keeper_owner_error.Store_fenced diagnostic) in
  check bool "a fenced store refusal was not accepted" true
    (Shared.of_command_error fenced = Public.Store_fenced
     && Shared.pre_acceptance (Shared.of_command_error fenced) = Shared.Not_accepted);
  List.iter (fun kind ->
    check bool ("the code of " ^ Shared.code kind ^ " reads back as its kind") true
      (Shared.of_code (Shared.code kind) = Some kind))
    Shared.all;
  check bool "a code this build does not know reads as nothing" true
    (Shared.of_code "not_a_public_code" = None)

(* 2026-11-23: four dashboard messages for a Keeper whose activation mode is
   manual were accepted while it was down and stayed queued with nothing on
   the screen. The refusal that replaces that acceptance has to read as
   "nothing was admitted", or a client keeps the message held and asks about
   an operation the store never recorded. *)
let test_a_keeper_that_is_not_started_refuses_without_admitting () =
  let module Shared = Masc.Keeper_chat_public_error in
  let error = Public.make ~incident_id:"operation-not-started" Public.Keeper_not_started in
  check string "stable public code" "keeper_not_started" error.Public.code;
  check bool "answered as a conflict with the Keeper's state" true
    (error.Public.status = `Conflict);
  check bool "the refused message was not accepted" true
    (Shared.pre_acceptance Shared.Keeper_not_started = Shared.Not_accepted)

let () = run "Keeper public control replies"
    ["public replies", [
      test_case "queue effect survives interruption failure" `Quick
        test_priority_keeps_queue_effect_when_interrupt_fails;
      test_case "interrupt refusal fields retain only public facts" `Quick
        test_interrupt_failure_fields_are_safe;
      test_case "healthy priority has no error incident" `Quick
        test_healthy_priority_has_no_error_incident;
      test_case "non-success response retains only public facts" `Quick
        test_non_success_error_retains_only_public_facts;
      test_case "a command that reached no owner was not accepted" `Quick
        test_a_command_that_reached_no_owner_was_not_accepted;
      test_case "a Keeper that is not started refuses without admitting" `Quick
        test_a_keeper_that_is_not_started_refuses_without_admitting]]
