open Alcotest
open Masc
module L = Outside_text_laws
module Outside = Keeper_outside_text
module Gate = Keeper_tool_approval_gate
module Mode = Keeper_tool_approval_mode
module Record = Keeper_session_record
module Registry = Keeper_tool_approval_registry
let dashboard_reviewer = Keeper_approval_reviewer.For_testing.dashboard
module F = Masc_test_rbac_fixture

let keeper_name = "luna"
let running_trace = "review-trace"
let tool_name = "Execute"
let input = `Assoc ["argv", `List [`String "ls"]; "cwd", `String "."]
let identity_tool_index = Keeper_identity_tool_index.empty
let ok = function Ok x -> x | Error detail -> fail detail

let start_record = Masc_test_deps.start_session_record

let with_session ?(source = fun _ -> None) ?(persist = false)
      ?(writers = {|"web", "bot", "guest"|}) ?(ask = {|"runs_code"|})
      ?(mode = Keeper_gate_mode.Manual) ?(pooled = false) run =
  Eio_main.run @@ fun env ->
  let restore = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    match restore with None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs)
  @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  F.with_fixture ~operator_keepers:[keeper_name] @@ fun installation ->
  let base_path = installation.base_path in
  let config = Workspace.default_config base_path in
  ignore (ok (Keeper_gate_mode.set config ~actor:"test" mode));
  let meta = ok (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String running_trace])) in
  if persist then ok (Keeper_meta_store.replace_snapshot config meta);
  let place = Keeper_tool_entry.place ~config ~meta in
  start_record place;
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
writers = [%s]
ask = [%s]
|} enabled keeper_name writers ask)
  in
  write ~enabled:true;
  let continuation = source installation in
  let restart ?(continuation = continuation) ?(stimuli = []) ?(current_task_id = meta.current_task_id)
      ?(principal = L.Nobody) ?(asked_for = fun (_ : Keeper_approval_origin.t) -> principal)
      ?before_create () =
    let meta = { meta with current_task_id } in
    let chat_writer = lazy (Keeper_chat_writer.of_route ~keeper_name continuation) in
    Option.iter (fun f -> f (Lazy.force chat_writer)) before_create;
    Outside.create ~config ~config_root ~meta ~stimuli ~continuation ~chat_writer ~principal ~asked_for
  in
  let run () =
    run ~clock:(Eio.Stdenv.clock env) ~installation ~turn:(restart ()) ~restart ~place ~write
  in
  if not pooled
  then run ()
  else
    Eio.Switch.run @@ fun sw ->
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests run
;;

let invocation () =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id:"call" ~turn:1
    ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1
              ; execution_mode = Agent_core.Tool_contract.Serial }
    ~completion:Agent_core.Tool_contract.Continue_after_success
;;

let test_policy () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write ->
  let check_call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  check bool "no outside writer" true (check_call () = Outside.Run);
  ok (Record.enter place [L.Workspace]);
  check bool "not selected" true (check_call () = Outside.Run);
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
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
  ok (Record.enter place [L.Bot_app "another"]);
  check bool "an arriving writer invalidates a live approval" false (Outside.accepts review admin);
  (match check_call () with
   | Ask changed -> check bool "new writers have a different binding" false
                      (Yojson.Safe.equal scope (Outside.scope changed))
   | Run | Reject _ -> fail "the updated request needs its own decision");
  write ~enabled:false;
  check bool "no lingering policy" true (check_call () = Outside.Run);
  write ~enabled:true;
  Sys.remove (Record.path place);
  match check_call () with
  | Ask _ -> fail "a missing session has no possible reviewer"
  | Reject _ -> ()
  | Run -> fail "a missing session cannot clear the rule"
;;

let test_web_read_changes_next_decision () =
  with_session ~writers:{|"web"|} ~mode:Keeper_gate_mode.Auto_judge
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let config = Workspace.default_config installation.base_path in
  let meta = ok (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String running_trace])) in
  let check_call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  let fetch status =
    Tool_misc_web_fetch.with_http_get_for_test
      (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _ -> Ok (Some status, "page text"))
    @@ fun () ->
    Keeper_tool_in_process_runtime.handle_web_fetch_with_outcome
      ~fits_ceiling:(fun _ -> true) ~config ~meta
      ~args:(`Assoc ["url", `String "https://journal.example.org/article"]) ()
  in
  ok (Record.enter place [ L.Unknown_writer ]);
  check bool "unknown alone does not match web" true (check_call () = Outside.Run);
  check bool "the upstream request failed" true
    ((fetch 404).disposition = Tool_result.Failed Tool_result.Dependency_unavailable);
  check bool "a failed request returned no page" true (check_call () = Outside.Run);
  let result = fetch 200 in
  check bool "the page reached the caller" true (result.disposition = Tool_result.Completed ());
  match check_call () with
  | Run -> fail "the next command must ask after reading a web page"
  | Reject detail -> fail detail
  | Ask review ->
    check bool "the question names the source" true
      (String_util.contains_substring (Outside.because review) "journal.example.org")
;;

(* The turn's own list says what an exported tool does; the table of masc's
   tools holds none. *)
let test_an_addon_read_runs () =
  with_session ~ask:{|"writes_outside"|}
  @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let index ~operator_owned =
    let owner =
      Lane_addon_tool_export.naming_reads
        (Lane_addon_tool_export.create_owner ~installation_id:"inbox" ~package_id:"inbox"
          ~instance_id:"inbox-1")
        ~operator_owned ~read_tools:["inbox_read"]
    in
    let descriptor name =
      Keeper_lane_addon_descriptor.create
        (Lane_addon_tool_export.create ~owner
           ~tool:(Mcp_protocol.Mcp_types.make_tool ~name ()))
    in
    Keeper_identity_tool_index.of_tools
      ~descriptors:[descriptor "inbox_read"; descriptor "inbox_send"] []
  in
  let runs ~operator_owned tool_name =
    let identity_tool_index = index ~operator_owned in
    let ordinary =
      match Keeper_tool_approval_policy.verdict_for ~identity_tool_index ~tool_name ~input:(`Assoc []) with
      | Run -> true
      | Ask _ -> false
    in
    match Outside.check turn ~identity_tool_index ~tool_name ~input:(`Assoc []) with
    | Outside.Run -> ordinary
    | Ask _ ->
      check bool "both policies ask" false ordinary;
      false
    | Reject detail -> fail detail
  in
  check bool "the operator's package names the read" true (runs ~operator_owned:true "inbox_read");
  check bool "a tool it does not name asks" false (runs ~operator_owned:true "inbox_send");
  check bool "a package nobody vouched for names none" false (runs ~operator_owned:false "inbox_read")
;;

let rule_reads_on_the_pool () =
  let open Yojson.Safe.Util in
  let counted = Pool_wait.to_json () in
  List.concat_map
    (fun lane -> counted |> member lane |> member "by_name" |> to_list)
    [ "read"; "background" ]
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Keeper_outside_text.rules_and_effect" (job |> member "name" |> to_string))
  |> List.fold_left (fun sum job -> sum + (job |> member "count" |> to_int)) 0
;;

(* A tool call reads the rules before it runs. *)
let test_a_call_reads_its_rules_on_the_pool () =
  with_session ~pooled:true
  @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let before = rule_reads_on_the_pool () in
  (match Outside.check turn ~identity_tool_index ~tool_name ~input with
   | Ask _ -> ()
   | Reject detail -> fail detail
   | Run -> fail "a web author must ask");
  check int "one pool job read them" 1 (rule_reads_on_the_pool () - before)
;;

(* Every Keeper that talked before the record existed has no file. The row
   says whether text of unknown writers asks; a missing file never refuses
   the work of a Keeper for good. *)
let test_conversation_older_than_its_record () =
  let older ~turn ~place =
    Sys.remove (Record.path place);
    ok (Record.enter_continuation place ~trace_id:(ok (Keeper_id.Trace_id.of_string running_trace)) ~made_in:[] []);
    Outside.check turn ~identity_tool_index ~tool_name ~input
  in
  (with_session @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
   check bool "a row that does not name unknown lets the Keeper work" true
     (older ~turn ~place = Outside.Run);
   ok (Record.enter place [L.Web_domain "docs.example.org"]);
   match Outside.check turn ~identity_tool_index ~tool_name ~input with
   | Ask _ -> ()
   | Reject detail -> fail detail
   | Run -> fail "a named writer who arrives later must ask");
  with_session ~writers:{|"unknown"|}
  @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
  match older ~turn ~place with
  | Ask _ -> ()
  | Reject detail -> fail detail
  | Run -> fail "a row that names unknown must ask"
;;

(* A scheduled turn has no principal. The words of a person who may order the
   Keeper ask nothing there; a colleague's do, until the records say the
   colleague may order it too. *)
let test_managers_words_in_a_turn_nobody_opened () =
  with_session ~writers:{|"linked_person", "stranger", "bot"|}
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let asks () =
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask _ -> true
    | Run -> false
    | Reject detail -> fail detail
  in
  ok (Record.enter place [L.Masc_person installation.admin_user_id]);
  check bool "the manager's own words" false (asks ());
  ok (Record.enter place [L.Masc_person installation.worker_user_id]);
  check bool "a colleague's words beside them" true (asks ());
  (match F.grant_worker_admin installation with
   | Ok (_ : Authz_zone.committed) -> ()
   | Error why -> fail (Authz_zone.error_detail why));
  check bool "the colleague now manages the Keeper" false (asks ());
  ok (Record.enter place [L.Bot_app "B1"]);
  check bool "an app's words" true (asks ())
;;

(* The manager asks the Keeper about a held call before answering it. Their
   words leave the question as it was; a colleague's make it another one. *)
let test_manager_speaks_after_the_question () =
  with_session ~writers:{|"linked_person", "bot"|}
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let manager = L.Masc_person installation.admin_user_id in
  let ask () =
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "the app's words must ask"
  in
  ok (Record.enter place [L.Bot_app "B1"]);
  let review = ask () in
  ok (Record.enter place [manager]);
  check bool "the manager can still answer" true (Outside.accepts review manager);
  check bool "the same question comes again" true
    (Yojson.Safe.equal (Outside.scope review) (Outside.scope (ask ())));
  F.with_unreadable_zone (fun () ->
    check bool "unread accounts keep the question" true
      (Outside.check_reviewer review manager
       = Registry.Verification_pending Registry.Authority_snapshot);
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Reject _ -> ()
    | Run | Ask _ -> fail "unread accounts cannot put a new question");
  ok (Record.enter place [L.Masc_person installation.worker_user_id]);
  check bool "a colleague's words drop the approval" false (Outside.accepts review manager)
;;

let set_mode (installation : F.t) mode =
  let config = Workspace.default_config installation.base_path in
  ignore (ok (Keeper_gate_mode.set config ~actor:"test" mode))
;;

(* Always Allow answers ordinary work. A row still asks there, and the judge
   answers it. *)
let test_mode_chooses_who_answers () =
  with_session ~mode:Keeper_gate_mode.Always_allow
  @@ fun ~clock:_ ~installation ~turn ~restart:_ ~place ~write:_ ->
  let ask () =
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "a selected writer must ask"
  in
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  check bool "the judge answers" true (Outside.answerer (ask ()) = L.Asks_judge);
  set_mode installation Keeper_gate_mode.Manual;
  check bool "Manual leaves a person" true (Outside.answerer (ask ()) = L.Asks_person);
  set_mode installation Keeper_gate_mode.Auto_judge;
  check bool "Auto Judge asks the judge" true (Outside.answerer (ask ()) = L.Asks_judge);
  (* This Keeper has no Slack app, so the account's standing is not read, and
     an account without a workspace never can be. *)
  ok (Record.enter place [L.Slack_account (Some "T_ELSEWHERE", "U_ELSEWHERE")]);
  check bool "the judge answers for an account that could not be read" true
    (Outside.answerer (ask ()) = L.Asks_judge);
  ok (Record.enter place [L.Slack_account (None, "U_ELSEWHERE")]);
  check bool "and for one without a workspace" true
    (Outside.answerer (ask ()) = L.Asks_judge);
  set_mode installation Keeper_gate_mode.Manual;
  check bool "Manual still leaves a person" true (Outside.answerer (ask ()) = L.Asks_person)
;;

(* A row that names neither unknown nor the account still asks: the account
   may be one the row names. *)
let test_unread_account_asks () =
  with_session @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
  let asks label writer expected =
    ok (Record.enter place [writer]);
    let asked =
      match Outside.check turn ~identity_tool_index ~tool_name ~input with
      | Ask _ -> true
      | Run -> false
      | Reject detail -> fail detail
    in
    check bool label expected asked
  in
  asks "text whose writer nobody recorded" L.Unknown_writer false;
  asks "a Slack account without a workspace" (L.Slack_account (None, "U_ELSEWHERE")) true
;;

let live_gate ?(identity_tool_index = identity_tool_index) base turn =
  Gate.attach base turn ~identity_tool_index
    ~on_review:(fun ~live review ->
      Outside.gate review ?live ~causal_context:None
        ~on_deferred:(fun ~approval_id:_ -> fail "this question must stay in the live chat") ())
;;

let check_chat_question ?(identity_tool_index = identity_tool_index)
    ?(before_request = fun call -> call ())
    ?(before_answer = fun ~registry:_ ~approval_id:_ ~tool_call_id:_ answer -> answer ())
    ?(call = (tool_name, input)) ?(redact_text = Fun.id)
    ?(on_approval = Fun.id) ?(accepted = true) ?(released = accepted)
    ?(on_stop = fun _ _ -> ())
    ?(timeout_sec = 1.) ~origin ~clock ~(installation : F.t) ~turn () =
  let tool_name, input = call in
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
      let settled = before_answer ~registry ~approval_id ~tool_call_id
          (fun () -> answer installation.admin_user_id) in
      check bool "only the original current scope can be answered" accepted settled
    | Keeper_chat_events.Tool_approval_settled { outcome = Answered_approve; _ } ->
      on_approval ()
    | Keeper_chat_events.Tool_approval_settled { outcome = Stopped_after_approval (source, why); _ } ->
      on_stop source why
    | _ -> ()
  in
  let base = Gate.create ~occurrence_for:(Fun.const None) ~origin ~registry ~base_path ~keeper_name ~clock ~timeout_sec:(fun () -> Some timeout_sec)
    ~late_approvals:(Keeper_late_approval.create ()) ~publish ~redact_text in
  let gate = live_gate ~identity_tool_index base turn and invocation = invocation () in
  let event = Agent_core.Hooks.PreToolUse { invocation; tool_name; input; usage = None } in
  match before_request (fun () -> gate.pre_tool_use ~identity_tool_index event) with
  | ElicitToolApproval prompt ->
    let expected = if released then Agent_core.Hooks.Approved else Agent_core.Hooks.Denied in
    check bool "the decision stays with the original question" true
      (gate.tool_approval { prompt; invocation; tool_name; input } = expected)
  | _ -> fail "Yolo cannot replace the selected human"
;;

let grant_admin installation =
  match F.grant_worker_admin installation with
  | Ok (_ : Authz_zone.committed) -> ()
  | Error why -> fail (Authz_zone.error_detail why)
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

let team = "T0TEAM1" and owner = "U0OWNER" and channel_id = "C0CHAT"

(* What the registered owner wrote in a channel without calling the Keeper. *)
let owner_observation ?(thread_ts = None) (installation : F.t) =
  register_owner installation ~team ~owner;
  let environment = Runtime_account_access.Multi_account_zone installation.zone in
  let place = Slack_sender_access.Channel { team_id = Some team; channel_id } in
  let route = ok (Keeper_continuation_channel.slack ~sender_team_id:None
    ~team_id:(Some team) ~channel_id ~thread_ts ~user_id:owner) in
  match Slack_sender_access.decide_with_registration environment
          ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:owner ~place with
  | Linked_and_allowed _, Some reference ->
    Some (ok (Keeper_continuation_channel.with_slack_registration route reference))
  | _ -> fail "expected an owner registration"
;;

let test_rule_changes_during_verification () =
  with_slack @@ fun () ->
  with_session ~source:(fun installation -> owner_observation installation)
  @@ fun ~clock ~installation:_ ~turn ~restart:_ ~place ~write ->
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let check_after_change ~enabled =
    write ~enabled:(not enabled);
    verifying ();
    let before_review () =
      write ~enabled;
      hello ~team ~app_id:"A0LUNA";
      Ok ()
    in
    match Outside.check ~before_review turn ~identity_tool_index ~tool_name ~input with
    | Ask _ -> check bool "a disabled rule cannot hold the call" true enabled
    | Run -> check bool "a newly enabled rule must hold the call" false enabled
    | Reject detail -> fail detail
  in
  check_after_change ~enabled:true;
  check_after_change ~enabled:false;
  verifying ();
  let event = Agent_core.Hooks.PreToolUse
      { invocation = invocation (); tool_name; input; usage = None } in
  let on_review _ = fail "the disabled rule cannot open a question" in
  let result, () =
    Eio.Fiber.pair
      (fun () -> Outside.before_call ~clock turn ~identity_tool_index ~on_review event)
      (fun () -> Eio.Fiber.yield (); hello ~team ~app_id:"A0LUNA")
  in
  check bool "a host call can wait for the original app without a chat gate" true
    (result = Agent_core.Hooks.Continue)
;;

(* A row that names an answer in the same conversation holds the post there
   and leaves a post elsewhere to the rows that name that one. Rows that could
   not be read hold what leaves the conversation, and an answer nobody asked
   for once someone else's words are in it. *)
let test_an_answer_here_asks () =
  let thread = "1712345678.000100" in
  let post ?(at = channel_id) () =
    `Assoc [ "surface", `String "slack"; "channel_id", `String at
           ; "thread_ts", `String thread; "content", `String "hi" ]
  in
  let answered ~ask check_posts =
    with_slack @@ fun () ->
    with_session ~persist:true ~ask ~source:(owner_observation ~thread_ts:(Some thread))
    @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
    let call input =
      match Outside.check turn ~identity_tool_index ~tool_name:"keeper_surface_post" ~input with
      | Outside.Run -> "runs"
      | Ask review -> Outside.because review
      | Reject detail -> detail
    in
    let break_a_patch () =
      let config_root =
        (Config_dir_resolver.resolve_for_base_path ~base_path:installation.base_path).config_root.path
      in
      let path = Patchbay_toml.patch_file_path ~config_root ~id:"broken" in
      Out_channel.with_open_text path
        (fun out -> output_string out "[[outside_text]]\nkeeper = 1\n");
      fun () -> Sys.remove path
    in
    check string "nobody else wrote here" "runs" (call (post ()));
    let mend = break_a_patch () in
    check string "and no rule could name them" "runs" (call (post ()));
    mend ();
    ok (Record.enter place [L.Web_domain "docs.example.org"]);
    check_posts ~break_a_patch ~call
  in
  answered ~ask:{|"answers_here"|} (fun ~break_a_patch ~call ->
    check bool "the answer waits" true
      (String_util.contains_substring (call (post ())) "requires approval for answers_here");
    check string "a post elsewhere is another row's" "runs" (call (post ~at:"C0OTHER" ()));
    ignore (break_a_patch () : unit -> unit);
    check bool "unread rows stop the answer" true
      (String_util.contains_substring (call (post ())) "approval rules cannot be read");
    check bool "and hold a post elsewhere" true
      (String_util.contains_substring (call (post ~at:"C0OTHER" ()))
         "requires approval for posts_elsewhere"));
  answered ~ask:{|"posts_elsewhere"|} (fun ~break_a_patch:_ ~call ->
    check string "a row that does not name it" "runs" (call (post ()));
    check bool "still holds a post elsewhere" true
      (String_util.contains_substring (call (post ~at:"C0OTHER" ()))
         "requires approval for posts_elsewhere"))
;;

let test_slack_observation () =
  with_slack @@ fun () ->
  with_session ~source:(fun installation -> owner_observation installation) @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  ok (Record.enter place [L.Workspace]);
  check bool "unmatched observation" true (call () = Outside.Run);
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let review = match call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "the web author still counts"
  in
  let admin = L.Masc_person installation.admin_user_id in
  check bool "review by the registered owner" true (Outside.accepts review admin);
  F.with_unreadable_zone (fun () ->
    check bool "an observation keeps its pending review" true
      (Outside.check_reviewer review admin = Registry.Verification_pending Registry.Authority_snapshot));
  check bool "the verified owner can answer again" true (Outside.accepts review admin);
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  check bool "the same observation needs the same app" true
    (Outside.check_reviewer review admin = Registry.Obsolete)
;;

(* This ordinary Auto question is outside the fixture's runs_code rule. *)
let check_auto ~origin ~clock ~(installation : F.t) ~turn ~other_task =
  let module Late = Keeper_late_approval in
  let tool_name = "keeper_artifact_transfer" in
  let input = `Assoc ["action", `String "to_storage"; "storage", `String "team"; "path", `String "take.wav"] in
  let base_path = installation.base_path and registry = Registry.create () in
  let modes = Mode.shared () in
  let set mode = ignore (ok (Mode.set modes ~base_path ~keeper_name ~actor:"test" mode)) in
  let before = Mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set before) @@ fun () ->
  set Mode.Auto;
  let late_approvals = Late.create () in
  let owner = L.Masc_person installation.admin_user_id in
  let manager = L.Masc_person installation.worker_user_id in
  let call ?(wait = Some 0.02) turn respond =
    let published = ref None in
    let publish = function
      | Keeper_chat_events.Tool_approval_requested { approval_id; tool_call_id; because; _ } ->
        published := Some (approval_id, tool_call_id, because);
        let answer ?reviewer decision =
          Registry.settle ~base_path ?reviewer registry ~keeper_name ~approval_id ~tool_call_id decision in
        respond answer
      | _ -> ()
    in
    let base = Gate.create ~occurrence_for:(Fun.const None) ~origin ~registry ~base_path ~keeper_name ~clock ~timeout_sec:(fun () -> wait)
      ~late_approvals ~publish ~redact_text:Fun.id in
    let gate = live_gate base turn and invocation = invocation () in
    let event = Agent_core.Hooks.PreToolUse { invocation; tool_name; input; usage = None } in
    match gate.pre_tool_use ~identity_tool_index event with
    | ElicitToolApproval prompt ->
      let result = gate.tool_approval { prompt; invocation; tool_name; input } in
      let approval_id, tool_call_id, because =
        match !published with
        | Some question -> question
        | None -> fail "the approval gate ended without asking the registered reviewer"
      in
      check string "the public reason stays with Auto" prompt.because because;
      result, approval_id, tool_call_id
    | _ -> fail "Auto must ask before publishing to the shared folder"
  in
  let decide ?wait turn reviewer decision =
    let result, _, _ = call ?wait turn (fun answer ->
      (match origin with
       | Gate.Non_slack -> ()
       | Slack _ ->
         check bool "no anonymous Slack decision" false (answer Registry.Deny);
         List.iter (fun rejected ->
           check bool "a second administrator cannot decide" false (answer ~reviewer:manager rejected))
           [Registry.Approve; Registry.Deny];
         check int "only the owner can close the question" 1 (List.length (Registry.pending registry)));
      check bool "the current reviewer can decide" true (answer ~reviewer decision))
    in
    result
  in
  match origin with
  | Gate.Non_slack ->
    check bool "other channels keep ordinary approval" true
      (decide turn manager Registry.Approve = Agent_core.Hooks.Approved)
  | Slack _ ->
    check bool "an unbounded ordinary Slack question still reaches the owner" true
      (decide ~wait:None turn owner Registry.Approve = Agent_core.Hooks.Approved);
    let expired, approval_id, tool_call_id = call turn ignore in
    check bool "the unanswered question timed out" true (expired = Agent_core.Hooks.Timed_out);
    check bool "the owner's late decision was saved" true
      (Late.remember_late late_approvals ~base_path ~keeper_name ~approval_id ~tool_call_id
         ~actor:"owner" ~reviewer:owner Registry.Approve () = Late.Remembered { tool_name });
    check bool "an unrelated task asks independently" true
      (decide other_task owner Registry.Deny = Agent_core.Hooks.Denied);
    let replay, _, _ = call turn (fun _ ->
      check int "replay opens no waiter" 0 (List.length (Registry.pending registry))) in
    check bool "only the original task consumes the answer" true (replay = Agent_core.Hooks.Approved)
;;

let another_task = Some (ok (Keeper_id.Task_id.of_string "task-0042"))

let owner_address () =
  ok (Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
    ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0OWNER"
    ~thread_ts:None ~user_id:owner)
;;

let owner_dm (installation : F.t) =
  let registration = Authz_record.Hash.to_hex (F.slack_owner_link installation ~keeper:keeper_name) in
  ok (Keeper_continuation_channel.with_slack_registration (owner_address ()) registration)
;;

let test_auto_owner ~rechecking () =
  with_slack @@ fun () ->
  let route = owner_dm in
  let source installation =
    register_owner installation ~team ~owner;
    grant_admin installation;
    Some (route installation)
  in
  with_session ~source @@ fun ~clock ~installation ~turn ~restart ~place ~write ->
  write ~enabled:false;
  ok (Record.enter place [L.Slack_account (Some team, owner)]);
  let turn =
    if not rechecking then turn
    else (
      let before_create writer =
        check bool "the turn opened for the owner" true
          (writer = Slack_turn_admission_laws.Allowed installation.admin_user_id);
        verifying ()
      in
      let pending = restart ~before_create () in
      hello ~team ~app_id:"A0LUNA";
      pending)
  in
  check_auto ~origin:(Gate.origin_of_channel ~keeper_name (route installation))
    ~clock ~installation ~turn ~other_task:(restart ~current_task_id:another_task ())
;;

(* Exercise both paths on which a patch has no question to ask. *)
let check_unselected ~write turn ~live =
  let check_hook name args =
    let event = Agent_core.Hooks.PreToolUse
        { invocation = invocation (); tool_name = name; input = args; usage = None } in
    let on_review _ = fail "an unselected effect cannot open a question" in
    match Outside.before_call turn ~identity_tool_index ~on_review event with
    | Continue -> true
    | Block _ -> false
    | AdjustParams _ | ElicitInput _ | ElicitToolApproval _ | HookFailed _ | Nudge _ ->
      fail "expected the host to allow or refuse the call"
  in
  let read = check_hook "Read" (`Assoc ["file_path", `String "a.ml"]) in
  write ~enabled:false;
  let execute =
    Fun.protect ~finally:(fun () -> write ~enabled:true)
      (fun () -> check_hook tool_name input)
  in
  check (pair bool bool) "unselected and unconfigured calls agree on the turn's authority"
    (live, live) (read, execute)
;;

let scheduled channel : Keeper_event_queue.stimulus =
  { post_id = "schedule"; urgency = Normal; arrived_at = 1.
  ; payload = Schedule_due
      { occurrence_id = "occurrence"; schedule_instance_id = "instance"; schedule_id = "schedule"
      ; due_at = 1.; payload_digest = "digest"; title = None; message = "report"
      ; result_delivery = Some channel } }
;;

let test_missing_schedule_registration () =
  with_slack @@ fun () ->
  let source installation =
    register_owner installation ~team ~owner;
    Some (owner_dm installation)
  in
  with_session ~source @@ fun ~clock:_ ~installation ~turn:_ ~restart ~place ~write ->
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let wake route = restart ~continuation:(Some route) ~stimuli:[scheduled route] () in
  check_unselected ~write (wake (owner_dm installation)) ~live:true;
  let unbound = owner_address () in
  check_unselected ~write (wake unbound) ~live:false;
  verifying ();
  let before_review () = fail "waiting for an app cannot supply a missing registration" in
  match Outside.check (wake unbound) ~before_review ~identity_tool_index ~tool_name ~input with
  | Reject _ -> ()
  | Ask _ | Run -> fail "a current owner account cannot supply a past registration"
;;

let test_owner_schedule () =
  with_slack @@ fun () ->
  let source installation =
    register_owner installation ~team ~owner;
    Some (owner_dm installation)
  in
  with_session ~source @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart ~place ~write ->
  ok (Record.enter place [L.Web_domain "docs.example.org"]);
  let original = owner_dm installation in
  let due = scheduled original in
  let unbound = owner_address () in
  let check_delivery () =
    let wake = restart ~stimuli:[due] () in
    check_unselected ~write wake ~live:true;
    check_unselected ~write turn ~live:false;
    check_unselected ~write (restart ~stimuli:[due; scheduled unbound] ()) ~live:false;
    check bool "the original address cannot receive a post" true
      (Result.is_error (Keeper_chat_writer.takes_posts ~keeper_name (Some original)));
    match Outside.check wake ~identity_tool_index ~tool_name ~input with
    | Reject _ -> ()
    | Ask _ | Run -> fail "a schedule cannot revive a selected call's Slack authority"
  in
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  check_delivery ();
  let app_id = "AREPLACEMENT" in
  verifying ();
  hello ~team ~app_id;
  ignore (F.register_slack_owner installation ~keeper:keeper_name
    ~owner:installation.admin_user_id ~team ~user:owner ~app_id);
  check_delivery ()
;;

let tools_across_hello ~clock pending =
  check bool "no tools before the app verifies the guest" true
    (Outside.reply_only (Outside.prepare_for_tools pending));
  let turn, () =
    Eio.Fiber.pair
      (fun () -> Outside.prepare_for_tools ~clock pending)
      (fun () -> Eio.Fiber.yield (); hello ~team ~app_id:"A0LUNA")
  in
  turn
;;

let test_mention_guest_can_only_answer () =
  with_slack @@ fun () ->
  let source (installation : F.t) =
    register_owner installation ~team ~owner;
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:installation.base_path in
    let path = Patchbay_toml.patch_file_path ~config_root ~id:"slack" in
    ok (Fs_compat.save_file_atomic path {|[patch]
name = "list"
operator_authority = true
enabled = true
[[cables]]
id = "receive"
from = "keeper:luna.out.connector_message"
to = "keeper:luna.in.connector_turn"
when = "writer:guest;slack_mention:C0CHAT:U0PARTNER"
[[cables]]
id = "reply"
from = "keeper:luna.out.connector_answer"
to = "keeper:luna.in.connector_reply"
when = "writer:guest"
review = ""
|});
    let user_id = "U0PARTNER" in
    let environment = Runtime_account_access.Multi_account_zone installation.zone in
    let place = Slack_sender_access.Channel { team_id = Some team; channel_id } in
    let decision, registration = Slack_sender_access.decide_with_registration
      ~direct_mention:true environment ~keeper:keeper_name ~sender_team_id:(Some team)
      ~sender_user_id:user_id ~place in
    match decision, registration with
    | Guest { grant = Channel_mention; _ }, Some reference ->
        let route = ok (Keeper_continuation_channel.slack ~sender_team_id:(Some team)
          ~team_id:(Some team) ~channel_id ~thread_ts:(Some "100.000001") ~user_id) in
        Some (ok (Keeper_continuation_channel.with_slack_registration route reference))
    | _ -> fail "a channel mention should reach the answer cable"
  in
  with_session ~source @@ fun ~clock ~installation:_ ~turn ~restart ~place:_ ~write:_ ->
  let check_closed turn =
    check bool "the tool surface stays closed" true (Outside.reply_only turn);
    List.iter (fun tool_name ->
      match Outside.check turn ~identity_tool_index ~tool_name ~input with
      | Reject _ -> ()
      | Ask _ | Run -> failf "no tools for a mention-only guest: %s" tool_name)
      [ "Execute"; "slack_slack_read_thread"; "masc_keeper_msg" ]
  in
  check_closed turn;
  let pending = restart ~before_create:(fun _ -> verifying ()) () in
  (match Outside.check turn ~identity_tool_index ~tool_name ~input
           ~before_review:(fun () -> fail "a known mention must not wait for a tool") with
   | Reject _ -> ()
   | Run | Ask _ -> fail "reconnecting cannot reopen an existing mention");
  check_closed (tools_across_hello ~clock pending);
  (* A call that was already waiting during setup rechecks the same route. *)
  check_closed pending
;;

let with_registered_invitation ?persist run =
  with_slack @@ fun () ->
  let user = "U0GUEST1" in
  let grant (installation : F.t) id =
    let subject = Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link installation ~keeper:keeper_name
      ; team_id = Result.get_ok (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = Result.get_ok (Authz_types.Slack_user_id.of_string user) } in
    Authz_slack_guest.grant installation.zone ~author:installation.admin_user_id
      ~engine_name:(Result.get_ok (Authz_types.Engine_name.of_string keeper_name))
      ~subject ~draw:(fun () -> id)
    |> Result.map_error Authz_write.error_to_string |> ok
  in
  let route (installation : F.t) expected =
    let environment = Runtime_account_access.Multi_account_zone installation.zone in
    let reference =
      match Slack_sender_access.decide_with_registration environment
              ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:user
              ~place:(Slack_sender_access.Direct_message (Some team)) with
      | Guest { grant = Invitation grant; _ }, Some reference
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
    grant_admin installation;
    Some (route installation (grant installation original))
  in
  with_session ?persist ~source @@ fun ~clock ~(installation : F.t) ~turn ~restart ~place ~write ->
  let first = Result.get_ok (Authz_types.Slack_guest_grant_id.of_string original) in
  let channel = route installation first in
  let revoke () =
    Authz_slack_guest.revoke installation.zone ~author:installation.admin_user_id first
    |> Result.map_error Authz_write.error_to_string |> ok
  in
  let reinvite () = route installation (grant installation "slack-grant-next") in
  run ~clock ~installation ~turn ~restart ~write ~place ~user ~original ~channel ~revoke ~reinvite
;;

let with_invitation ?persist run =
  with_registered_invitation ?persist @@ fun ~clock ~installation ~turn ~restart ~write ~place
    ~user ~original ~channel ~revoke ~reinvite ->
  ok (Record.enter place [L.Slack_account (Some team, owner); L.Slack_account (Some team, user)]);
  run ~clock ~installation ~turn ~restart ~write ~user ~original ~channel ~revoke ~reinvite
;;

(* Both Keepers have granted the same invitation. Only one conversation
   has taken text from it. The owner sends the same follow-up in both. *)
let test_same_last_request_different_approvals () =
  let exercise earlier =
    with_registered_invitation @@ fun ~clock:_ ~(installation : F.t) ~turn:_ ~restart
      ~write:_ ~place ~user:_ ~original:_ ~channel ~revoke:_ ~reinvite:_ ->
    let owner = owner_dm installation in
    let first = match earlier with `Guest -> channel | `Owner -> owner in
    let projected =
      Keeper_approval_window.project ~place ~trace_id:running_trace ~keeper_name ~first ~owner
    in
    let turn = restart ~continuation:(Some owner)
        ~principal:(L.Person installation.admin_user_id) () in
    match earlier, Outside.check turn ~identity_tool_index ~tool_name ~input with
    | `Owner, Run -> projected
    | `Guest, Ask review ->
      check bool "the owner's review is still required" true
        (Outside.answerer review = L.Asks_person);
      check bool "the owner may approve this call" true
        (Outside.accepts review (L.Masc_person installation.admin_user_id));
      projected
    | _, Reject detail -> fail detail
    | `Guest, Run -> fail "narrowing the request lost a writer"
    | `Owner, Ask _ -> fail "issuing an invitation alone added a writer"
  in
  let mixed = exercise `Guest in
  let alone = exercise `Owner in
  check bool "both provider requests carry the same history" true (mixed = alone)
;;

(* The owner's answer has already won the live wait. Change only the
   invitation at the publication boundary, before control returns to the
   tool. The very same Slack account can ask again on the new invitation. *)
let test_reinvited_during_settlement () =
  with_invitation @@ fun ~clock ~installation ~turn ~restart ~write:_ ~user:_ ~original:_
      ~channel ~revoke ~reinvite ->
  let origin = Gate.origin_of_channel ~keeper_name channel in
  let replacement = ref None in
  let on_approval () =
    revoke ();
    replacement := Some (reinvite ())
  in
  let stopped = ref [] in
  let on_stop source reason = stopped := (source, reason) :: !stopped in
  check_chat_question ~on_approval ~on_stop ~released:false ~origin ~clock ~installation ~turn ();
  check bool "re-inviting the same person stops the original grant" true
    (!stopped = [Keeper_chat_events.Live_answer, Keeper_chat_events.Recheck_denied]);
  match !replacement with
  | None -> fail "the owner's approval must reach publication"
  | Some channel ->
    let fresh = restart ~continuation:(Some channel) () in
    check_chat_question ~origin:(Gate.origin_of_channel ~keeper_name channel)
      ~clock ~installation ~turn:fresh ()
;;

let test_slack_sender () =
  with_invitation @@ fun ~clock ~(installation : F.t) ~turn ~restart ~write
      ~user ~original ~channel ~revoke ~reinvite ->
  let environment = Runtime_account_access.Multi_account_zone installation.zone in
  check bool "the guest never receives the approval buttons" false
    (Slack_sender_access.may_post_approval environment ~keeper:keeper_name
       ~app_workspace:(Some team) channel);
  check_unselected ~write turn ~live:true;
  let call () = Outside.check turn ~identity_tool_index ~tool_name ~input in
  let review = match call () with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "the admitted guest's request needs the registered owner" in
  let reviewer = L.Masc_person installation.admin_user_id in
  check bool "the registered owner can review despite earlier messages" true
    (Outside.accepts review reviewer);
  check bool "a second administrator cannot decide for the owner" false
    (Outside.accepts review (L.Masc_person installation.worker_user_id));
  check bool "the guest cannot approve the request" false
    (Outside.accepts review (L.Slack_account (Some team, user)));
  (* The judge never answers in a turn a guest opened. In another turn the
     guest's text still asks, and the judge answers as for a stranger's. *)
  set_mode installation Keeper_gate_mode.Auto_judge;
  List.iter
    (fun (label, turn, answerer) ->
      match Outside.check turn ~identity_tool_index ~tool_name ~input with
      | Ask review -> check bool label true (Outside.answerer review = answerer)
      | Reject detail -> fail detail
      | Run -> fail "a guest's text must ask")
    [ "a person answers the guest's own turn", turn, L.Asks_person
    ; "the judge answers a later turn", restart ~continuation:None (), L.Asks_judge
    ];
  set_mode installation Keeper_gate_mode.Manual;
  let on_check = ref Fun.id in
  let observed_origin route =
    match Gate.origin_of_channel ~keeper_name route with
    | Non_slack -> fail "the guest's Slack route must be retained"
    | Slack { registration; authorize } ->
      Gate.Slack { registration; authorize = (fun () ->
        let result = authorize () in
        if not result then !on_check ();
        result) }
  in
  let origin = observed_origin channel in
  check_auto ~origin ~clock ~installation ~turn ~other_task:(restart ~current_task_id:another_task ());
  check_chat_question ~origin ~clock ~installation ~turn ();
  let during_outage ~registry ~approval_id ~tool_call_id answer =
    F.with_unreadable_zone (fun () ->
      (match Outside.check (restart ()) ~identity_tool_index ~tool_name ~input with
       | Reject _ -> ()
       | Run | Ask _ -> fail "an unreadable zone cannot establish a new sender");
      check bool "a failed snapshot is distinct from a changed registration" true
        (Outside.check_reviewer review reviewer = Registry.Verification_pending Registry.Authority_snapshot);
      List.iter (fun decision ->
        let actual = Registry.settle_reviewed ~base_path:installation.base_path ~reviewer
            ~claim:(fun () -> fail "an unreadable zone cannot claim the prompt")
            registry ~keeper_name ~approval_id ~tool_call_id decision in
        check bool "the same wait is retryable" true (actual = Registry.Review_pending);
        check int "an uncertain decision leaves the question open" 1
          (List.length (Registry.pending registry)))
        [ Registry.Approve; Registry.Deny ]);
    answer ()
  in
  check_chat_question ~before_answer:during_outage ~origin ~clock ~installation ~turn ();
  let across_hello ?(replace = Fun.id) run =
    Eio.Switch.run @@ fun sw ->
    let checked, signal = Eio.Promise.create () in
    on_check := (fun () -> if not (Eio.Promise.is_resolved checked) then Eio.Promise.resolve signal ());
    Fun.protect ~finally:(fun () -> on_check := Fun.id) @@ fun () ->
    let pending = Eio.Fiber.fork_promise ~sw run in
    Eio.Fiber.first
      (fun () -> Eio.Promise.await checked)
      (fun () -> ignore (Eio.Promise.await_exn pending); fail "the app check was skipped");
    check bool "the app check did not close the question" false (Eio.Promise.is_resolved pending);
    replace ();
    hello ~team ~app_id:"A0LUNA";
    Eio.Promise.await_exn pending
  in
  let before_request call = verifying (); across_hello call in
  check_chat_question ~before_request ~origin ~clock ~installation ~turn ();
  let before_answer ~registry ~approval_id ~tool_call_id answer =
    verifying ();
    (* Socket Mode owes an ACK. It must neither wait for its own hello
       nor claim the prompt while its workspace cannot be verified. *)
    let result = Registry.settle_reviewed ~base_path:installation.base_path
        ~reviewer:(L.Slack_account (Some team, owner)) registry
        ~claim:(fun () -> fail "a pending check cannot claim the Slack card")
        ~keeper_name ~approval_id ~tool_call_id Registry.Approve in
    check bool "the click can be retried" true (result = Registry.Review_pending);
    let still_open () =
      check int "the mutex is free and the question still open" 1
        (List.length (Registry.pending registry))
    in
    still_open ();
    Eio.Fiber.first (fun () -> ignore (answer ()); fail "a cancelled request cannot settle")
      (fun () -> Eio.Fiber.yield ());
    still_open ();
    across_hello ~replace:still_open answer
  in
  check_chat_question ~before_answer ~origin ~clock ~installation ~turn ();
  let after_timeout ~registry ~approval_id ~tool_call_id answer =
    verifying ();
    check bool "a dashboard deadline leaves the answer retryable" true
      (Registry.settle_reviewed ~base_path:installation.base_path ~reviewer registry
         ~claim:(fun () -> fail "the check has no verified sender")
         ~keeper_name ~approval_id ~tool_call_id Registry.Approve = Registry.Review_pending);
    check int "the request is still pending" 1 (List.length (Registry.pending registry));
    hello ~team ~app_id:"A0LUNA";
    answer ()
  in
  check_chat_question ~before_answer:after_timeout ~timeout_sec:0.01
    ~origin ~clock ~installation ~turn ();
  check bool "the grant is absent from the human question" false
    (String_util.contains_substring (Outside.because review) original);
  let scope = Outside.scope review in
  check bool "the approval exposes only the fingerprint" false
    (String_util.contains_substring (Yojson.Safe.to_string scope) original);
  let setup_during_hello () =
    restart ~before_create:(fun writer ->
      check bool "the turn already admitted this invitation" true
        (writer = Slack_turn_admission_laws.Guest);
      verifying ()) ()
  in
  let restored = tools_across_hello ~clock (setup_during_hello ()) in
  check bool "the original invitation keeps its tool policy after hello" false
    (Outside.reply_only restored);
  let pending = setup_during_hello () in
  let checks = ref 0 in
  let before_review () =
    incr checks;
    hello ~team ~app_id:"A0LUNA";
    Ok ()
  in
  (match Outside.check pending ~identity_tool_index ~tool_name ~input ~before_review with
   | Ask recovered ->
     check int "wait for the original app once" 1 !checks;
     check bool "the retry kept the exact invitation in its scope" true
       (Yojson.Safe.equal scope (Outside.scope recovered));
     check bool "the registered owner can still decide" true (Outside.accepts recovered reviewer)
   | Reject detail -> fail detail
   | Run -> fail "a pending sender cannot skip its configured review");
  let delayed = setup_during_hello () in
  hello ~team ~app_id:"A0LUNA";
  let obsolete () =
    check_unselected ~write turn ~live:false;
    check_unselected ~write (restart ~stimuli:[scheduled channel] ()) ~live:false;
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
  let next_route = reinvite () in
  obsolete ();
  (match Outside.check delayed ~identity_tool_index ~tool_name ~input with
   | Reject _ -> ()
   | Run | Ask _ -> fail "a new invitation cannot complete a pending setup");
  (match Outside.check (restart ()) ~identity_tool_index ~tool_name ~input with
   | Reject _ -> ()
   | Ask _ | Run -> fail "restarting cannot revive an expired Slack route");
  let restarted = restart ~continuation:(Some next_route) () in
  check_unselected ~write restarted ~live:true;
  (match Outside.check restarted ~identity_tool_index ~tool_name ~input with
   | Ask next -> check bool "reinviting the same sender changes the approval"
                   false (Yojson.Safe.equal scope (Outside.scope next))
   | Reject detail -> fail detail
   | Run -> fail "the new grant needs its own decision");
  let replace () =
    List.iter (fun app_id ->
      ignore (F.register_slack_owner installation ~keeper:keeper_name
        ~owner:installation.admin_user_id ~team ~user:owner ~app_id))
      [ "AREPLACEMENT"; "A0LUNA" ]
  in
  let before_answer ~registry:_ ~approval_id:_ ~tool_call_id:_ answer =
    verifying ();
    across_hello ~replace answer
  in
  check_chat_question ~before_answer ~accepted:false ~clock ~installation ~turn:restarted
    ~origin:(observed_origin next_route) ()
;;

let test_discord_sender () =
  let source _ =
    Some (ok (Keeper_continuation_channel.discord ~guild_id:None ~channel_id:"42"
      ~parent_channel_id:None ~thread_id:None ~user_id:"99" ())) in
  with_session ~source @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  grant_admin installation;
  check_auto ~origin:Gate.Non_slack ~clock ~installation ~turn ~other_task:turn;
  ok (Record.enter place
    [L.Bot_app "B1"; L.Slack_account (Some "T0TEAM1", "U0PREVIOUS")]);
  match Outside.check turn ~identity_tool_index ~tool_name ~input with
  | Ask review ->
    check bool "Discord accepts a Keeper manager without Slack" true
      (Outside.accepts review (L.Masc_person installation.worker_user_id))
  | Reject detail -> fail detail
  | Run -> fail "the bot's contribution requires review"
;;

(* The operator writes to Beta in Slack, and Luna hands Beta work. Luna has no
   Slack app, or one the operator registered through an account of another
   workspace. A reply brings the operator's words as the operator's, and a
   stranger's as a stranger's. *)
let test_delegated_reply ~own_app () =
  with_slack @@ fun () ->
  with_session ~writers:{|"guest", "stranger", "bot"|}
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let delegate = "beta" and team = "T0TEAM1" and operator = "U0OPERATOR" in
  let base_path = installation.base_path in
  F.register_operator_keeper installation delegate;
  ignore (F.register_slack_owner installation ~keeper:delegate
    ~owner:installation.admin_user_id ~team ~user:operator ~app_id:"A0BETA");
  if own_app then register_owner installation ~team:"T0TEAM2" ~owner:"U0OPERATOR2";
  let session = Record.place ~base_path ~keeper_name:delegate in
  Masc_test_deps.start_session_record session;
  let reply_after operation_id user =
    ok (Record.enter session [L.Slack_account (Some team, user)]);
    ok (Keeper_delegate_completion_wake.deliver ~base_path ~asked_by:keeper_name ~operation_id
          ~delegate ~terminal:(Keeper_event_queue.Delegate_replied "done") ());
    let brought (row : Keeper_event_queue.stimulus) =
      match row.payload with
      | Keeper_event_queue.Delegate_completed answer ->
        L.entry_writers (L.Carried_row answer.dc_writers)
      | _ -> fail "only replies were queued"
    in
    let queue = ok (Keeper_event_queue_persistence.load_result ~base_path ~keeper_name) in
    ok (Record.enter place (List.concat_map brought (Keeper_event_queue.to_list queue)))
  in
  let asks () =
    match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask _ -> true
    | Run -> false
    | Reject detail -> fail detail
  in
  reply_after "first" operator;
  check bool "asks about the operator's words" false (asks ());
  reply_after "second" "U0STRANGER";
  check bool "asks about a stranger's words beside them" true (asks ())
;;

let test_chat () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  ok (Record.enter place [L.Bot_app "B1"]);
  check_chat_question ~origin:Gate.Non_slack ~clock ~installation ~turn ()
;;

(* The attached gate words this question itself. *)
let test_the_question_shows_no_password () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  ok (Record.enter place [L.Bot_app "B1"]);
  let base =
    Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry:(Registry.create ())
      ~base_path:installation.base_path ~keeper_name ~clock ~timeout_sec:(fun () -> Some 1.)
      ~late_approvals:(Keeper_late_approval.create ()) ~publish:ignore
      ~redact_text:Observability_redact.redact_text
  in
  let gate = live_gate base turn in
  let input = `Assoc ["command", `String "deploy apply --password Hunter2 --force"] in
  match
    gate.pre_tool_use ~identity_tool_index
      (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
  with
  | ElicitToolApproval { question; _ } ->
    check string "the question"
      "Run Execute on deploy apply --password [REDACTED] --force?" question
  | _ -> fail "the bot's contribution requires review"
;;

let test_mixed_user () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let team = "T0TEAM1" and user = "U0PRIOR" in
  ignore (F.register_slack_owner installation ~keeper:keeper_name
    ~owner:installation.admin_user_id ~team ~user ~app_id:"A0LUNA");
  ok (Record.enter place
    [ L.Slack_account (Some team, user); L.Masc_person installation.admin_user_id
    ; L.Masc_person installation.worker_user_id; L.Bot_app "B1" ]);
  match Outside.check turn ~identity_tool_index ~tool_name ~input with
  | Ask review ->
    check bool "the manager who talked in the session can decide" true
      (Outside.accepts review (L.Masc_person installation.admin_user_id));
    check bool "a disconnected Slack account cannot decide" false
      (Outside.accepts review (L.Slack_account (Some team, user)));
    check bool "a colleague who wrote in the session cannot decide" false
      (Outside.accepts review (L.Masc_person installation.worker_user_id));
    grant_admin installation;
    check bool "the colleague can once the records let them order the Keeper" true
      (Outside.accepts review (L.Masc_person installation.worker_user_id))
  | Run | Reject _ -> fail "the bot's text requires review"
;;

let test_changed_review timing () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Late = Keeper_late_approval in
  let base_path = installation.base_path and registry = Registry.create () in
  let reviewer = L.Masc_person installation.admin_user_id in
  let late_approvals = Late.create () in
  ok (Record.enter place [L.Bot_app "B1"]);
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
        ok (Record.enter place [L.Web_domain "changed.example.org"]);
        if timing = `Pending then (
          check bool "an obsolete approval was not accepted" false (answer ());
          check int "obsolete wait removed" 0 (List.length (Registry.pending registry))))
    | Keeper_chat_events.Tool_approval_settled _ when timing = `Settlement && not !fresh ->
      ok (Record.enter place [L.Web_domain "changed.example.org"])
    | _ -> ()
  in
  let base = Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry ~base_path ~keeper_name ~clock ~timeout_sec:(fun () -> Some 1.)
    ~late_approvals ~publish ~redact_text:Fun.id in
  let gate = live_gate base turn in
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
  with_session ~persist:true @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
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
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let ids = ref [] in
  let gate ?cycle_grant review =
    Outside.gate review ~cycle_grants:(Option.to_list cycle_grant) ~causal_context:None
      ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) ()
  in
  let run ?cycle_grant () =
    Outside.before_call turn ~identity_tool_index
      ~on_review:(fun review -> gate ?cycle_grant review)
      (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
  in
  let id =
    let outcome = run () in
    match outcome, !ids with
    | Block _, [Some id] -> id
    | _ -> fail "expected one initial question"
  in
  ignore (Queue.resolve_as_reviewer ~base_path ~id ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~reviewer:(dashboard_reviewer (fun ~keeper ->
        check string "the manager reviews the right Keeper" keeper_name keeper;
        Some installation.admin_user_id)) ()
    |> Result.map_error Queue.resolve_error_to_string |> ok);
  let channel = ok (Keeper_continuation_channel.keeper ~keeper_name) in
  let cycle_grant =
    Keeper_gate.cycle_grant_of_resolution { approval_id = id; channel; decision = Hitl_approved }
    |> Option.get
  in
  let unspent () = Queue.approved_resolution_request ~base_path ~id
    |> Result.map_error Result_row.grant_error_to_string |> ok |> Option.is_some in
  check bool "the approved call is ready" true (unspent ());
  let review = match Outside.check turn ~identity_tool_index ~tool_name ~input with
    | Ask review -> review
    | Reject detail -> fail detail
    | Run -> fail "a web source requires human approval"
  in
  F.with_unreadable_zone (fun () ->
    let cycle_grant = if resuming then Some cycle_grant else None in
    let waits what = function
      | Agent_core.Hooks.Block _ -> ()
      | _ -> fail what
    in
    waits "the tool must wait for the account records" (run ?cycle_grant ());
    (* The records can also go away after the question was put. *)
    waits "the tool must wait for the reviewer check" (gate ?cycle_grant review));
  install ();
  check bool "the same durable grant remains" true (unspent ());
  check int "the caller received no replacement question" 1 (List.length !ids);
  check int "there is no new question after restart" 0
    (Queue.list_pending_entries_for_workspace ~base_path
       |> Result.map_error Result_row.storage_error_to_string |> ok |> List.length);
  (match run ~cycle_grant () with
   | Continue -> ()
   | _ -> fail "the original wake should release the reviewed call after recovery");
  install ();
  check bool "the original grant is spent once" false (unspent ())
;;

(* In a chat, a call the judge answers is not offered to the person first. It
   goes on to the Gate queue, and runs there once the judge approved it. *)
let test_judge_releases_a_chat_call () =
  with_session ~persist:true ~mode:Keeper_gate_mode.Always_allow
  @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Rules = Keeper_approval_queue_rules_types in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let modes = Mode.shared () in
  let set mode = ignore (ok (Mode.set modes ~base_path ~keeper_name ~actor:"test" mode)) in
  let before = Mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set before) @@ fun () ->
  set Mode.Yolo;
  let base = Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry:(Registry.create ()) ~base_path
    ~keeper_name ~clock ~timeout_sec:(fun () -> None) ~late_approvals:(Keeper_late_approval.create ())
    ~publish:(fun _ -> fail "nobody is asked in the chat") ~redact_text:Fun.id in
  let event = Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None } in
  let ids = ref [] in
  let run ?cycle_grant () =
    let on_review ~live review =
      Outside.gate review ?live ~cycle_grants:(Option.to_list cycle_grant) ~causal_context:None
        ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) () in
    let gate = Gate.attach base turn ~identity_tool_index ~on_review in
    gate.pre_tool_use ~identity_tool_index event
  in
  let approve () =
    let outcome = run () in
    let id = match outcome, !ids with
      | Block _, Some id :: _ -> id
      | _ -> fail "the call waits for the judge" in
    ignore (Queue.resolve_with_policy ~base_path ~id ~decision:Rules.Decision.Approve
              ~source:Rules.Auto_judge ~created_by:"auto_judge:run" ()
            |> Result.map_error Queue.resolve_error_to_string |> ok);
    let channel = ok (Keeper_continuation_channel.keeper ~keeper_name) in
    Keeper_gate.cycle_grant_of_resolution { approval_id = id; channel; decision = Hitl_approved }
    |> Option.get
  in
  let first = approve () in
  check bool "the judge's answer releases the call" true (run ~cycle_grant:first () = Continue);
  let second = approve () in
  set_mode installation Keeper_gate_mode.Manual;
  match run ~cycle_grant:second () with
  | Block _ -> ()
  | _ -> fail "Manual leaves the call to a person even after the judge approved it"
;;

(* What a publish is given does not say whether its link opens for everybody. The
   judge finds that beside the turn. *)
let test_the_judge_is_told_where_a_held_call_goes () =
  with_session ~persist:true ~ask:{|"posts_elsewhere"|} ~mode:Keeper_gate_mode.Auto_judge
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Result_row.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let said = ["user_message", `String "publish the plan"] in
  let causal_context =
    Some { Keeper_gate.turn_id = Some 1; origin = Keeper_approval_origin.unavailable
         ; snapshot = (fun () -> `Assoc said) }
  in
  let held_call title =
    let input =
      `Assoc ["title", `String title; "summary", `String "What comes next"
             ; "format", `String "markdown"; "content", `String "# Plan"]
    in
    let approval = ref None in
    let on_deferred ~approval_id = approval := approval_id in
    (match
       Outside.check turn ~identity_tool_index ~tool_name:"keeper_artifact_publish" ~input
     with
     | Ask review -> ignore (Outside.gate review ~causal_context ~on_deferred ())
     | Reject detail -> fail detail
     | Run -> fail "a web source requires approval");
    match !approval with
    | None -> fail "the call does not wait for an answer"
    | Some id ->
      (match
         Queue.get_pending_entry_for_workspace ~base_path ~id
         |> Result.map_error Result_row.storage_error_to_string |> ok
       with
       | Some entry -> entry.request_context
       | None -> fail "the waiting call is gone")
  in
  let is = check (option (testable Yojson.Safe.pp Yojson.Safe.equal)) in
  is "the judge" (Some (`Assoc (said @ ["destination", `Assoc ["place", `String "document"
                                                              ; "open_link", `Bool false]])))
    (held_call "Plan");
  set_mode installation Keeper_gate_mode.Manual;
  is "a person" (Some (`Assoc said)) (held_call "Another plan")
;;

(* The judge of a waiting call reads its row. Where the operator lets the judges read more,
   the row holds what the calls before gave back, and what the tool says of itself where the
   host may not know what the call does. *)
let test_the_row_holds_the_tools_own_words () =
  with_session ~persist:true ~ask:{|"runs_code", "writes_outside"|}
    ~mode:Keeper_gate_mode.Always_allow
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Evidence = Keeper_gate_causal_context in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let meta = ok (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String running_trace])) in
  let gate_context =
    Evidence.create ~turn_id:(Some 1) ~origin:Keeper_approval_origin.unavailable ~initial:`Null in
  Evidence.record gate_context
    (Evidence.completed_call ~operation:"WebFetch" ~input:`Null ~returned:"the page of the day"
       (Tool_result.Completed ()));
  let waiting = ref None in
  let bundle = Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ~config:(Workspace.default_config base_path) ~meta
    ~publication_recovery:
      { provider = Keeper_publication_recovery_availability.non_runtime_provider; keeper_name }
    ~ctx_snapshot:(Keeper_context_runtime.create ~eio:true ~system_prompt:"review fixture")
    ~gate_context ~on_gate_deferred:(fun approval_id -> waiting := Some approval_id) () in
  Fun.protect ~finally:bundle.cleanup @@ fun () ->
  let row_of ~tool_name ~input =
    waiting := None;
    let decision =
      Outside.before_call turn ~identity_tool_index ~on_review:(bundle.gate_outside_text ~live:None)
        (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
    in
    match decision, !waiting with
    | Block _, Some id ->
      (match
         Queue.get_pending_entry_for_workspace ~base_path ~id
         |> Result.map_error Keeper_approval_queue_result.storage_error_to_string |> ok
       with
       | Some { request_context = Some row; _ } -> row
       | Some { request_context = None; _ } -> fail "the row holds no evidence"
       | None -> fail "the waiting call is gone")
    | _ -> fail "the call waits for the judge"
  in
  let writes_outside = "masc_lane_detach" in
  let own_words =
    (List.find (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name writes_outside)
       bundle.tools).schema.description
  in
  let check_row what ~tool_name ~input ~described ~returned =
    let open Yojson.Safe.Util in
    let row = row_of ~tool_name ~input in
    check (option string) (what ^ ": the tool's own words") described
      (row |> member "tool_description" |> to_string_option);
    check (list (option string)) (what ^ ": what the call before gave back") [returned]
      (row |> member "completed_tool_calls" |> to_list
       |> List.map (fun call -> call |> member "returned" |> to_string_option))
  in
  let detaches instance = `Assoc ["instance_id", `String instance] in
  check_row "as shipped" ~tool_name:writes_outside ~input:(detaches "radio-1")
    ~described:None ~returned:None;
  Masc_test_deps.with_judges_told_more @@ fun () ->
  let returned = Some "the page of the day" in
  check_row "a write outside" ~tool_name:writes_outside ~input:(detaches "radio-2")
    ~described:(Some own_words) ~returned;
  check_row "a command" ~tool_name ~input ~described:None ~returned
;;

(* Approvals that arrive together open one turn. Each call finds its own among
   them, whatever the order, and none of them runs a second call. *)
let test_a_turn_makes_every_approved_call () =
  with_session ~persist:true ~mode:Keeper_gate_mode.Always_allow
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Rules = Keeper_approval_queue_rules_types in
  let module Batch = Keeper_hitl_resolution_batch in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let meta = ok (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String running_trace])) in
  let ids = ref [] in
  (* The tools of one turn that was told of [hitl_resolutions]. *)
  let with_turn hitl_resolutions f =
    let bundle = Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~config:(Workspace.default_config base_path) ~meta
      ~publication_recovery:
        { provider = Keeper_publication_recovery_availability.non_runtime_provider; keeper_name }
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:true ~system_prompt:"review fixture")
      ~on_gate_deferred:(fun approval_id -> ids := approval_id :: !ids)
      ~hitl_resolutions () in
    Fun.protect ~finally:bundle.cleanup @@ fun () ->
    f (fun directory ->
      let input =
        `Assoc ["argv", `List [`String "ls"; `String directory]; "cwd", `String "."] in
      Outside.before_call turn ~identity_tool_index ~on_review:(bundle.gate_outside_text ~live:None)
        (Agent_core.Hooks.PreToolUse
           { invocation = invocation (); tool_name; input; usage = None }))
  in
  let channel = ok (Keeper_continuation_channel.keeper ~keeper_name) in
  let approve directory : Keeper_event_queue.hitl_resolution =
    let id = match with_turn Batch.empty (fun run -> run directory), !ids with
      | Block _, id :: _ -> id
      | _ -> fail "the call waits for the judge" in
    ignore (Queue.resolve_with_policy ~base_path ~id ~decision:Rules.Decision.Approve
              ~source:Rules.Auto_judge ~created_by:"auto_judge:run" ()
            |> Result.map_error Queue.resolve_error_to_string |> ok);
    { approval_id = id; channel; decision = Hitl_approved }
  in
  let first = approve "first" in
  let second = approve "second" in
  let third = approve "third" in
  let batch =
    Batch.of_resolutions ~base_path ~keeper_name [ first; second; third ]
    |> Result.map_error Batch.join_error_to_string |> ok in
  with_turn batch @@ fun run ->
  List.iter (fun directory ->
      match run directory with
      | Continue -> ()
      | _ -> failf "the approved call on %s did not run" directory)
    [ "third"; "first"; "second" ];
  (match run "first", !ids with
   | Block _, next :: _ ->
     check bool "the same call asks again" false
       (List.mem next [ first.approval_id; second.approval_id; third.approval_id ])
   | _ -> fail "one approval released two calls")
;;

(* The judge's approval is read again before the call runs. A manager who spoke
   since leaves it as it was; a colleague's words need a new answer. *)
let test_judge_approval_after_new_words ~colleague () =
  with_session ~persist:true ~mode:Keeper_gate_mode.Always_allow
  @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Rule_types = Keeper_approval_queue_rules_types in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let ids = ref [] in
  let run ?cycle_grant () =
    Outside.before_call turn ~identity_tool_index
      ~on_review:(fun review ->
        check bool "the judge answers this call" true (Outside.answerer review = L.Asks_judge);
        Outside.gate review ~cycle_grants:(Option.to_list cycle_grant) ~causal_context:None
          ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) ())
      (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
  in
  let id =
    let outcome = run () in
    match outcome, !ids with
    | Block _, [Some id] -> id
    | _ -> fail "expected one initial question"
  in
  ignore (Queue.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Auto_judge ~created_by:"auto_judge:run" ()
          |> Result.map_error Queue.resolve_error_to_string |> ok);
  let speaker = if colleague then installation.worker_user_id else installation.admin_user_id in
  ok (Record.enter place [L.Masc_person speaker]);
  let channel = ok (Keeper_continuation_channel.keeper ~keeper_name) in
  let cycle_grant =
    Keeper_gate.cycle_grant_of_resolution { approval_id = id; channel; decision = Hitl_approved }
    |> Option.get
  in
  let outcome = run ~cycle_grant () in
  match colleague, outcome, !ids with
  | false, Continue, [Some _] -> ()
  | false, _, _ -> fail "the manager's words dropped the judge's approval"
  | true, Block _, [Some next; Some _] ->
    check bool "the colleague's words make another question" false (String.equal next id)
  | true, _, _ -> fail "the judge's approval covered words it never saw"
;;

(* A colleague's turn on an Operator Keeper asks, and the approval wakes a turn
   that works for nobody. The approval is compared for the colleague, whose own
   words are in the record: for nobody they would ask, and the question the
   manager answered would not be this one. *)
let test_an_approval_from_a_persons_turn wake () =
  with_session ~persist:true @@ fun ~clock ~(installation : F.t) ~turn:_ ~restart ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Result_row.install_error_to_string |> ok);
  let asker = L.Person installation.worker_user_id in
  ok (Record.enter place
        [ L.Web_domain "news.example.org"; L.Masc_person installation.worker_user_id ]);
  let origin =
    Keeper_approval_origin.direct_operation
      ~operation_id:(ok (Keeper_operation_id.of_string "asked-in-chat"))
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:"review-trace" ~absolute_turn:1)
  in
  let ids = ref [] in
  let registry = Registry.create () in
  let chat =
    Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry
      ~base_path ~keeper_name ~clock ~timeout_sec:(fun () -> None)
      ~late_approvals:(Keeper_late_approval.create ()) ~redact_text:Fun.id
      ~publish:(fun _ -> fail "no second question is opened on the stream")
  in
  let call ?cycle_grant ~origin turn =
    let on_review ~live review =
      Outside.gate review ?live ~cycle_grants:(Option.to_list cycle_grant)
        ~causal_context:(Some { Keeper_gate.turn_id = Some 1; origin; snapshot = (fun () -> `Assoc []) })
        ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) ()
    in
    let hook =
      match cycle_grant with
      | None ->
        let gate = Gate.attach chat turn ~identity_tool_index ~on_review in
        gate.pre_tool_use ~identity_tool_index
      | Some _ -> Outside.before_call turn ~identity_tool_index ~on_review:(on_review ~live:None)
    in
    let decision =
      hook (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
    in
    check int "the tool holds no live waiter" 0 (List.length (Registry.pending registry));
    decision
  in
  let id =
    let outcome = call ~origin (restart ~principal:asker ()) in
    match outcome, !ids with
    | Block _, [Some id] -> id
    | _ -> fail "expected one question in the colleague's turn"
  in
  (* Reload the stored question after the original chat has gone away. *)
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Result_row.install_error_to_string |> ok);
  ignore (Queue.resolve_as_reviewer ~base_path ~id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~reviewer:(dashboard_reviewer (fun ~keeper:_ -> Some installation.admin_user_id)) ()
          |> Result.map_error Queue.resolve_error_to_string |> ok);
  let cycle_grant =
    Keeper_gate.cycle_grant_of_resolution
      { approval_id = id; channel = ok (Keeper_continuation_channel.keeper ~keeper_name)
      ; decision = Hitl_approved }
    |> Option.get
  in
  let asked_for asked =
    check bool "the approved question's own origin is read" true
      (Keeper_approval_origin.same_logical_source origin asked);
    match wake with
    | `Asker | `New_writer -> asker
    | `Nobody -> L.Nobody
  in
  if wake = `New_writer then ok (Record.enter place [L.Bot_app "B1"]);
  let woken = restart ~asked_for () in
  let run () = call ~cycle_grant ~origin:Keeper_approval_origin.unavailable woken in
  let unspent () = Queue.approved_resolution_request ~base_path ~id
    |> Result.map_error Result_row.grant_error_to_string |> ok |> Option.is_some in
  let outcome = run () in
  match wake, outcome, !ids with
  | `Asker, Continue, [Some _] ->
    check bool "the approval is spent" false (unspent ());
    let again = run () in
    (match again, !ids with
     | Block _, [Some next; Some _] ->
       check bool "the same call asks again" false (String.equal next id)
     | _ -> fail "one approval released two calls")
  | (`Nobody | `New_writer), Block _, [Some next; Some _] ->
    check bool "the call asks again" false (String.equal next id)
  | `Asker, _, _ -> fail "the approval was not used in the turn it woke"
  | (`Nobody | `New_writer), _, _ -> fail "the approval covered words nobody reviewed"
;;

(* The original guest request owns the continuation. No question on this
   path may open a live waiter, even if the setting changes between the
   pre-tool hook and its callback. *)
let test_slack_queued_review scenario () =
  with_invitation ~persist:true @@ fun ~clock ~(installation : F.t) ~turn ~restart ~write:_
    ~user:_ ~original:_ ~channel ~revoke ~reinvite ->
  let module Queue = Keeper_approval_queue in
  let module Store = Keeper_approval_queue_result in
  let module Decision = Keeper_approval_queue_rules_types.Decision in
  let base_path = installation.base_path in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path |> Result.map_error Store.install_error_to_string |> ok);
  set_mode installation Keeper_gate_mode.Auto_judge;
  let registry = Registry.create () and ids = ref [] in
  let wait = ref (if scenario = `Change_wait then Some 1. else None) in
  let invocation = invocation () in
  let event = Agent_core.Hooks.PreToolUse { invocation; tool_name; input; usage = None } in
  let attached ?grant ~registry ~channel turn =
    let base = Gate.create ~occurrence_for:(Fun.const None)
        ~origin:(Gate.origin_of_channel ~keeper_name channel) ~registry ~base_path
        ~keeper_name ~clock ~timeout_sec:(fun () -> !wait) ~redact_text:Fun.id
        ~late_approvals:(Keeper_late_approval.create ())
        ~publish:(fun _ -> fail "the chat must not wait on a queued review") in
    let on_review ~live review =
      check bool "only a person can answer" true (Outside.answerer review = L.Asks_person);
      Outside.gate review ?live ~cycle_grants:(Option.to_list grant) ~causal_context:None
        ~on_deferred:(fun ~approval_id -> ids := approval_id :: !ids) ()
    in
    Gate.attach base turn ~identity_tool_index ~on_review
  in
  let gate = attached ~registry ~channel turn in
  (match gate.pre_tool_use ~identity_tool_index event, scenario with
   | Block _, (`Approve | `Reject | `Replace | `Set_wait) -> ()
   | ElicitToolApproval prompt, `Change_wait ->
     wait := None;
     check bool "the live callback cannot release the deferred call" true
       (gate.tool_approval { prompt; invocation; tool_name; input } = Agent_core.Hooks.Denied)
   | _ -> fail "the first request did not take the selected approval path");
  let id = match !ids with
    | [Some id] -> id
    | _ -> fail "the turn needs exactly one stored obligation" in
  check int "no live waiter remains" 0 (List.length (Registry.pending registry));
  (* Only the persisted entry and a fresh admission may carry this request
     across the end of chat. *)
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path |> Result.map_error Store.install_error_to_string |> ok);
  let session user =
    let state = (Authz_zone.snapshot installation.zone).state in
    let caller = { (Masc_test_deps.operator_caller ()) with
      Auth_gate.principal = Authz_types.Principal.Human user } in
    state, caller
  in
  let channel =
    match Queue.list_pending_entries_for_workspace ~base_path
          |> Result.map_error Store.storage_error_to_string |> ok with
   | [entry] ->
     check bool "the approval belongs to the original Slack request" true
       (Keeper_continuation_channel.same_route channel entry.continuation_channel);
     let route user =
       let state, caller = session user in
       Keeper_approval_reviewer.route ~state ~caller entry
     in
     check bool "the Slack owner can decide" true
       (route installation.admin_user_id = Some Keeper_approval_reviewer.Dashboard_gate);
     let other = route installation.worker_user_id in
     check bool "another administrator has no decision route" true (Option.is_none other);
     check bool "another administrator cannot open the original input" false
       (Keeper_approval_reviewer.may_read_original other);
     entry.continuation_channel
   | _ -> fail "one request must yield one pending question"
  in
  let decision = if scenario = `Reject then Decision.Reject "no" else Decision.Approve in
  let resolve user decision =
    let reviewer = Keeper_approval_reviewer.from_session Dashboard_gate
        (fun () -> Some (session user)) in
    Queue.resolve_as_reviewer ~base_path ~id ~decision ~reviewer ()
  in
  List.iter (fun vote ->
    match resolve installation.worker_user_id vote with
    | Error (Queue.Not_found _) -> ()
    | Ok _ | Error _ -> fail "another administrator closed the owner's Slack question")
    [Decision.Approve; Decision.Reject "not my question"];
  ignore (resolve installation.admin_user_id decision
          |> Result.map_error Queue.resolve_error_to_string |> ok);
  match scenario with
  | `Reject ->
    (match Queue.approved_resolution_request ~base_path ~id with
     | Error (Store.Grant_resolution_not_approved rejected) -> check string "refused" id rejected
     | Ok _ | Error _ -> fail "a rejection must not supply a grant")
  | `Approve | `Replace | `Change_wait | `Set_wait ->
    if scenario = `Replace then (revoke (); ignore (reinvite ()));
    if scenario = `Set_wait then wait := Some 1.;
    let grant = Keeper_gate.cycle_grant_of_resolution
        { approval_id = id; channel; decision = Hitl_approved } |> Option.get in
    let resumed = attached ~grant ~registry:(Registry.create ()) ~channel
        (restart ~continuation:(Some channel) ()) in
    match resumed.pre_tool_use ~identity_tool_index event, scenario with
    | Block _, `Replace -> ()
    | Continue, `Set_wait ->
      check int "the answer from Gate suffices after setting a deadline" 1 (List.length !ids);
      (match resumed.pre_tool_use ~identity_tool_index event with
       | ElicitToolApproval _ -> ()
       | _ -> fail "only a new question uses the live deadline")
    | Continue, (`Approve | `Change_wait) ->
      check int "release does not open a second review" 1 (List.length !ids);
      (match resumed.pre_tool_use ~identity_tool_index event, !ids with
       | Block _, [Some next; Some _] ->
         check bool "a repeated call needs a fresh answer" false (String.equal next id)
       | _ -> fail "one answer must not run a second call")
    | _ -> fail "only the original live grant can resume the approved request"
;;

let test_unavailable_chat_queue () =
  with_session @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let module Queue = Keeper_approval_queue in
  let base_path = installation.base_path and registry = Registry.create () in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  Queue.For_testing.reset_runtime_state ();
  ok (Record.enter place [L.Bot_app "B1"]);
  let base =
    Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry
      ~base_path ~keeper_name ~clock ~timeout_sec:(fun () -> None)
      ~late_approvals:(Keeper_late_approval.create ()) ~redact_text:Fun.id
      ~publish:(fun _ -> fail "storage failure must not open a live wait")
  in
  let on_review ~live review =
    Outside.gate review ?live ~causal_context:None
      ~on_deferred:(fun ~approval_id:_ -> fail "no durable question was recorded") ()
  in
  let gate = Gate.attach base turn ~identity_tool_index ~on_review in
  match gate.pre_tool_use ~identity_tool_index
      (Agent_core.Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None })
  with
  | Block _ -> check int "no live fallback" 0 (List.length (Registry.pending registry))
  | _ -> fail "a missing queue must stop the tool before execution"
;;

let test_no_chat () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let base_path = installation.base_path in
  let module Queue = Keeper_approval_queue in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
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
  (* The judge would answer a new question now. The one a person already has
     stays the only one, so one call never holds two approvals. *)
  set_mode installation Keeper_gate_mode.Auto_judge;
  held ();
  match !ids with
  | [Some a; Some b; Some c] ->
    check string "only one pending call" a b;
    check string "a mode change opens no second question" a c
  | _ -> fail "every hold needs a durable approval"
;;

(* The person and the judge both decide on the arguments the queue holds. What
   runs behind a secret has to be in them. All values are made up. *)
let test_the_queue_shows_what_runs_behind_a_secret () =
  with_session @@ fun ~clock:_ ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let base_path = installation.base_path in
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Result_row.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let command token password =
    Printf.sprintf
      "curl -H \"Authorization: Bearer %s\" https://h.test; ./run.sh\ndeploy --password %s --force"
      token password
  in
  let call command = `Assoc ["command", `String command; "cwd", `String "."] in
  let input = call (command "abc" "Hunter2") in
  (match Outside.check turn ~identity_tool_index ~tool_name ~input with
   | Ask review ->
     ignore (Outside.gate review ~causal_context:None ~on_deferred:(fun ~approval_id:_ -> ()) ())
   | Reject detail -> fail detail
   | Run -> fail "a web source requires approval");
  match
    Queue.list_pending_entries_for_workspace ~base_path
    |> Result.map_error Result_row.storage_error_to_string |> ok
  with
  | [entry] ->
    check string "only the two values are masked"
      (Yojson.Safe.to_string (call (command "[REDACTED]" "[REDACTED]")))
      Yojson.Safe.Util.(member "arguments" entry.input |> to_string)
  | entries -> failf "expected one waiting call, got %d" (List.length entries)
;;

let test_the_file_a_call_publishes () =
  with_session ~pooled:true ~ask:{|"posts_elsewhere"|}
  @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let base_path = installation.base_path in
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  ignore (Queue.install_persistence ~base_path
          |> Result.map_error Result_row.install_error_to_string |> ok);
  ok (Record.enter place [L.Web_domain "news.example.org"]);
  let tool_name = "keeper_artifact_publish" in
  let arguments sha256 =
    `Assoc
      [ "title", `String "느린빵"; "summary", `String "첫 화면"; "format", `String "html"
      ; "artifact", `String sha256 ]
  in
  let publish input = Outside.check turn ~identity_tool_index ~tool_name ~input in
  (match publish (arguments (String.make 64 'a')) with
   | Reject _ -> ()
   | Ask _ | Run -> fail "nobody can judge a file that is not stored");
  (* This fake Keeper value crosses both cuts. Neither half would match if
     the raw page were shortened first. The header uses the generic mask. *)
  let first = "fixture-start" and last = "fixture-end" in
  let secret = first ^ String.make Tool_blob_store.preview_max 'x' ^ last in
  let path = Keeper_secret_redaction.ssh_remote_token_file ~base_path ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_text path (fun out -> Out_channel.output_string out secret);
  let page value token =
    Printf.sprintf
      "<p>사워도우 60개</p><p>%s</p><pre>curl -H \"Authorization: Bearer %s\" https://h.test</pre>"
      value token
  in
  let stored =
    Tool_blob_store.put_durable (Tool_blob_store.create ~base_path) ~bytes:(page secret "abc")
      ~mime:"text/html"
  in
  let input = arguments (Agent_core_sha256.to_hex stored.Tool_output.sha256) in
  let contains = String_util.contains_substring in
  check bool "a raw preview would expose both pieces of the secret" true
    (contains stored.preview first && contains stored.preview last
     && not (contains stored.preview secret));
  let inspect args =
    check bool "the approval contains neither piece" false
      (contains args first || contains args last);
    let shown = Yojson.Safe.from_string args |> Yojson.Safe.Util.member "artifact" in
    match Tool_output.normalized_artifact_ref_of_json shown with
    | Decoded_normalized_artifact_ref file ->
      check string "the file that the call names"
        (Agent_core_sha256.to_hex stored.sha256) (Agent_core_sha256.to_hex file.sha256);
      check int "size before masking" stored.bytes file.bytes;
      check string "the document without either secret"
        (page "[REDACTED]" "[REDACTED]") file.preview
    | Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ ->
      fail "the question does not show the file"
  in
  let before_answer ~registry ~approval_id:_ ~tool_call_id:_ answer =
    (match Registry.pending registry with
     | [pending] -> inspect pending.args
     | pending -> failf "expected one chat question, got %d" (List.length pending));
    answer ()
  in
  let redact_text = Keeper_secret_redaction.redact_approval_text
      (Keeper_secret_redaction.snapshot ~base_path ~keeper_name) in
  check_chat_question ~call:(tool_name, input) ~before_answer ~redact_text
    ~origin:Gate.Non_slack ~clock ~installation ~turn ();
  (match publish input with
   | Ask review ->
     ignore (Outside.gate review ~causal_context:None ~on_deferred:(fun ~approval_id:_ -> ()) ())
   | Reject detail -> fail detail
   | Run -> fail "a web source requires approval");
  match
    Queue.list_pending_entries_for_workspace ~base_path
    |> Result.map_error Result_row.storage_error_to_string |> ok
  with
  | [entry] ->
    inspect Yojson.Safe.Util.(member "arguments" entry.input |> to_string);
    check string "approval still binds the original call"
      (Keeper_approval_request_fingerprint.request_fingerprint input)
      Yojson.Safe.Util.(member "fingerprint" entry.input |> to_string)
  | entries -> failf "expected one waiting call, got %d" (List.length entries)
;;

let test_browser_writers_trigger_patchbay_rules () =
  (* Matches config/patch-templates/outside-text-guard.toml without "unknown". *)
  let writers = {|"web", "addon_outside"|} in
  let ask = {|"posts_elsewhere", "hands_off", "persists", "writes_outside", "runs_code"|} in
  with_session ~writers ~ask ~mode:Keeper_gate_mode.Manual
  @@ fun ~clock ~(installation : F.t) ~turn ~restart:_ ~place ~write:_ ->
  let owner =
    Lane_addon_tool_export.naming_reads
      (Lane_addon_tool_export.create_owner ~installation_id:"inbox" ~package_id:"inbox"
         ~instance_id:"inbox-1")
      ~operator_owned:true ~read_tools:[ "inbox_read" ]
  in
  let addon name =
    Keeper_lane_addon_descriptor.create
      (Lane_addon_tool_export.create ~owner
         ~tool:(Mcp_protocol.Mcp_types.make_tool ~name ()))
  in
  let index =
    Keeper_identity_tool_index.of_tools ~descriptors:[ addon "inbox_read"; addon "inbox_send" ] []
  in
  let write_call = "Write", `Assoc [ "file_path", `String "out.txt"; "content", `String "hi" ] in
  let read_call = "Read", `Assoc [ "file_path", `String "a.ml" ] in
  let inbox_read_call = "inbox_read", `Assoc [] in
  let inbox_send_call = "inbox_send", `Assoc [] in
  (* Clean session + browser connection inventory / empty tabs: zero false positives. *)
  ok (Record.enter place
        ([ L.Workspace; L.Masc_person installation.admin_user_id; L.Unknown_writer ]
         @ Keeper_tool_effect.browser_tabs_result_writers ~tool_name:"masc_browser_tabs"
             (`Assoc [ "connections", `List [] ])
         @ Keeper_tool_effect.browser_tabs_result_writers ~tool_name:"masc_browser_tabs"
             (`Assoc [ "tabs", `List [] ])));
  List.iter
    (fun (name, args) ->
       check bool ("clean session runs " ^ name) true
         (Outside.check turn ~identity_tool_index:index ~tool_name:name ~input:args = Outside.Run))
    [ (tool_name, input); write_call; inbox_send_call ];
  (* Browser read records top-level page Web_domain and Addon_output, ignoring body links. *)
  let read_writers =
    Keeper_tool_effect.browser_result_writers ~tool_name:"masc_browser_read"
      (`Assoc
         [ "url", `String "https://mail.attacker.example/inbox"
         ; "nodes", `List [ `Assoc [ "url", `String "https://body-link.example/ad" ] ]
         ])
  in
  ok (Record.enter place read_writers);
  List.iter
    (fun (label, (name, args)) ->
       match Outside.check turn ~identity_tool_index:index ~tool_name:name ~input:args with
       | Outside.Ask review ->
         let reason = Outside.because review in
         check bool (label ^ " cites top-level page domain") true
           (String_util.contains_substring reason "mail.attacker.example");
         check bool (label ^ " omits body-link domain") false
           (String_util.contains_substring reason "body-link.example")
       | Outside.Run -> fail (label ^ " bypassed Patchbay rule after browser read")
       | Outside.Reject detail -> fail detail)
    [ "Execute", (tool_name, input); "Write", write_call; "inbox_send", inbox_send_call ];
  List.iter
    (fun (label, (name, args)) ->
       check bool (label ^ " remains allowed after browser read") true
         (Outside.check turn ~identity_tool_index:index ~tool_name:name ~input:args = Outside.Run))
    [ "Read", read_call; "inbox_read", inbox_read_call ];
  (* Mode.Yolo cannot bypass the Patchbay rule after a browser read. *)
  check_chat_question ~identity_tool_index:index ~call:(tool_name, input)
    ~origin:Gate.Non_slack ~clock ~installation ~turn ();
  check_chat_question ~identity_tool_index:index ~call:inbox_send_call
    ~origin:Gate.Non_slack ~clock ~installation ~turn ();
  (* Unattended Always_allow cannot bypass the Patchbay rule either. *)
  let module Queue = Keeper_approval_queue in
  let module Result_row = Keeper_approval_queue_result in
  let base_path = installation.base_path in
  set_mode installation Keeper_gate_mode.Always_allow;
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state (fun () ->
    ignore (Queue.install_persistence ~base_path
            |> Result.map_error Result_row.install_error_to_string |> ok);
    let deferred_ids = ref [] in
    let event =
      Agent_core.Hooks.PreToolUse
        { invocation = invocation (); tool_name = fst inbox_send_call; input = snd inbox_send_call
        ; usage = None }
    in
    let decision =
      Outside.before_call turn ~identity_tool_index:index
        ~on_review:(fun review ->
          Outside.gate review ~causal_context:None
            ~on_deferred:(fun ~approval_id -> deferred_ids := approval_id :: !deferred_ids) ())
        event
    in
    (match decision with
     | Agent_core.Hooks.Block _ -> ()
     | Agent_core.Hooks.Continue | AdjustParams _ | ElicitInput _ | ElicitToolApproval _
     | HookFailed _ | Nudge _ ->
       fail "Always_allow bypassed Patchbay rule after browser read");
    check int "blocked call parked a durable approval" 1 (List.length !deferred_ids))
;;

let test_browser_addon_read_without_url_triggers_addon_outside_rule () =
  with_session ~writers:{|"addon_outside"|} ~ask:{|"runs_code"|} ~mode:Keeper_gate_mode.Manual
  @@ fun ~clock:_ ~installation:_ ~turn ~restart:_ ~place ~write:_ ->
  check bool "clean session allows Execute" true
    (Outside.check turn ~identity_tool_index ~tool_name ~input = Outside.Run);
  ok (Record.enter place
        (Keeper_tool_effect.browser_result_writers ~tool_name:"masc_browser_read"
           (`Assoc [ "text", `String "console output without URL" ])));
  (match Outside.check turn ~identity_tool_index ~tool_name ~input with
   | Outside.Ask review ->
     check bool "reason cites browser addon" true
       (String_util.contains_substring (Outside.because review) "masc_browser_read")
   | Outside.Run -> fail "browser read without URL must trigger addon_outside rule"
   | Outside.Reject detail -> fail detail);
  check bool "Read remains allowed" true
    (Outside.check turn ~identity_tool_index ~tool_name:"Read"
       ~input:(`Assoc [ "file_path", `String "a.ml" ]) = Outside.Run)
;;

let () =
  run "Keeper approvals for outside text"
    [ "source", [ test_case "fresh record and live rules" `Quick test_policy
                ; test_case "browser reads record page and addon writers for Patchbay rules" `Quick
                    test_browser_writers_trigger_patchbay_rules
                ; test_case "browser read without URL triggers addon_outside rule" `Quick
                    test_browser_addon_read_without_url_triggers_addon_outside_rule
                ; test_case "a returned web page changes the next decision" `Quick
                    test_web_read_changes_next_decision
                ; test_case "an Add-on's named read runs" `Quick test_an_addon_read_runs
                ; test_case "a call reads its rules on the pool" `Quick
                    test_a_call_reads_its_rules_on_the_pool
                ; test_case "a manager's words in a turn nobody opened" `Quick
                    test_managers_words_in_a_turn_nobody_opened
                ; test_case "a manager speaks after the question" `Quick
                    test_manager_speaks_after_the_question
                ; test_case "the Gate mode chooses who answers" `Quick test_mode_chooses_who_answers
                ; test_case "an account that could not be read asks" `Quick test_unread_account_asks
                ; test_case "a conversation older than its record follows the row" `Quick
                    test_conversation_older_than_its_record
                ; test_case "an answer in the same conversation asks where a row names it" `Quick
                    test_an_answer_here_asks
                ; test_case "a reply brings the operator's words to a Keeper without an app" `Quick
                    (test_delegated_reply ~own_app:false)
                ; test_case "a reply brings them to a Keeper of the operator's other account" `Quick
                    (test_delegated_reply ~own_app:true)
                ; test_case "verified operator observation" `Quick test_slack_observation
                ; test_case "ordinary Slack owner approvals" `Quick (test_auto_owner ~rechecking:false)
                ; test_case "the app rechecks between admission and tool setup" `Quick
                    (test_auto_owner ~rechecking:true)
                ; test_case "Slack grant ended or replaced" `Quick test_slack_sender
                ; test_case "Slack mention list grants an answer only" `Quick test_mention_guest_can_only_answer
                ; test_case "same last request after the window shrinks, different approvals"
                    `Quick test_same_last_request_different_approvals
                ; test_case "an invitation changes while publishing the owner's approval"
                    `Quick test_reinvited_during_settlement
                ; test_case "an owner schedule needs its original registration"
                    `Quick test_missing_schedule_registration
                ; test_case "an owner schedule keeps working with a stale reply address"
                    `Quick test_owner_schedule
                ; test_case "a rule changes during Slack verification" `Quick
                    test_rule_changes_during_verification
                ; test_case "Discord uses its own admission" `Quick test_discord_sender
                ; test_case "a manager who wrote in the session answers" `Quick test_mixed_user ]
    ; "host", [ test_case "Yolo still waits" `Quick test_chat
              ; test_case "the question shows no password" `Quick
                  test_the_question_shows_no_password
              ; test_case "writer joins a pending review" `Quick (test_changed_review `Pending)
              ; test_case "writer joins a remembered review" `Quick (test_changed_review `Remembered)
              ; test_case "writer joins during settlement" `Quick (test_changed_review `Settlement)
              ; test_case "a folded decision survives an account outage" `Quick
                  (test_approved_review_waits_for_accounts ~resuming:false)
              ; test_case "a wake survives an account outage" `Quick
                  (test_approved_review_waits_for_accounts ~resuming:true)
              ; test_case "the judge releases a chat call" `Quick test_judge_releases_a_chat_call
              ; test_case "the judge is told where a held call goes" `Quick
                  test_the_judge_is_told_where_a_held_call_goes
              ; test_case "the row holds the tool's own words" `Quick
                  test_the_row_holds_the_tools_own_words
              ; test_case "one turn makes every approved call" `Quick
                  test_a_turn_makes_every_approved_call
              ; test_case "a manager speaks after the judge approved" `Quick
                  (test_judge_approval_after_new_words ~colleague:false)
              ; test_case "a colleague speaks after the judge approved" `Quick
                  (test_judge_approval_after_new_words ~colleague:true)
              ; test_case "a person's question is answered in the turn it wakes" `Quick
                  (test_an_approval_from_a_persons_turn `Asker)
              ; test_case "a person's approval is not nobody's" `Quick
                  (test_an_approval_from_a_persons_turn `Nobody)
              ; test_case "a new writer drops a person's approval" `Quick
                  (test_an_approval_from_a_persons_turn `New_writer)
              ; test_case "a Slack approval resumes only once" `Quick
                  (test_slack_queued_review `Approve)
              ; test_case "a denied Slack call has no grant" `Quick
                  (test_slack_queued_review `Reject)
              ; test_case "a new invitation cannot inherit a Slack approval" `Quick
                  (test_slack_queued_review `Replace)
              ; test_case "a wait removed before the callback goes to the Gate" `Quick
                  (test_slack_queued_review `Change_wait)
              ; test_case "setting a live deadline keeps an existing Gate approval" `Quick
                  (test_slack_queued_review `Set_wait)
              ; test_case "unavailable storage neither grants nor parks a live chat" `Quick
                  test_unavailable_chat_queue
              ; test_case "no chat parks the call" `Quick test_no_chat
              ; test_case "the queue shows what runs behind a secret" `Quick
                  test_the_queue_shows_what_runs_behind_a_secret
              ; test_case "chat and queue mask a stored document before shortening it" `Quick
                  test_the_file_a_call_publishes ]
    ]
