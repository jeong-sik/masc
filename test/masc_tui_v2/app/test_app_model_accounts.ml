open Masc_tui_core
open Masc_tui_store

module Wire = Runtime_commit_wire

let replace_key () =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let provider_id = "chosen" in
  let expected_source_revision = Wire.config_source_revision_of_text "[before]" in
  let revision = Wire.config_source_revision_to_string expected_source_revision in
  let secret = "fixture-only" in
  let command = Cmd.Post_model_account_key { account = provider_id; key = secret; revision; attempt = 4 } in
  let receipt ~source_revision ~durability ~lock_warnings =
    Wire.Commit.make ~source_revision ~order:(Wire.next_config_commit_order None)
      ~durability ~lock_warnings
    |> Wire.Credential.to_yojson ~provider_id ~expected_source_revision
  in
  let source_revision = Wire.config_source_revision_of_text "[after]" in
  let saved = receipt ~source_revision ~durability:Wire.Durable ~lock_warnings:[] in
  let warning =
    receipt ~source_revision
      ~durability:(Wire.Durability_unconfirmed { detail = "/private/path" })
      ~lock_warnings:[ Wire.Config_lock_release_unconfirmed secret ] in
  let change key value =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc saved))
  in
  let open Wire.Credential in
  Test_app_writes.with_writes @@ fun post ->
  let check body expected =
    let reply, _, commands = post model command body in
    let flags = match reply with
      | Msg.Reply_model_account_key { attempt = 4; revision = before; result } when String.equal revision before ->
          Result.to_option result
          |> Option.map (fun (saved : t) -> saved.durability_unconfirmed, saved.lock_release_unconfirmed)
      | _ -> Alcotest.fail "wrong credential reply" in
    Alcotest.(check (option (pair bool bool))) "commit identity and independent warnings" expected flags;
    Alcotest.(check bool) "no automatic replay or provider call from a closed editor" true
      (Cmd.reads (Cmd.Get_model_settings 0) commands
       && not (List.exists (function Cmd.Http_post _ | Cmd.Http_post_stream _ -> true | _ -> false) commands))
  in
  check saved (Some (false, false));
  check warning (Some (true, true));
  List.iter (fun body -> check body None)
    [ `Assoc [ "ok", `Bool true ]; change "configured" (`Bool false);
      change "provider_id" (`String "other"); change "verification" (`String "passed");
      change "expected_source_revision" (`String (String.make 64 'b'));
      change "source_revision" (`String revision); change "order" (`String "0");
      change "order" (`String "9223372036854775808"); change "secret" (`String secret);
      change "durability_unconfirmed" `Null; change "error" (`String "failed") ]

let read_scope () =
  let epoch = (Model.initial ~auth_session:Rbac.admin_session ()).epoch in
  let keys req =
    Masc_tui_app.Executor_bus.get_request_keys ~epoch ~path:(Cmd.get_request_path req)
      ~requested_at:Clock.Mono.zero req
  in
  let check attempt = Cmd.Get_model_key_settings { attempt; before = "r1" } in
  let in_flight, reply = keys (check 1) in
  List.iter (fun req ->
    let other, late = keys req in
    Alcotest.(check bool) "post-save settings fetch and reply are independent" true
      (not (Option.equal String.equal in_flight other)
       && not (Masc_tui_app.Executor_bus.equal_bus_key reply late)))
    [ Cmd.Get_model_settings 0; check 2 ];
  let before, before_reply = keys (Cmd.Get_model_settings 0) in
  let after, after_reply = keys (Cmd.Get_model_settings 1) in
  Alcotest.(check bool) "ordinary reads across a key observation cannot coalesce" true
    (not (Option.equal String.equal before after)
     && not (Masc_tui_app.Executor_bus.equal_bus_key before_reply after_reply))

let connection () =
  let open Masc_tui_protocol in
  let open Wire_models_write in
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let target = Of_service { service = "codex"; way_in = Own_login } in
  let changes = Connect { account = { target; call = None }; along = [] } in
  let fresh () = prepare ~expected_revision:"before" changes in
  let submission = fresh () in
  let command = Cmd.Post_models submission in
  let receipt attempt =
    `Assoc [ "ok", `Bool true; "connection_id", Yojson.Safe.Util.member "connection_id" (body attempt);
             "expected_revision", `String "before"; "revision", `String "after"; "undo", `Null;
             "keys_left", `List []; "warnings", `List []; "account", `String "new";
             "orders", `List []; "jobs", `List []; "seats", `List [] ]
  in
  let conflict extra =
    `Assoc ([ "code", `String "revision_conflict"; "error", `String "file changed" ] @ extra)
  in
  let cases status samples =
    Test_app_writes.with_writes ~status @@ fun post ->
    List.iter
      (fun (response, expected) ->
        let reply, _, commands = post model command response in
        let outcome =
          match reply with
          | Msg.Reply_models (Ok (Saved { connected = Some { account; _ }; _ })) -> `Connected account
          | Msg.Reply_models (Ok Revision_conflict) -> `Conflict
          | Msg.Reply_models (Error _) -> `Unconfirmed
          | _ -> Alcotest.fail "wrong model save reply"
        in
        Alcotest.(check bool) "only this attempt and a genuine file conflict are actionable" true
          (outcome = expected
           && not (List.exists (function Cmd.Http_post _ | Cmd.Http_post_stream _ -> true | _ -> false) commands)))
      samples
  in
  cases 200 [ receipt submission, `Connected "new"; receipt (fresh ()), `Unconfirmed ];
  cases 202 [ receipt submission, `Unconfirmed ];
  cases 409
    [ conflict [], `Conflict;
      conflict [ "ok", `Bool true ], `Unconfirmed;
      conflict [ "revision", `String "after" ], `Unconfirmed ];
  cases 503 [ conflict [], `Unconfirmed ]

let suites =
  [ "model_account_writes",
    [ Alcotest.test_case "connection identity and status" `Quick connection;
      Alcotest.test_case "read after saving the credential" `Quick read_scope;
      Alcotest.test_case "credential commit and revision" `Quick replace_key ] ]
