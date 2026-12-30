open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let run_next () =
  Test_app_writes.with_writes @@ fun post ->
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let keeper = "chosen" and request_id = "queued-1" in
  let operation interrupt_token = Cmd.Post_keeper_run_next { keeper; request_id; interrupt_token } in
  let answer ?(name=keeper) ?(id=request_id) ?(extra=[]) ?(prioritized=true) signalled =
    `Assoc ([ "keeper_name", `String name; "request_id", `String id;
              "prioritized", `Bool prioritized; "signalled", `Bool signalled;
              "detail", `String "queued" ] @ extra)
  in
  let check req response expected level =
    let reply, after, commands = post model req response in
    Alcotest.(check bool) "priority and interruption are different outcomes" true
      (match reply, after.toast with
       | Msg.Reply_keeper_run_next { keeper=k; request_id=id; result }, Some toast ->
           String.equal k keeper && String.equal id request_id
           && Result.to_option result = expected && toast.level = level
       | _ -> false);
    Alcotest.(check bool) "read actual order and turn without replaying a write" true
      (List.mem (Cmd.Http_get { epoch = model.epoch; req = Cmd.Get_chat_queue { keeper } }) commands
       && List.mem (Cmd.Http_get { epoch = model.epoch; req = Cmd.Get_keeper_turns }) commands
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands))
  in
  let open Wire_keeper_control in
  let plain = operation None in
  let stop = operation (Some "e8d25854-3ec0-4f8b-a63c-fab04bf3ded2") in
  let incident_id = "incident-1" in
  let error = [ "error_code", `String "interrupt_failed"; "incident_id", `String incident_id ] in
  check plain (answer false) (Some Prioritized) Model.Toast_info;
  check stop (answer false) (Some Prioritized) Model.Toast_info;
  check stop (answer true) (Some Interrupt_signalled) Model.Toast_info;
  check stop (answer ~extra:error false) (Some (Interrupt_failed { incident_id })) Model.Toast_warning;
  check plain (answer true) None Model.Toast_warning;
  List.iter (fun response -> check stop response None Model.Toast_warning)
    [ `Assoc [ "ok", `Bool true ]; answer ~name:"another" false; answer ~id:"other" true;
      answer ~prioritized:false false; answer ~extra:error true;
      answer ~extra:["error_code", `String "interrupt_failed"] false;
      answer ~extra:["incident_id", `String incident_id] false;
      answer ~extra:["ok", `Bool false] false ]

let identity () =
  Test_app_writes.with_writes @@ fun post ->
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let keeper = "chosen" and provider = "slack" in
  let toggle = Cmd.Post_oauth_identity_switch { keeper; provider; enabled = false } in
  let refresh account = Cmd.Post_oauth_identity_refresh { keeper; provider; account } in
  let check req response expected =
    let reply, after, commands = post model req response in
    let level = if expected then Model.Toast_success else Model.Toast_warning in
    Alcotest.(check bool) "acknowledge the exact identity, read again without reissuing" true
      ((match reply, after.toast with
        | Msg.Reply_oauth_mutation { keeper = target; result; _ }, Some toast ->
            target = keeper && Bool.equal (Result.is_ok result) expected && toast.level = level
        | _ -> false)
       && Cmd.reads (Cmd.Get_oauth_attached_tools { keeper }) commands
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands))
  in
  let base = [ "keeper", `String keeper; "provider", `String provider ] in
  let switch = [ "ok", `Bool true; "enabled", `Bool false ] @ base in
  let catalog =
    [ "account", `String "work"; "provider_label", `String "Slack";
      "discovered_at", `Float 1.; "tools", `List [ `String "search" ] ] @ base in
  let replace key value fields = (key, value) :: List.remove_assoc key fields in
  check toggle (`Assoc switch) true;
  List.iter (fun row -> check toggle (`Assoc row) false)
    [ [ "ok", `Bool true ]; replace "enabled" (`Bool true) switch;
      replace "provider" (`String "other") switch; replace "ok" (`Bool false) switch;
      ("error", `String "refused") :: switch; catalog ];
  check (refresh "work") (`Assoc catalog) true;
  check (refresh Wire_keeper_oauth.default_account)
    (`Assoc (catalog |> replace "account" (`String "default") |> replace "tools" (`List []))) true;
  List.iter (fun row -> check (refresh "work") (`Assoc row) false)
    [ switch; List.remove_assoc "tools" catalog; replace "keeper" (`String "other") catalog;
      replace "account" (`String "default") catalog; replace "tools" (`List [ `String " " ]) catalog;
      replace "discovered_at" (`Int (-1)) catalog; ("error", `String "stale") :: catalog ]

let disconnect () =
  let keeper = "chosen" and provider = "slack" and account = "work" in
  let request = Cmd.Post_oauth_disconnect { keeper; provider; account } in
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  Test_app_writes.with_writes @@ fun post ->
  let check ?(owner=keeper) ?(record="recorded") ?(reset="cleared") ?(revoke="not_asked") expected =
    let body = `Assoc
      [ "keeper", `String owner; "provider", `String provider; "account", `String account;
        "provider_label", `String "Slack"; "at", `Float 1.; "login_kept_here", `Bool true;
        "deleted", `Assoc [ "use_of_shared_login", `Bool false; "refresh_token", `Bool true;
                            "tool_catalog", `Bool true ];
        "cleared_env", `List [ `String "ACCESS"; `String "EXPIRY" ];
        "receipt_status", `String record; "registration_reset", `String reset;
        "revocation", `Assoc [ "kind", `String revoke ] ] in
    let reply, after, commands = post model request body in
    let level = if expected = Some [] then Model.Toast_success else Model.Toast_warning in
    Alcotest.(check bool) "report local disconnect and distinct incomplete follow-up without replay" true
      ((match reply, after.toast with
        | Msg.Reply_oauth_mutation { result; _ }, Some toast ->
            Result.to_option result = expected && toast.level = level
        | _ -> false)
       && Cmd.reads (Cmd.Get_oauth_attached_tools { keeper }) commands
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands))
  in
  check (Some []);
  check ~owner:"other" None;
  check ~record:"unconfirmed" (Some [ Wire_keeper_oauth.Disconnect_record_unconfirmed ]);
  check ~reset:"unconfirmed" (Some [ Wire_keeper_oauth.Registration_reset_unconfirmed ]);
  check ~revoke:"revoked" (Some [ Wire_keeper_oauth.Revocation_unconfirmed ])

let suites =
  [ "keeper_controls",
    [ Alcotest.test_case "queue priority and interruption results" `Quick run_next;
      Alcotest.test_case "OAuth attachment switch and account catalog" `Quick identity;
      Alcotest.test_case "Confirmed local disconnect and follow-up" `Quick disconnect ] ]
