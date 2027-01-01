open Masc
open Test_operator_control_support

let test_confirm_rejects_expired_token () =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let pending_dir = Filename.concat (Workspace.masc_dir config) "operator" in
      Workspace_utils.mkdir_p pending_dir;
      let path = Filename.concat pending_dir "pending_confirms.json" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () ->
          output_string oc
            (Yojson.Safe.to_string
               (`List
                 [
                   `Assoc
                     [
                       ("confirm_token", `String "expired-token");
                       ("trace_id", `String "ops_expired");
                       ("actor", `String "operator");
                       ("action_type", `String "broadcast");
                       ( "target_type"
                       , `String Operator_action_constants.workspace_target_type );
                       ("target_id", `Null);
                       ("payload", `Assoc []);
                       ("delegated_tool", `String "masc_broadcast");
                       ("created_at", `String "2026-03-06T00:00:00Z");
                       ("expires_at", `String "2026-03-06T00:00:01Z");
                     ];
                 ])));
      let ctx = operator_ctx env sw config "operator" in
      match
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
          (`Assoc [ ("actor", `String "operator"); ("confirm_token", `String "expired-token") ])
      with
      | Ok _ -> Alcotest.fail "expected expired confirmation error"
      | Error (Operator_control.Policy_rejected err | Operator_control.Authorization_unread err) ->
          Alcotest.failf "expected Request_rejected for expired token, got: %s" err
      | Error (Operator_control.Request_rejected err) ->
          Alcotest.(check string) "expired error" "pending confirmation expired" err)

let iso_in_minutes minutes =
  iso_of_unix (Unix.gettimeofday () +. (float_of_int minutes *. 60.0))

(* A confirmed keeper_message reaches masc_keeper_delegate with the Keeper name
   as [target], the shape the delegate decoder takes (#38590). The dispatch is
   captured, so the test reads the exact arguments the operator path sends. *)
let test_confirmed_keeper_message_delegates_by_keeper_name () =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let pending_dir = Filename.concat (Workspace.masc_dir config) "operator" in
      Workspace_utils.mkdir_p pending_dir;
      let path = Filename.concat pending_dir "pending_confirms.json" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () ->
          output_string oc
            (Yojson.Safe.to_string
               (`List
                 [
                   `Assoc
                     [
                       ("confirm_token", `String "keeper-message-token");
                       ("trace_id", `String "ops_keeper_message");
                       ("actor", `String "operator");
                       ("action_type", `String "keeper_message");
                       ( "target_type"
                       , `String Operator_action_constants.keeper_target_type );
                       ("target_id", `String "beta");
                       ("payload", `Assoc [ ("message", `String "hello") ]);
                       ("delegated_tool", `String "masc_keeper_delegate");
                       ("created_at", `String (iso_in_minutes (-5)));
                       ("expires_at", `String (iso_in_minutes 30));
                     ];
                 ])));
      let dispatched = ref [] in
      let capture ~name ~args =
        dispatched := (name, args) :: !dispatched;
        Some
          (Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ())
             ~data:(`Assoc [ ("operation_id", `String "kmsg-test") ]) ())
      in
      let ctx =
        { (operator_ctx env sw config "operator") with delegated_dispatch = Some capture }
      in
      (match
         Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
           (`Assoc [ ("confirm_token", `String "keeper-message-token") ])
       with
       | Ok _ -> ()
       | Error err ->
         Alcotest.failf "keeper_message confirm failed: %s"
           (Operator_control.confirm_error_to_string err));
      match !dispatched with
      | [ (name, args) ] ->
        Alcotest.(check string) "dispatches masc_keeper_delegate" "masc_keeper_delegate" name;
        Alcotest.(check bool) "target is the Keeper name" true
          (Yojson.Safe.Util.member "target" args = `String "beta");
        (match Keeper_invocation_contract.request_of_json args with
         | Ok request ->
           Alcotest.(check string) "the delegate decoder reads the same Keeper" "beta"
             (Keeper_invocation_contract.target_name request)
         | Error err ->
           Alcotest.failf "the delegate decoder refused the operator arguments: %s"
             (Keeper_invocation_contract.request_error_to_string err))
      | calls -> Alcotest.failf "expected one dispatch, got %d" (List.length calls))

let contains_substring ~substring hay =
  let hay_len = String.length hay in
  let needle_len = String.length substring in
  let found = ref false in
  let last_start = hay_len - needle_len in
  let i = ref 0 in
  while (not !found) && !i <= last_start do
    if String.sub hay !i needle_len = substring then found := true;
    incr i
  done;
  !found

(* Regression for #27512: a decision value outside {confirm, deny} must be
   rejected before any branch of the gate runs. Previously any string other
   than "deny" fell through to the execute branch and was audited as
   Gate_confirm, so a typo ("Approve", "yes", "1") executed the action. *)
let test_confirm_rejects_unknown_decision () =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let pending_dir = Filename.concat (Workspace.masc_dir config) "operator" in
      Workspace_utils.mkdir_p pending_dir;
      let path = Filename.concat pending_dir "pending_confirms.json" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () ->
          output_string oc
            (Yojson.Safe.to_string
               (`List
                 [
                   `Assoc
                     [
                       ("confirm_token", `String "live-token");
                       ("trace_id", `String "ops_unknown_decision");
                       ("actor", `String "operator");
                       ("action_type", `String "broadcast");
                       ( "target_type"
                       , `String Operator_action_constants.workspace_target_type );
                       ("target_id", `Null);
                       ("payload", `Assoc ["message", `String "only after explicit authorization"]);
                       ("delegated_tool", `String "masc_broadcast");
                       ("created_at", `String (iso_in_minutes (-5)));
                       ("expires_at", `String (iso_in_minutes 30));
                     ];
                 ])));
      let ctx = operator_ctx env sw config "operator" in
      let token_still_pending () =
        List.exists
          (fun (entry : Operator_pending_confirm.pending_confirm) ->
            String.equal entry.confirm_token "live-token")
          (Operator_pending_confirm.raw_pending_confirms config)
      in
      Alcotest.(check bool) "fixture token is pending before the call" true
        (token_still_pending ());
      let token = "confirm_token", `String "live-token" in
      List.iter (fun fields ->
        let result = Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn
                       ctx (`Assoc (token :: fields)) in
        Alcotest.(check bool) "invalid fields are not implicit confirmation" true (Result.is_error result);
        Alcotest.(check bool) "invalid fields left the token pending" true (token_still_pending ()))
        [ ["decision", `Null]; ["decision", `Bool true]; ["decision", `String " "];
          ["decision", `String ""]; ["decision", `String "deny"; "decision", `String "confirm"];
          [token; "decision", `String "deny"] ];
      match
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
          (`Assoc
            [
              ("actor", `String "operator");
              ("confirm_token", `String "live-token");
              ("decision", `String "Approve");
            ])
      with
      | Ok _ -> Alcotest.fail "unknown decision value must be rejected"
      | Error (Operator_control.Policy_rejected err | Operator_control.Authorization_unread err) ->
          Alcotest.failf "expected Request_rejected for unknown decision, got: %s" err
      | Error (Operator_control.Request_rejected err) ->
          Alcotest.(check bool) "error names the decision field" true
            (contains_substring ~substring:"decision" err);
          Alcotest.(check bool) "error echoes the offending value" true
            (contains_substring ~substring:"Approve" err);
          (* The pending confirm must survive: the execute branch never ran,
             so nothing was consumed or audited as Gate_confirm. *)
          Alcotest.(check bool) "pending confirm not consumed by bad decision"
            true
            (token_still_pending ()))

let test_consume_reviewed_entry () =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_dir) @@ fun () ->
  let module Store = Operator_pending_confirm in
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  let ctx = operator_ctx env sw config "operator" in
  let stage message =
    ignore (Operator_control.action_json ctx
      (`Assoc ["action_type", `String "broadcast"; "actor", `String "operator";
        "payload", `Assoc ["message", `String message]]) |> Result.get_ok)
  in
  stage "original";
  let original = List.hd (Store.raw_pending_confirms config) in
  let revised = { original with payload = `Assoc ["message", `String "updated"] } in
  Store.upsert_pending_confirm config revised |> Result.get_ok;
  Alcotest.(check bool) "stale payload does not consume a replacement" true
    (Result.is_error (Store.consume_pending_confirm config original));
  Alcotest.(check bool) "revised payload remains" true (Store.raw_pending_confirms config = [revised]);
  stage "independent";
  let other = Workspace.default_config (Filename.concat base_dir ".") in
  (* Both callers present the same snapshot, even if one reaches the lock
     only after the other has finished. *)
  let a, b = Eio.Fiber.pair
    (fun () -> Store.consume_pending_confirm config revised)
    (fun () -> Store.consume_pending_confirm other revised) in
  Alcotest.(check int) "one claimant" 1 (List.length (List.filter Result.is_ok [a; b]));
  let remaining = Store.raw_pending_confirms config in
  Alcotest.(check int) "unrelated entry preserved" 1 (List.length remaining);
  let last = List.hd remaining in
  Alcotest.(check bool) "independent request remains" false (String.equal last.confirm_token revised.confirm_token);
  Store.remove_pending_confirm other last.confirm_token |> Result.get_ok;
  Alcotest.(check bool) "a withdrawn entry is not executable" true
    (Result.is_error (Store.consume_pending_confirm config last));
  let expired = { last with created_at = iso_in_minutes (-2); expires_at = Some (iso_in_minutes (-1)) } in
  Store.write_pending_confirms config [expired] |> Result.get_ok;
  Alcotest.(check bool) "expiry is checked again at consumption" true
    (Result.is_error (Store.consume_pending_confirm config expired));
  Alcotest.(check int) "expired stage retired" 0 (List.length (Store.raw_pending_confirms config))

let test_confirm_keeper_policy_rejection_is_typed () =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let pending_dir = Filename.concat (Workspace.masc_dir config) "operator" in
      Workspace_utils.mkdir_p pending_dir;
      let path = Filename.concat pending_dir "pending_confirms.json" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () ->
          output_string oc
            (Yojson.Safe.to_string
               (`List
                 [
                   `Assoc
                     [
                       ("confirm_token", `String "keeper-policy-token");
                       ("trace_id", `String "ops_keeper_policy");
                       ("actor", `String "operator");
                       ("action_type", `String "keeper_message");
                       ( "target_type"
                       , `String Operator_action_constants.keeper_target_type );
                       ("target_id", `String "beta");
                       ("payload", `Assoc [ ("message", `String "hello") ]);
                       ("delegated_tool", `String "masc_keeper_delegate");
                       ("created_at", `String (iso_in_minutes (-5)));
                       ("expires_at", `String (iso_in_minutes 30));
                     ];
                 ])));
      let ctx = operator_ctx env sw config "operator" in
      match
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Unresolved_turn ctx
          (`Assoc [ ("confirm_token", `String "keeper-policy-token") ])
      with
      | Error (Operator_control.Policy_rejected _) -> ()
      | Error (Operator_control.Request_rejected err | Operator_control.Authorization_unread err) ->
          Alcotest.failf "expected Policy_rejected for unauthorized Keeper confirm, got: %s" err
      | Ok _ ->
          Alcotest.fail "unauthorized Keeper confirm must fail with Policy_rejected")
