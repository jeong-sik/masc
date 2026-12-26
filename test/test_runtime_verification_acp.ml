(** A real ACP subprocess uses MASC's temporary HTTP bridge and returns
    the tool result. No account, installed client or provider is needed. *)
open Alcotest
module Verify = Runtime_verification

let test_acp_verification_identity () =
  (* A Muse host keeps what it unpacks in the user's config folder. *)
  let config_home = Filename.temp_dir "acp-model-check-config-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree config_home)
  @@ fun () ->
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  let script = Unix.realpath "fixtures/verification_acp.py" in
  let probe ?(driver = "kimi_code") ?(effort = "") api_name scenario =
    let source = Printf.sprintf {|
[runtime]
default = "main"
[providers.local]
protocol = "acp"
driver = %S
command = "python3"
args = [%S, %S]
[runtime.orders.main]
steps = [{ service = %S, model = %S%s }]
[runtime.services.%s.models.%S]
max-context = 65536
|} driver script scenario driver api_name effort driver api_name in
    let config = match Runtime_toml.parse_string source with
      | Ok config -> config
      | Error errors ->
        fail (String.concat ", " (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors)) in
    let binding = match config.bindings with
      | [binding] -> binding
      | [] | _ :: _ :: _ -> fail "expected one configured ACP runtime" in
    let runtime = match Runtime_instance.of_binding config binding with
      | Ok runtime -> runtime
      | Error reason -> fail (Runtime_config_error.string_of_drop_reason reason) in
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let private_dir = Filename.temp_dir "acp-model-check-" "" |> Unix.realpath in
        Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_dir);
        let result = Verify.verify_as_command ~env ~sw ~private_dir ~timeout_s:10.
            ~account_request:Runtime_account_access.Operator_call runtime in
        check bool "ACP report reads back" true
          (Verify.of_json (Verify.to_json result) = Ok (Verify.Measured result));
        result))
  in
  let default = probe " DeFaUlt " "default" in
  check string "canonical selection" "default" default.selected_model;
  check (option string) "client default is reported" (Some "served") default.observed_model;
  check bool "default verified by the real tool" true (default.failure = None && default.tool_roundtrip);
  let switched = probe "chosen" "no-update" in
  check bool "an acknowledged choice cannot identify the model" true
    (switched.tool_called && switched.failure = Some Verify.Model_unreported);
  let alias = probe "chosen" "alias" in
  check (option string) "prompt update identifies the model" (Some "wire-alias") alias.observed_model;
  check bool "the alias completed the roundtrip" true (alias.failure = None && alias.tool_roundtrip);
  let active = probe "served" "options" in
  check bool "a retired option leaves the reported model active" true
    (active.failure = None && active.observed_model = Some "served");
  let refused unsupported =
    check bool "no prompt for a skipped selection" true
      (not unsupported.Verify.tool_called &&
       match unsupported.failure with Some (Verify.Provider_rejected _) -> true | _ -> false)
  in
  let spent = probe "chosen" "spent" in
  check bool "a plan that is used up is told as one" true
    (match spent.failure with Some (Verify.Quota_exhausted _) -> true | _ -> false);
  refused (probe "chosen" "options");
  refused (probe "chosen" "empty");
  let accepted = probe "chosen" "accepted" in
  check bool "the selected option survived a later empty menu" true
    (accepted.failure = None && accepted.observed_model = Some "chosen");
  refused (probe "chosen" "declined");
  refused (probe "chosen" "revoked");
  (* A refresh written right after the acknowledgement must overwrite it. *)
  refused (probe "chosen" "refresh-after-ack");
  let check_effort = probe ~effort:{|, effort = "high"|} "chosen" in
  let stable = check_effort "effort-kept" in
  check bool "effort kept the selected choice" true
    (stable.failure = None && stable.observed_model = Some "chosen");
  let alias = probe "chosen" "active-alias" in
  check bool "a retired menu can still name the active alias" true
    (alias.failure = None && alias.observed_model = Some "qualified");
  (* The host refuses an effort it did not start with, and this scenario
     refuses an effort option. *)
  let started = probe ~driver:"muse_code" ~effort:{|, effort = "high"|} "chosen" "accepted" in
  check bool "a host that takes effort at its start is verified at it" true
    (started.failure = None && started.observed_model = Some "chosen");
  refused (check_effort "effort-changed");
  refused (check_effort "effort-withdrawn");
  refused (check_effort "effort-after-selection");
  refused (probe "unavailable" "unsupported")
;;

let () =
  run "runtime ACP verification"
    ["observation", [test_case "only the selected session can establish readiness" `Quick
        test_acp_verification_identity]]
;;
