(** Run the challenge, publish its member projection and let the account
    client decide whether this runtime was recorded for the person. *)
open Alcotest
module Verify = Runtime_verification
module Account = Masc_tui_protocol.Wire_account
module Receipt = Account.Verification

let model = "requested.v2"
let runtime_id = "mine.requested.v2"
let decode = Account.decode_account_verify_response ~provider_account_id:" mine " ~model

let measure run =
  Verify.For_testing.measure ~runtime_id ~selected_model:"selected"
    ~challenge:"loopback-challenge" ~run
;;

let body verification runtime = `Assoc ["verification", verification; "runtime", runtime]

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
  let receipt = body verification runtime in
  List.iter (fun (provider_account_id, model) ->
    check bool "the whole receipt belongs to this request" true
      (Result.is_error (Account.decode_account_verify_response ~provider_account_id ~model receipt)))
    ["other", model; "mine", "selected"; "mine", "alias"];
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
  refuse (`Assoc ["verification", verification; "runtime", runtime; "runtime", `Null])
;;

let test_failure () =
  let measured = measure (fun tool ~prompt:_ ->
    ignore (tool.Runtime_official_client_tool.call ~call_id:"call" (`Assoc []));
    Error (Verify.Provider_rejected "private account path")) in
  let verification = Verify.to_member_json measured in
  let failure = body verification `Null in
  let failed = read failure in
  check bool "a refusal belongs to the request too" true
    (Result.is_error (Account.decode_account_verify_response
       ~provider_account_id:"other" ~model failure));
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
  let remove = Account.decode_key_remove_response ~provider_account_id:"mine" in
  let replace = Account.decode_key_replace_response ~provider_account_id:"mine" in
  let account id = "provider_account_id", `String id in
  let changed id = `Assoc [account id; "old_keys_removed", `Bool false] in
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
    ["receipt", [test_case "only the checked runtime can be recorded" `Quick test_record;
                 test_case "a failed check carries no private detail" `Quick test_failure;
                 test_case "key changes belong to this account" `Quick test_key_changes]]
;;
