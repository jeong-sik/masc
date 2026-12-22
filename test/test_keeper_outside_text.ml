open Alcotest
open Masc
module L = Outside_text_laws
module Outside = Keeper_outside_text
module Gate = Keeper_tool_approval_gate
module Mode = Keeper_tool_approval_mode
module Record = Keeper_session_record
module Registry = Keeper_tool_approval_registry
module F = Masc_test_rbac_fixture

let keeper_name = "luna"
let tool_name = "Execute"
let input = `Assoc ["argv", `List [`String "ls"]; "cwd", `String "."]
let identity_tool_index = Keeper_identity_tool_index.empty
let ok = function Ok x -> x | Error detail -> fail detail

let with_session ?(source = fun _ -> None) ?(persist = false) run =
  Eio_main.run @@ fun env ->
  let restore = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    match restore with None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs)
  @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  F.with_fixture ~operator_keepers:[keeper_name] @@ fun installation ->
  let base_path = installation.base_path in
  let config = Workspace.default_config base_path in
  let meta = ok (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String "review-trace"])) in
  if persist then ok (Keeper_meta_store.replace_snapshot config meta);
  let session_dir = Keeper_tool_entry.session_dir ~config ~meta in
  ok (Record.append ~session_dir Started);
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let path = Patchbay_toml.patch_file_path ~config_root ~id:"ask" in
  Fs_compat.mkdir_p (Filename.dirname path);
  let write ~enabled =
    Out_channel.with_open_text path (fun out ->
      Printf.fprintf out {|[patch]
name = "Review"
operator_authority = true
enabled = %b
[[outside_text]]
keeper = %S
writers = ["web", "bot", "guest"]
ask = ["runs_code"]
|} enabled keeper_name)
  in
  write ~enabled:true;
  let continuation = source installation in
  let restart ?(continuation = continuation) ?before_create () =
    let chat_writer = lazy (Keeper_chat_writer.of_route ~keeper_name continuation) in
    Option.iter (fun f -> f (Lazy.force chat_writer)) before_create;
    Outside.create ~config ~config_root ~meta ~continuation ~chat_writer ~principal:L.Nobody
  in
  run ~clock:(Eio.Stdenv.clock env) ~installation ~turn:(restart ()) ~restart ~session_dir ~write
;;

let invocation () =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id:"call" ~turn:1
    ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1
              ; execution_mode = Agent_core.Tool_contract.Serial }
    ~completion:Agent_core.Tool_contract.Continue_after_success
;;

let test_policy () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write ->
  let check_call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  check bool "no outside writer" true (check_call () = Outside.Run);
  ok (Record.enter ~session_dir [L.Workspace]);
  check bool "not selected" true (check_call () = Outside.Run);
  ok (Record.enter ~session_dir [L.Web_domain "docs.example.org"]);
  let review = match check_call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "a web author must ask" in
  check bool "the question names the host-observed source" true
    (String_util.contains_substring (Outside.because review) "docs.example.org");
  let scope = Outside.scope review in
  check bool "the queue gets only a binding for the private context" true
    (match scope with `String _ -> true | _ -> false);
  let admin = L.Masc_person installation.admin_user_id in
  check bool "a current manager can review" true (Outside.accepts review admin);
  check bool "the worker cannot review" false
    (Outside.accepts review (L.Masc_person installation.worker_user_id));
  check bool "reading is unaffected" true
    (Outside.check turn ~identity_tool_index ~tool_name:"Read"
       ~input:(`Assoc ["file_path", `String "a.ml"]) = Outside.Run);
  ok (Record.enter ~session_dir [L.Bot_app "another"]);
  check bool "an arriving writer invalidates a live approval" false (Outside.accepts review admin);
  (match check_call () with
   | Ask changed -> check bool "new writers have a different binding" false
                      (Yojson.Safe.equal scope (Outside.scope changed))
   | Run | Reject _ -> fail "the updated request needs its own decision");
  write ~enabled:false;
  check bool "no lingering policy" true (check_call () = Outside.Run);
  write ~enabled:true;
  Sys.remove (Record.path ~session_dir);
  match check_call () with
  | Ask _ -> fail "a missing session has no possible reviewer"
  | Reject _ -> ()
  | Run -> fail "a missing session cannot clear the rule"
;;

let with_slack f =
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  f ()
;;

let verifying () =
  Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token = "xoxb-fixture" })
;;

let hello ~team ~app_id =
  let bot : Slack_app.bot_identity =
    { bot_user_id = "U0LUNABOT"; bot_app_id = app_id; team_id = team
    ; bot_name = None; team_name = None }
  in
  ignore (Result.get_ok (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id)))
;;

let register_owner (installation : F.t) ~team ~owner =
  let app_id = "A0LUNA" in
  verifying ();
  hello ~team ~app_id;
  ignore (F.register_slack_owner installation ~keeper:keeper_name
    ~owner:installation.admin_user_id ~team ~user:owner ~app_id)
;;

let with_guest_request run =
  with_slack @@ fun () ->
  let team = "T0TEAM1" and user = "U0GUEST1" and owner = "U0OWNER" in
  let grant (installation : F.t) id =
    let subject = Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link installation ~keeper:keeper_name
      ; team_id = Result.get_ok (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = Result.get_ok (Authz_types.Slack_user_id.of_string user) } in
    Authz_slack_guest.grant installation.zone ~author:installation.admin_user_id
      ~engine_name:(Result.get_ok (Authz_types.Engine_name.of_string keeper_name))
      ~subject ~draw:(fun () -> id)
    |> Result.map_error Authz_slack_guest.error_to_string |> ok
  in
  let route (installation : F.t) expected =
    let environment = Runtime_account_access.Multi_account_zone installation.zone in
    let reference =
      match Slack_sender_access.decide_with_registration environment
              ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:user
              ~place:(Slack_sender_access.Direct_message (Some team)) with
      | Guest { grant; _ }, Some reference
        when Authz_types.Slack_guest_grant_id.equal grant expected -> reference
      | _ -> fail "the admitted guest needs the current invitation"
    in
    let dm = ok (Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0GUEST1"
      ~thread_ts:None ~user_id:user) in
    ok (Keeper_continuation_channel.with_slack_registration dm reference)
  in
  let original = "slack-grant-first" in
  let source (installation : F.t) =
    register_owner installation ~team ~owner;
    Some (route installation (grant installation original))
  in
  with_session ~source @@ fun ~clock ~(installation : F.t) ~turn ~restart ~session_dir ~write:_ ->
  ok (Record.enter ~session_dir [L.Slack_account (Some team, user)]);
  let revoke () =
    Authz_slack_guest.revoke installation.zone ~author:installation.admin_user_id
      (Result.get_ok (Authz_types.Slack_guest_grant_id.of_string original))
    |> Result.map_error Authz_slack_guest.error_to_string |> ok
  in
  let reinvite () = Some (route installation (grant installation "slack-grant-next")) in
  run ~clock ~installation ~turn ~restart ~original ~revoke ~reinvite
;;

let test_slack_sender () =
  with_guest_request @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart ~original ~revoke ~reinvite ->
  let call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  let review = match call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "the admitted guest's request needs a manager" in
  let reviewer = L.Masc_person installation.admin_user_id in
  check bool "a manager can approve an admitted guest" true (Outside.accepts review reviewer);
  check bool "the grant is absent from the human question" false
    (String_util.contains_substring (Outside.because review) original);
  let scope = Outside.scope review in
  check bool "the approval exposes only the fingerprint" false
    (String_util.contains_substring (Yojson.Safe.to_string scope) original);
  let delayed = restart ~before_create:(fun writer ->
    check bool "the turn admitted this invitation" true (writer = Slack_turn_admission_laws.Guest);
    verifying ()) () in
  hello ~team:"T0TEAM1" ~app_id:"A0LUNA";
  (match Outside.check delayed ~identity_tool_index ~tool_name ~input with
   | Ask recovered ->
     check bool "the original request keeps its scope" true
       (Yojson.Safe.equal scope (Outside.scope recovered))
   | Reject detail -> fail detail
   | Run -> fail "a rechecked request still needs review");
  let obsolete () =
    check bool "the original request expired" true
      (Outside.check_reviewer review reviewer = Registry.Obsolete);
    (match call () with
     | Reject _ -> ()
     | Ask _ | Run -> fail "a stale guest request cannot be reclassified or requeued");
    match Outside.gate review ~causal_context:None
            ~on_deferred:(fun ~approval_id:_ -> fail "the guest no longer has this grant") () with
    | Block _ -> ()
    | _ -> fail "the gate must refuse this sender"
  in
  revoke ();
  obsolete ();
  let continuation = reinvite () in
  obsolete ();
  (match Outside.check (restart ()) ~identity_tool_index ~tool_name ~input with
   | Reject _ -> ()
   | Ask _ | Run -> fail "the original route cannot adopt a replacement invitation");
  match Outside.check (restart ~continuation ()) ~identity_tool_index ~tool_name ~input with
  | Ask next -> check bool "reinviting the same sender changes the approval"
                  false (Yojson.Safe.equal scope (Outside.scope next))
  | Reject detail -> fail detail
  | Run -> fail "the new grant needs its own decision"
;;

let with_unreadable_accounts (installation : F.t) f =
  (* Publish the same log with a store that cannot confirm it, then restore
     the original live zone without altering the invitation or the session. *)
  let store_path = Filename.concat installation.root "empty-approval-test-store" in
  Out_channel.with_open_text store_path ignore;
  let now_ms = installation.now_ms in
  let zone =
    Authz_zone.open_at_start ~changes:None ~now_ms ~log_path:installation.log_path ~store_path
    |> Result.map_error Authz_zone.open_error_to_string |> ok
  in
  (match Authz_zone.read zone with
   | Error Authz_zone.Store_answers_nothing -> ()
   | Error reason -> fail (Authz_zone.uncertain_to_string reason)
   | Ok _ -> fail "expected an unreadable account store");
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Multi_account
       { zone; base_path = installation.base_path; now = fun () -> Float.of_int (now_ms ()) /. 1000. })
    f
;;

let test_pending_review recovery () =
  with_guest_request @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~original:_ ~revoke ~reinvite:_ ->
  let call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  let review = match call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "expected a guest review" in
  let registry = Registry.create () and base_path = installation.base_path in
  let reviewer = L.Masc_person installation.admin_user_id in
  let tool_call_id = "held" and approval_id = Random_id.uuid_v7 () in
  let claims = ref 0 in
  let answer decision =
    Registry.settle_reviewed registry ~base_path ~keeper_name ~tool_call_id ~approval_id ~reviewer
      ~claim:(fun () -> incr claims; true) decision
  in
  let on_registered () =
    verifying ();
    List.iter (fun decision ->
      check bool "the same ask stays open during app verification" true
        (answer decision = Registry.Reviewer_unauthorized);
      check int "the rechecking app never claims the prompt" 0 !claims)
      [Registry.Approve; Registry.Deny];
    hello ~team:"T0TEAM1" ~app_id:"A0LUNA";
    with_unreadable_accounts installation (fun () ->
      List.iter (fun decision ->
        check bool "an uncertain read cannot settle the question" true
          (answer decision = Registry.Reviewer_unauthorized);
        check int "the shared prompt is not claimed" 0 !claims;
        match Registry.pending ~base_path registry with
        | [ pending ] -> check string "the original question remains" approval_id pending.approval_id
        | _ -> fail "expected exactly one pending question")
        [ Registry.Approve; Registry.Deny ];
      match call () with
      | Reject detail -> check bool "the refusal identifies a read failure" true
          (String_util.contains_substring detail "could not be read")
      | Ask _ | Run -> fail "a new call needs a readable account record");
    match recovery with
    | `Answer decision ->
      check bool "the same question accepts a current answer" true (answer decision = Registry.Settled)
    | `Revoke ->
      revoke ();
      check bool "confirmed revocation closes the question" true
        (answer Registry.Approve = Registry.Question_obsolete)
  in
  let outcome, actor = Registry.await_reviewed ~base_path ~clock ~timeout_sec:1.
      ~check_reviewer:(Outside.check_reviewer review) registry ~on_registered ~keeper_name
      ~tool_call_id ~approval_id ~tool_name ~args:(Yojson.Safe.to_string input)
      ~question:"Run it?" ~because:(Outside.because review) in
  check int "the prompt was claimed once" 1 !claims;
  check int "no question remains" 0 (List.length (Registry.pending ~base_path registry));
  match recovery with
  | `Answer decision -> check bool "only the later answer counted" true
      (outcome = Registry.Answered decision && actor = Some reviewer)
  | `Revoke -> check bool "no approval survived revocation" true
      (outcome = Registry.Invalidated && actor = None)
;;

let test_slack_observation () =
  with_slack @@ fun () ->
  let team = "T0TEAM1" and owner = "U0OWNER" in
  let source (installation : F.t) =
    register_owner installation ~team ~owner;
    let environment = Runtime_account_access.Multi_account_zone installation.zone in
    let place = Slack_sender_access.Channel { team_id = Some team; channel_id = "C0CHAT" } in
    let route = ok (Keeper_continuation_channel.slack ~sender_team_id:None
      ~team_id:(Some team) ~channel_id:"C0CHAT" ~thread_ts:None ~user_id:owner) in
    match Slack_sender_access.decide_with_registration environment
            ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:owner ~place with
    | Linked_and_allowed _, Some reference ->
      Some (ok (Keeper_continuation_channel.with_slack_registration route reference))
    | _ -> fail "expected an owner registration"
  in
  with_session ~source @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  let call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  ok (Record.enter ~session_dir [L.Workspace]);
  check bool "unmatched observation" true (call () = Outside.Run);
  ok (Record.enter ~session_dir [L.Web_domain "docs.example.org"]);
  let review = match call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "the web author still counts"
  in
  let admin = L.Masc_person installation.admin_user_id in
  check bool "review by the registered owner" true (Outside.accepts review admin);
  with_unreadable_accounts installation (fun () ->
    check bool "an observation keeps its pending review" true
      (Outside.check_reviewer review admin = Registry.Unauthorized));
  check bool "the verified owner can answer again" true (Outside.accepts review admin);
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  check bool "the same observation needs the same app" true
    (Outside.check_reviewer review admin = Registry.Obsolete)
;;

let test_slack_disabled () =
  with_slack @@ fun () ->
  let team = "T0TEAM1" and owner = "U0OWNER" in
  let source (installation : F.t) =
    register_owner installation ~team ~owner;
    let body = Result.get_ok (Authz_mode_event.to_body
      { event = Authz_mode_event.Off; workspace_id = installation.workspace_id }) in
    (match Authz_zone.commit installation.zone
             { author = Authz_records.Author.Local_operator
             ; kind = Authz_record.Kind.Mode_event; body } with
     | Ok _ -> ()
     | Error e -> fail (Authz_zone.error_detail e));
    Some (ok (Keeper_continuation_channel.slack ~sender_team_id:(Some team)
      ~team_id:(Some team) ~channel_id:"C0CHAN1" ~thread_ts:None ~user_id:owner))
  in
  with_session ~source @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~session_dir ~write:_ ->
  ok (Record.enter ~session_dir [L.Web_domain "docs.example.org"]);
  match Outside.check turn ~identity_tool_index ~tool_name ~input with
  | Reject _ -> ()
  | Ask _ | Run -> fail "an unavailable Slack authority cannot open the request"
;;

let test_discord_sender () =
  let source _ =
    Some (ok (Keeper_continuation_channel.discord ~guild_id:None ~channel_id:"42"
      ~parent_channel_id:None ~thread_id:None ~user_id:"99" ())) in
  with_session ~source @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  ok (Record.enter ~session_dir [L.Bot_app "B1"]);
  match Outside.check turn ~identity_tool_index ~tool_name ~input with
  | Ask review ->
    check bool "the manager can review" true (Outside.accepts review (L.Masc_person installation.admin_user_id))
  | Reject detail -> fail detail
  | Run -> fail "the bot's contribution requires review"
;;

let test_chat () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  ok (Record.enter ~session_dir [L.Bot_app "B1"]);
  let base_path = installation.base_path and registry = Registry.create () in
  let modes = Mode.shared () in
  let set mode = ignore (ok (Mode.set modes ~base_path ~keeper_name ~actor:"test" mode)) in
  let before = Mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set before) @@ fun () ->
  set Mode.Yolo;
  let publish = function
    | Keeper_chat_events.Tool_approval_requested { approval_id; tool_call_id; _ } ->
      let answer person =
        Registry.settle ~base_path ~reviewer:(L.Masc_person person) registry
          ~keeper_name ~approval_id ~tool_call_id Registry.Approve in
      check bool "a different person leaves the question pending" false
        (answer installation.worker_user_id);
      check bool "the requested human can answer" true (answer installation.admin_user_id)
    | _ -> ()
  in
  let base = Gate.create ~registry ~base_path ~keeper_name ~clock ~timeout_sec:(Some 1.)
    ~late_approvals:(Keeper_late_approval.create ()) ~publish ~redact_text:Fun.id in
  let gate = Gate.attach base turn ~identity_tool_index and invocation = invocation () in
  let event = Agent_core.Hooks.PreToolUse { invocation; tool_name; input; usage = None } in
  match gate.pre_tool_use ~identity_tool_index event with
  | ElicitToolApproval prompt ->
    check bool "one settled manual question" true
      (gate.tool_approval { prompt; invocation; tool_name; input } = Agent_core.Hooks.Approved)
  | _ -> fail "Yolo cannot replace the selected human"
;;

let test_changed_review timing () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  let module Late = Keeper_late_approval in
  let base_path = installation.base_path and registry = Registry.create () in
  let reviewer = L.Masc_person installation.admin_user_id in
  let late_approvals = Late.create () in
  ok (Record.enter ~session_dir [L.Bot_app "B1"]);
  let review = match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask review -> review
    | Run | Reject _ -> fail "expected human review" in
  if timing = `Remembered then (
    let now = Eio.Time.now clock and approval_id = Random_id.uuid_v7 () in
    Late.note_timed_out late_approvals ~now ~scope:(Outside.scope review)
      ~base_path ~keeper_name ~approval_id ~tool_call_id:"old" ~tool_name ~args:input ();
    check bool "original review remembered" true
      (Late.remember_late late_approvals ~now ~base_path ~keeper_name ~reviewer
         ~approval_id ~tool_call_id:"old" ~actor:"manager" Registry.Approve ()
       = Late.Remembered { tool_name }));
  let fresh = ref false in
  let publish = function
    | Keeper_chat_events.Tool_approval_requested { approval_id; tool_call_id; _ } ->
      let answer () =
        Registry.settle ~base_path ~reviewer registry ~keeper_name
          ~approval_id ~tool_call_id Registry.Approve
      in
      if !fresh || timing = `Settlement then
        check bool "the current question can be answered" true (answer ())
      else (
        ok (Record.enter ~session_dir [L.Web_domain "changed.example.org"]);
        if timing = `Pending then (
          check bool "an obsolete approval was not accepted" false (answer ());
          check int "obsolete wait removed" 0 (List.length (Registry.pending registry))))
    | Keeper_chat_events.Tool_approval_settled _ when timing = `Settlement && not !fresh ->
      ok (Record.enter ~session_dir [L.Web_domain "changed.example.org"])
    | _ -> ()
  in
  let base = Gate.create ~registry ~base_path ~keeper_name ~clock ~timeout_sec:None
    ~late_approvals ~publish ~redact_text:Fun.id in
  let gate = Gate.attach base turn ~identity_tool_index in
  let call () =
    let invocation = invocation () in
    let event = Agent_core.Hooks.PreToolUse { invocation; tool_name; input; usage = None } in
    match gate.pre_tool_use ~identity_tool_index event with
    | ElicitToolApproval prompt ->
      Eio.Time.with_timeout_exn clock 2. (fun () ->
        gate.tool_approval { prompt; invocation; tool_name; input })
    | _ -> fail "the current writers require approval"
  in
  check bool "the old answer cannot run this call" true (call () = Agent_core.Hooks.Denied);
  fresh := true;
  check bool "next attempt asks about the new writers" true (call () = Agent_core.Hooks.Approved)
;;

let test_approved_review_waits_for_accounts ~resuming () =
  with_session ~persist:true @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  let base_path = installation.base_path in
  let install () =
    Queue.For_testing.reset_runtime_state ();
    ignore (Queue.install_persistence ~base_path
            |> Result.map_error Result_row.install_error_to_string |> ok)
  in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  install ();
  ok (Record.enter ~session_dir [L.Web_domain "news.example.org"]);
  let ids = ref [] in
  let run ?cycle_grant () =
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask review ->
      Outside.gate review ?cycle_grant ~causal_context:None
        ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) ()
    | Reject detail -> fail detail
    | Run -> fail "a web source requires human approval"
  in
  let id =
    let outcome = run () in
    match outcome, !ids with
    | Block _, [Some id] -> id
    | _ -> fail "expected one initial question"
  in
  ignore (Queue.resolve_as_reviewer ~base_path ~id ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~reviewer:(fun ~keeper ->
        check string "the manager reviews the right Keeper" keeper_name keeper;
        Some installation.admin_user_id) ()
    |> Result.map_error Queue.resolve_error_to_string |> ok);
  let channel = ok (Keeper_continuation_channel.keeper ~keeper_name) in
  let cycle_grant =
    Keeper_gate.cycle_grant_of_resolution { approval_id = id; channel; decision = Hitl_approved }
    |> Option.get
  in
  let state () = Queue.approved_resolution_state ~base_path ~id
    |> Result.map_error Result_row.grant_error_to_string |> ok in
  check bool "the approved call is ready" true (state () = Result_row.Resolution_unconsumed);
  with_unreadable_accounts installation (fun () ->
    let cycle_grant = if resuming then Some cycle_grant else None in
    match run ?cycle_grant () with
    | Block _ -> ()
    | _ -> fail "the tool must wait for the reviewer check");
  install ();
  check bool "the same durable grant remains" true (state () = Result_row.Resolution_unconsumed);
  check int "the caller received no replacement question" 1 (List.length !ids);
  check int "there is no new question after restart" 0
    (Queue.list_pending_entries_for_workspace ~base_path
       |> Result.map_error Result_row.storage_error_to_string |> ok |> List.length);
  (match run ~cycle_grant () with
   | Continue -> ()
   | _ -> fail "the original wake should release the reviewed call after recovery");
  install ();
  check bool "the original grant is spent once" true (state () = Result_row.Resolution_consumed)
;;

let test_no_chat () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~session_dir ~write:_ ->
  let base_path = installation.base_path in
  let module Queue = Keeper_approval_queue in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter ~session_dir [L.Web_domain "news.example.org"]);
  let ids = ref [] in
  let on_review review =
    Outside.gate review ~causal_context:None
      ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) () in
  let hook = Outside.before_call turn ~identity_tool_index ~on_review in
  let event = Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None } in
  let held () =
    match hook event with
    | Block _ -> ()
    | _ -> fail "there is no chat to wait on, so the call must park"
  in
  held ();
  held ();
  match !ids with
  | [Some a; Some b] -> check string "only one pending call" a b
  | _ -> fail "the two holds need durable approvals"
;;

let () =
  run "Keeper approvals for outside text"
    [ "source", [ test_case "fresh record and live rules" `Quick test_policy
                ; test_case "Slack accounts off" `Quick test_slack_disabled
                ; test_case "observed Slack channel" `Quick test_slack_observation
                ; test_case "Slack grant ended or replaced" `Quick test_slack_sender
                ; test_case "Discord uses its own admission" `Quick test_discord_sender ]
    ; "pending", [ test_case "approve after account recovery" `Quick (test_pending_review (`Answer Registry.Approve))
                 ; test_case "deny after account recovery" `Quick (test_pending_review (`Answer Registry.Deny))
                 ; test_case "confirm revocation after account recovery" `Quick (test_pending_review `Revoke) ]
    ; "host", [ test_case "Yolo still waits" `Quick test_chat
              ; test_case "writer joins a pending review" `Quick (test_changed_review `Pending)
              ; test_case "writer joins a remembered review" `Quick (test_changed_review `Remembered)
              ; test_case "writer joins during settlement" `Quick (test_changed_review `Settlement)
              ; test_case "a folded decision survives an account outage" `Quick
                  (test_approved_review_waits_for_accounts ~resuming:false)
              ; test_case "a wake survives an account outage" `Quick
                  (test_approved_review_waits_for_accounts ~resuming:true)
              ; test_case "no chat parks the call" `Quick test_no_chat ]
    ]
