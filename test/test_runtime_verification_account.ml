(** Run the challenge, publish its member projection and let the account
    client decide whether this runtime was recorded for the person. *)
open Alcotest
module Verify = Runtime_verification
module Account = Masc_tui_protocol.Wire_account
module Receipt = Account.Verification

let model = "requested.v2"
let runtime_id = "mine.requested.v2"
let expected : Receipt.request =
  { provider_account_id = "mine"; model; effort = Some "high"; thinking = Some false }
let decode = Account.decode_account_verify_response ~expected

let measure run =
  Verify.For_testing.measure ~runtime_id ~selected_model:"selected"
    ~challenge:"loopback-challenge" ~run
;;

let body verification runtime = Receipt.answer_json expected ~verification ~runtime

let read json =
  match decode json with
  | Ok report -> report
  | Error detail -> fail detail
;;

let refuse json =
  match decode json with
  | Error _ -> ()
  | Ok _ -> fail "accepted a contradictory account check"
;;

let test_request () =
  let asks effort thinking = { Receipt.provider_account_id = "mine"; model; effort; thinking } in
  List.iter (fun request ->
    check bool "the server reads what a client asks" true
      (Receipt.request_of_json (Receipt.request_json request) = Ok request))
    [asks None None; asks (Some "high") None; asks None (Some false)];
  let account = "provider_account_id", `String "mine" and model = "model", `String model in
  List.iter (fun (why, members) ->
    check bool why true (Result.is_error (Receipt.request_of_json (`Assoc members))))
    [ "a choice left out", [account; model];
      "a switch that is not one", [account; model; "effort", `Null; "thinking", `String "on"];
      "a member nobody knows",
      [account; model; "effort", `Null; "thinking", `Null; "temperature", `Int 1] ]
;;

let test_record () =
  let measured = measure (fun tool ~prompt:_ ->
      let answer = tool.Runtime_official_client_tool.call ~call_id:"call" (`Assoc []) in
      Ok { Verify.model = Some "alias"; text = answer.content }) in
  let verification = Verify.to_member_json measured in
  List.iter (fun recorded ->
    let report = read (body verification (Receipt.recorded_json ~runtime_id recorded)) in
    check bool "record outcome" true (report.outcome = Receipt.Recorded recorded);
    check string "selected model" "selected" report.selected_model;
    check (option string) "reported model" (Some "alias") report.observed_model)
    Receipt.[Made; Existing];
  let runtime = Receipt.recorded_json ~runtime_id Made in
  refuse (body verification `Null);
  refuse (body verification (Receipt.recorded_json ~runtime_id:"mine.other" Existing));
  let replace json key value =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc json)) in
  let checks = Yojson.Safe.Util.member "checks" verification in
  List.iter (fun key ->
    refuse (body (replace verification "checks" (replace checks key (`Bool false))) runtime))
    ["response"; "tool_called"; "tool_roundtrip"];
  refuse (body (replace verification "observed_model" `Null) runtime);
  refuse (body (replace verification "model" `Null) runtime);
  refuse (body verification (replace runtime "record" (`String "unknown")));
  refuse (`Assoc ["verification", verification; "runtime", runtime]);
  refuse (`Assoc ["request", Receipt.request_json expected; "verification", verification;
                   "runtime", runtime; "runtime", `Null]);
  List.iter (fun other ->
    refuse (Receipt.answer_json other ~verification ~runtime))
    [ { expected with provider_account_id = "theirs" }; { expected with model = "different" };
      { expected with thinking = None }; { expected with thinking = Some true };
      { expected with effort = Some "low" }; { expected with effort = None } ];
  let repeated = `Assoc (("model", `String model) :: Yojson.Safe.Util.to_assoc (Receipt.request_json expected)) in
  refuse (replace (body verification runtime) "request" repeated)
;;

let test_failure () =
  let measured = measure (fun tool ~prompt:_ ->
    ignore (tool.Runtime_official_client_tool.call ~call_id:"call" (`Assoc []));
    Error (Verify.Provider_rejected "private account path")) in
  let verification = Verify.to_member_json measured in
  let failed = read (body verification `Null) in
  refuse (Receipt.answer_json { expected with provider_account_id = "theirs" } ~verification ~runtime:`Null);
  check bool "tool ran before refusal" true failed.tool_called;
  (match failed.outcome with
   | Receipt.Refused { code; _ } -> check string "typed refusal" "provider_rejected" (Receipt.code_name code)
   | Receipt.Recorded _ -> fail "a refusal recorded a runtime");
  refuse (body verification (Receipt.recorded_json ~runtime_id Made));
  refuse (body (Verify.to_json measured) `Null);
  refuse (body (Verify.report_to_json (Verify.Unmeasured
    { runtime_id; code = "no_runtime"; message = "no runtime"; detail = None })) `Null)
;;

let test_key_changes () =
  let remove = Account.decode_key_remove_response ~provider_account_id:"mine" ~status:200 in
  let replace = Account.decode_key_replace_response ~provider_account_id:"mine" ~status:200 in
  let account id = "provider_account_id", `String id in
  let changed id = `Assoc [account id; "old_keys_removed", `Bool false] in
  let added = `Assoc [account "new"; "kind", `String "key"] in
  let register = Account.decode_key_register_response ~status:200 in
  check bool "new account" true (Result.is_ok (register added));
  List.iter (fun body ->
      check bool "no registration receipt" true (Result.is_error (register (`Assoc body))))
    [ [account "new"; "kind", `String "key"; "error", `String "not stored"];
      [account "new"; account "new"; "kind", `String "key"];
      [account "new"; "kind", `String " key"];
      [account " new"; "kind", `String "key"] ];
  check bool "accepted registration" true
    (Result.is_error (Account.decode_key_register_response ~status:202 added));
  check bool "accepted replacement" true
    (Result.is_error (Account.decode_key_replace_response ~provider_account_id:"mine"
       ~status:202 (changed "mine")));
  check bool "accepted removal" true
    (Result.is_error (Account.decode_key_remove_response ~provider_account_id:"mine"
       ~status:202 (`Assoc [account "mine"])));
  check bool "padded receipt" true (Result.is_error (remove (`Assoc [account "mine "])));
  check bool "removed account" true (Result.is_ok (remove (`Assoc [account "mine"])));
  check bool "another removal" true (Result.is_error (remove (`Assoc [account "theirs"])));
  check bool "ambiguous receipt" true
    (Result.is_error (remove (`Assoc [account "mine"; account "theirs"])));
  check bool "a replacement is not a removal" true (Result.is_error (remove (changed "mine")));
  check bool "another replacement" true (Result.is_error (replace (changed "theirs")));
  match replace (changed "mine") with
  | Ok update -> check bool "cleanup still pending" false update.old_keys_removed
  | Error detail -> fail detail
;;

let () =
  run "account verification"
    ["receipt", [test_case "a request says everything it asks" `Quick test_request;
                 test_case "only the checked runtime can be recorded" `Quick test_record;
                 test_case "a failed check carries no private detail" `Quick test_failure;
                 test_case "key changes belong to this account" `Quick test_key_changes]]
;;
