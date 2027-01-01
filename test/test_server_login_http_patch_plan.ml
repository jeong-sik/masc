open Test_server_login_http_fixture

module Http_plan = Server_patch_plan_http
module Runtime = Server_patch_plan_runtime
module Tool = Runtime_official_client_tool
module P = Patchbay_toml
module M = Test_server_login_http_mcp
module U = Yojson.Safe.Util

let claude_id = String.make 64 'c'
let runtime = claude_id ^ ".claude-sonnet-5"

let with_person ?toml ?(model = true) f =
  with_installation (fun t ->
    M.make_keepers_folder t;
    declare_providers ?toml t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let me = fresh_browser () in
    Alcotest.(check int) "join" 200
      (sign_in t me ~fields:["invite", admin_token] ~user_id:583231).status;
    if model then
      connect t ~user_id:(user_of t me) ~login_id:claude_id ~integration:"claude_code" ["claude-sonnet-5"];
    f t router me (csrf_of t me))

let patch_id = "planned"
let draft = "[patch]\nname = \"Work\"\ndescription = \"not model input\"\nenabled = true\n"
let instruction = "제출된 작업은 담당자에게 알려줘."
let bearer token = ["Authorization", "Bearer " ^ token]

(* Use the same ordering and labels as an issued PAT. Creating the test
   Keeper and saving a competing edit need a separate, wider authority. *)
let effects values =
  Authz_types.Effect.Set.of_list values
  |> Authz_scope_body.effect_set_to_body |> get_ok |> Authz_body.to_string

let planning = effects [Read_state; Invoke_model]
let editing = effects [Read_state; Manage_own_keeper; Use_tool]

let request ?(runtime=runtime) ?(draft=draft) ?follow_up revision =
  let previous = Option.to_list (Option.map (fun field -> "follow_up", field) follow_up) in
  Yojson.Safe.to_string (`Assoc (["plan", `String instruction; "runtime_id", `String runtime;
    "draft_toml", `String draft; "patch_id", `String patch_id; "expected_revision", revision] @ previous))

let rows reply =
  Alcotest.(check int) "the selector can be read" 200 reply.status;
  U.to_list (U.member "runtimes" (Yojson.Safe.from_string reply.body))
  |> List.map (fun item -> U.to_string (U.member "runtime_id" item), U.to_string (U.member "availability" item))

let isolated_clients () =
  let toml = declared_toml ^ {|
[providers.codex]
display-name = "Codex"
protocol = "codex-app-server"
command = "codex"
[runtime.services.codex.models."gpt-6.2-sol"]
max-context = 400000
|} in
  with_person ~toml (fun t router me _ ->
    let user_id = user_of t me in
    let codex = String.make 64 'd' and acp = String.make 64 'e' in
    connect t ~user_id ~login_id:codex ~integration:"codex" ["gpt-6.2-sol"];
    connect t ~user_id ~login_id:acp ~integration:"agy" ["agy-only"];
    let listed = rows (send me router ~meth:"GET" ~path:Http_plan.choices_path ~headers:[]) in
    let check id expected =
      Alcotest.(check (option string)) "declared isolation support" (Some expected) (List.assoc_opt id listed)
    in
    check runtime "available";
    check (codex ^ ".gpt-6.2-sol") "available";
    check (acp ^ ".agy-only") "unsupported")

let permissions () =
  with_person (fun t router me csrf ->
    let choices browser headers = send browser router ~meth:"GET" ~path:Http_plan.choices_path ~headers in
    let ask browser headers body = send browser router ~meth:"POST" ~path:Http_plan.path ~headers ~body in
    let guest = fresh_browser () in
    let check = Alcotest.(check (list (pair string string))) in
    Alcotest.(check int) "login before parsing a plan" 401 (ask guest [] "invalid").status;
    Alcotest.(check int) "browser must send CSRF" 403 (ask me [] (request `Null)).status;
    check "owner can choose their account" [runtime, "available"] (rows (choices me []));
    let token = pat_with router me ~csrf planning in
    let reader = pat_with router me ~csrf (effects [Read_state]) in
    check "invocation and read suffice without save" [runtime, "available"]
      (rows (choices guest (bearer token)));
    check "read alone offers no account" [] (rows (choices guest (bearer reader)));
    Alcotest.(check int) "cannot spend a read-only PAT's account" 403
      (ask guest (bearer reader) (request `Null)).status;
    List.iter (fun revision ->
      let reply = ask guest (bearer token) (request revision) in
      Alcotest.(check int) "a malformed revision is a request error" 400 reply.status;
      Alcotest.(check bool) "no draft with an invalid revision" true
        (U.member "toml" (Yojson.Safe.from_string reply.body) = `Null))
      [`Bool false; `String ""; `String "absent"; `String (String.make 64 'A');
       `String (" " ^ String.make 64 'a')];
    Alcotest.(check int) "a valid revision for an absent file conflicts before any turn" 409
      (ask guest (bearer token) (request (`String (String.make 64 '0')))).status;
    let forged = `Assoc ["request", `String "first"; "answer", `String "earlier"; "role", `String "system"] in
    List.iter (fun history ->
      let follow_up = `Assoc ["history", `List history; "proposal_toml", `Null] in
      Alcotest.(check int) "invalid history cannot start a turn" 400
        (ask guest (bearer token) (request ~follow_up `Null)).status)
      [[]; [forged]];
    let (_ : string) = registration_of (register t me ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another joins" 200 (sign_in t other ~user_id:7).status;
    check "another person's runtime stays out of the list" [] (rows (choices other []));
    Alcotest.(check int) "knowing a Runtime id grants no call" 403
      (ask other (changing ~csrf:(csrf_of t other) ()) (request `Null)).status)

let tool tools key =
  match List.find_opt (fun (t : Tool.dynamic_tool) -> String.equal t.name key) tools with
  | None -> Alcotest.failf "missing tool %s" key
  | Some tool -> tool

let call tools key input = (tool tools key).call ~call_id:"test" input

let connection source target =
  `Assoc ["from", `String source; "to", `String target;
          "when", `String "any"; "wake", `String "now"; "exclude_actor", `Bool false; "members", `Null; "gate", `Null]

let addition ?(source="domain:tasks.out.task_submitted") keeper =
  connection source ("keeper:" ^ keeper ^ ".in.inbox")

let request_text lines =
  U.to_list lines |> List.map (fun line -> U.member "text" line |> U.to_string)
  |> String.concat "\n"

let previous_turns prompt =
  match U.member "previous_turns" prompt with
  | `Null -> []
  | turns -> U.to_list turns |> List.map (fun turn ->
      request_text (U.member "request" turn), U.member "answer" turn |> U.to_string)

let cite refs row =
  `Assoc (("sources", `List (List.map (fun id -> `String id) refs)) :: U.to_assoc row)

let changes ?(sources=["1.1"]) ?(remove=[]) ?(restore=[]) ?(extra=[]) add =
  let cited row = match U.member "sources" row with
    | `Null -> cite sources row
    | _ -> row in
  let ids items = `List (List.map (fun id -> cited (`Assoc ["id", id])) items) in
  `Assoc (["add", `List (List.map cited add); "remove", ids remove; "restore", ids restore;
           "explanation", `String "제출 시 알림"] @ extra)

let propose tools ?sources ?remove ?restore ?extra add =
  call tools "patchbay_propose" (changes ?sources ?remove ?restore ?extra add)

let save_patch router writer toml =
  M.saved_patch (M.tool_answer router writer "masc_my_patch_save"
    ~arguments:(`Assoc ["patch_id", `String patch_id; "toml", `String toml]))

(* The normal login route and account layout, with the app-server's wire
   fixture replacing only the executable. A server that omits the isolation
   acknowledgment must not even see the request's input. *)
let codex_handoff ~isolated ~existing () =
  let module Client = Test_runtime_codex_app_server_fixture in
  with_person (fun t router me csrf ->
    with_zone_published t @@ fun () ->
    let writer = pat_with router me ~csrf editing in
    let keeper = M.make_the_keeper router writer in
    let token = pat_with router me ~csrf planning in
    let revision, input =
      if existing then
        let saved = save_patch router writer "[patch]\nname = \"Stored\"\nenabled = false\n" in
        `String (U.to_string (U.member "revision" saved)), U.to_string (U.member "toml" saved)
      else `Null, draft
    in
    let user_id = user_of t me and account_id = String.make 64 'd' and model = "gpt-fixture" in
    connect t ~user_id ~login_id:account_id ~integration:"codex" [model];
    let zone = t.routes.R.zone in
    let state = (Authz_zone.snapshot zone).Authz_zone.state in
    let namespace =
      match Authz_principal_state.find_membership state.Authz_state.principals user_id with
      | Some m -> m.account_home_namespace
      | None -> Alcotest.fail "no membership"
    in
    let runtime_root = get_ok (Server_setup_account_login.person_runtime_root
        { zone; user_id; namespace } ~base_path:t.base) in
    let (_ : string) = get_ok (Runtime_account_home_folder.make ~runtime_root ~account_id ~client:Codex_home) in
    let invoke = Yojson.Safe.to_string (`Assoc [
      "id", `String "request-1"; "method", `String "item/tool/call";
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "callId", `String "call-1"; "tool", `String "patchbay_propose";
        "arguments", changes [addition keeper]]]) in
    let handshake = if isolated then Client.isolated_thread_result else Client.thread_result in
    let capture_path = Filename.concat t.base "requests.jsonl" in
    Client.with_fixture ~capture_path
      [Client.init_result; Client.account_chatgpt; handshake; Client.turn_result;
       invoke; Client.item_completed; Client.turn_completed] (fun path ->
      declare_providers ~toml:(Client.codex_runtime_toml ~model path) t;
      let previous = `List [`Assoc ["request", `String "완료도 알려줘"; "answer", `String "다른 조건도 있나요?"]] in
      let follow_up =
        if not existing then None
        else
          let preview = Printf.sprintf {|[patch]
name = "not the editor"
description = "preview-only metadata"
enabled = true
[[cables]]
id = "previous"
from = "domain:tasks.out.task_done"
to = "keeper:%s.in.inbox"
|} keeper in
          Some (`Assoc ["history", previous; "proposal_toml", `String preview])
      in
      let body = request ~runtime:(account_id ^ "." ^ model) ~draft:input ?follow_up revision in
      let reply = send (fresh_browser ()) router ~meth:"POST" ~path:Http_plan.path ~headers:(bearer token) ~body in
      let expected = if isolated then 200 else 502 in
      if reply.status <> expected then Alcotest.failf "HTTP %d: %s" reply.status reply.body;
      if existing then begin
        let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
        let file = P.patch_file_path ~config_root ~id:patch_id in
        let stored = get_ok (P.parse_stored ~id:patch_id (Fs_compat.load_file file)) in
        Alcotest.(check bool) "the proposal left the saved patch untouched" true
          (List.is_empty stored.cables && not stored.enabled && String.equal stored.name "Stored")
      end;
      let sent = Client.captured_requests capture_path in
      let requests method_ =
        List.filter_map (fun frame ->
          if U.member "method" frame = `String method_ then Some (U.member "params" frame) else None) sent
      in
      let thread = match requests "thread/start" with
        | [params] -> params
        | _ -> Alcotest.fail "expected one isolated thread"
      in
      let cwd = U.member "cwd" thread |> U.to_string in
      Alcotest.(check string) "the planner runs inside the protected process folder"
        (Runtime_process_folder.temp_dir ()) (Filename.dirname cwd);
      Alcotest.(check bool) "the working directory is gone even after isolation fails"
        false (Sys.file_exists cwd);
      Alcotest.(check bool) "no saved conversation" true (U.member "ephemeral" thread = `Bool true);
      Alcotest.(check bool) "own tools only" true (U.member "isolatedDynamicTools" thread = `Bool true);
      Alcotest.(check (list string)) "two tools, no writer" ["patchbay_catalog"; "patchbay_propose"]
        (U.member "dynamicTools" thread |> U.to_list |> List.map (fun tool -> U.member "name" tool |> U.to_string));
      match isolated, requests "turn/start" with
      | false, [] -> ()
      | true, [params] ->
          let text = U.member "input" params |> U.index 0 |> U.member "text" |> U.to_string in
          let prompt = Yojson.Safe.from_string text in
          Alcotest.(check string) "user plan reaches exactly this turn" instruction (U.member "plan" prompt |> request_text);
          let exchanges = previous_turns prompt in
          Alcotest.(check (list (pair string string))) "only explicitly continued exchanges"
            (if existing then ["완료도 알려줘", "다른 조건도 있나요?"] else []) exchanges;
          Alcotest.(check bool) "no previous document metadata" false (contains ~sub:"preview-only metadata" text);
          let previous_sources = if existing then ["domain:tasks.out.task_done"] else [] in
          Alcotest.(check (list string)) "the previous suggestion is the working wiring" previous_sources
            (U.member "current_cables" prompt |> U.to_list |> List.map (fun c -> U.member "from" c |> U.to_string));
          let answer = Yojson.Safe.from_string reply.body in
          Alcotest.(check string) "client's tool reached the checker" "proposed" (U.member "kind" answer |> U.to_string);
          let doc = get_ok (P.parse_toml ~id:patch_id (U.member "toml" answer |> U.to_string)) in
          Alcotest.(check bool) "the preview cannot power up the editor" false doc.enabled;
          Alcotest.(check (list string)) "a new request preserves the untouched earlier addition"
            (previous_sources @ ["domain:tasks.out.task_submitted"])
            (List.map (fun (c : Patchbay_signal.cable) -> Patchbay_first_class.out_jack_to_string c.from_jack) doc.cables);
          Alcotest.(check (list string)) "review changes against the original, not the last suggestion"
            (List.map (fun (c : Patchbay_signal.cable) -> c.id) doc.cables)
            (U.member "added" answer |> U.to_list |> List.map U.to_string);
          let step = List.assoc_opt "since_previous" (U.to_assoc answer) in
          (match existing, step, List.rev doc.cables with
           | false, Some `Null, _ -> ()
           | true, Some change, added :: _ ->
               Alcotest.(check bool) "the earlier route is unchanged even though its id was assigned again"
                 true (U.member "added" change = `List [`String added.id] && U.member "removed" change = `List [])
           | _ -> Alcotest.fail "the response must distinguish a first proposal from a revision");
          Alcotest.(check string) "the selected base" (if existing then "Stored" else "Work") doc.name
      | _ -> Alcotest.fail "unexpected delivery of the plan"))

let admit (t : installation) gate =
  let current () =
    Runtime.caller t.routes ~expected:(R.expected_user_of_values []) gate |> Result.map_error (fun _ -> "denied")
  in
  get_ok (Runtime.admit ~current ~runtime_id:(get_ok (Authz_types.Runtime_id.of_string runtime)))

let with_editor ?(setup = fun _ _ _ _ _ -> ()) f =
  with_person (fun t router me csrf ->
    with_zone_published t @@ fun () ->
    let writer = pat_with router me ~csrf editing in
    let pat_id, token = issue_pat router me ~csrf planning in
    let revoke () =
      let reply = send me router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ()) in
      Alcotest.(check int) "revoke before the turn returns" 204 reply.status
    in
    let keeper = M.make_the_keeper router writer in
    setup t router me csrf keeper;
    let gate = {
      Masc.Auth_gate.credentials = { Authz_credential_presentation.authorization = ["Bearer " ^ token];
        internal_token = []; session_cookies = []; query_credential = false };
      method_ = Q.Unsafe; origin = Q.No_origin; csrf = None }
    in
    let authorized = admit t gate in
    let plan ?(wrap_current=Fun.id) ?expected_revision ?(draft_toml=draft)
        ?follow_up ?(message=instruction) turn =
      let current = wrap_current (fun () -> Runtime.refresh authorized) in
      Http_plan.plan ~base_path:t.base ~current ~turn ~patch_id ~expected_revision ~draft_toml ~follow_up ~plan:message
    in
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    let file = P.patch_file_path ~config_root ~id:patch_id in
    f ~plan ~keeper ~file ~revoke ~save:(save_patch router writer))

let expect label success (result : Tool.dynamic_tool_result) =
  if result.success <> success then Alcotest.failf "%s: %s" label result.content

(* A named add-on output into a Keeper inbox supports every delivery mode.
   Submit what the tool actually offers and read the resulting TOML back. *)
let delivery_modes () =
  let module F = Patchbay_first_class in
  let module Jacks = Masc.Patchbay_offered_in_jacks in
  let module Offered = Masc.Patchbay_offered_jacks in
  let module Plan = Server_patch_plan in
  let source = "addon:show/live.out.return" and target = "keeper:host.in.inbox" in
  let jack = get_ok (F.parse_out_jack source) and inbox = get_ok (F.parse_in_jack target) in
  let at address =
    if F.equal_module_addr address jack.owner then
      Some {Jacks.in_jacks = []; in_jack_forms = []; out_jacks = [{Offered.jack; produced = true}]}
    else if F.equal_module_addr address inbox.target then
      Some {Jacks.in_jacks = [{Jacks.in_jack = inbox; authority = F.port_authority inbox.port}];
            in_jack_forms = []; out_jacks = []}
    else None
  in
  let read () = Ok {Plan.index = `Assoc []; at; schedules = []; members = Fun.const []; finished_goals = []} in
  let check patch = P.parse_toml ~id:patch_id (P.to_toml_string patch)
    |> Result.map_error P.parse_error_to_string in
  let turn ~prompt:_ ~tools =
    let choices = (tool tools "patchbay_propose").input_schema
      |> U.member "properties" |> U.member "add" |> U.member "items" |> U.member "properties"
      |> U.member "wake" |> U.member "enum" |> U.to_list in
    let route wake =
      let fields = U.to_assoc (connection source target) |> List.remove_assoc "wake" in
      `Assoc (("wake", wake) :: fields)
    in
    expect "unknown delivery cannot default to immediate" false (propose tools [route (`String "unknown")]);
    expect "every advertised delivery is usable" true (propose tools (List.map route choices));
    Ok "done"
  in
  let initial = get_ok (P.parse_toml ~id:patch_id draft) in
  match get_ok (Plan.ask ~read ~check ~turn ~plan:instruction (Plan.start initial)) with
  | Proposed {proposal; _} ->
      let modes = List.map (fun (c : Patchbay_signal.cable) -> c.wake) proposal.draft.cables in
      let sorted values = List.sort Stdlib.compare values in
      Alcotest.(check bool) "the checked draft carries each delivery mode once" true
        (List.equal F.equal_wake_mode (sorted F.all_of_wake_mode) (sorted modes))
  | Replied _ | Restored _ -> Alcotest.fail "the tool did not produce a draft"

let protected_route () =
  let module Plan = Server_patch_plan in
  let source = {|[patch]
name = "Desk"
operator_authority = true
enabled = false
[[cables]]
id = "mention"
from = "keeper:desk.out.owner_mention"
to = "keeper:desk.in.inbox"
wake = "now"
when = "channel:C0123456789"
[[cables]]
id = "task"
from = "domain:tasks.out.task_submitted"
to = "keeper:desk.in.inbox"
|} in
  let base = get_ok (P.parse_toml ~id:patch_id source) in
  let read () = Ok {Plan.index = `Assoc []; at = Fun.const None; schedules = []; members = Fun.const []; finished_goals = []} in
  let history = [{Plan.request = instruction; answer = "계속할까요?"}] in
  Alcotest.(check bool) "an earlier suggestion cannot remove a managed route" true
    (Result.is_error (Plan.resume ~read ~check:Result.ok ~history ~preview:(Some []) base));
  Alcotest.(check bool) "partial selection cannot remove a managed route" true
    (Result.is_error (Plan.review_selection ~read ~check:Result.ok base []));
  let turn ~prompt:_ ~tools =
    expect "removing a managed path invalidates the whole edit" false
      (propose tools ~remove:[`String "task"; `String "mention"] []);
    expect "remove only the ordinary cable" true (propose tools ~remove:[`String "task"] []);
    Ok "done"
  in
  match get_ok (Plan.ask ~read ~check:Result.ok ~turn ~plan:instruction (Plan.start base)) with
  | Plan.Proposed {proposal; _} ->
      let keep (c : Patchbay_signal.cable) = String.equal c.id "mention" in
      Alcotest.(check bool) "keep the chosen channels, authority and all other fields" true
        (proposal.draft = {base with cables = List.filter keep base.cables})
  | Replied _ | Restored _ -> Alcotest.fail "the permitted removal was lost"

let private_addons () =
  let setup t router me csrf mine =
    let (_ : string) = registration_of (register t me ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another Keeper owner" 200 (sign_in t other ~user_id:7).status;
    let theirs = M.make_the_keeper router
        (pat_with router other ~csrf:(csrf_of t other) editing) in
    let root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    let folder = Filename.concat root "lane-addons" in
    Fs_compat.mkdir_p folder;
    let manifest = Filename.concat t.base "package.toml" in
    Fs_compat.save_file manifest
      {|id = "plan-observer"
revision = "1"
title = "Report"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
[world.outputs.report]
all_lanes = true
|};
    let install id keeper =
      Fs_compat.save_file (Filename.concat folder (id ^ ".toml"))
        (Printf.sprintf {|id = %S
enabled = false
run_id = "demo"
manifest_path = %S
[binding]
sources = []
[[webhooks]]
id = "receive"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "keeper", keeper = %S }
output_id = "report"
secret_name = "signing"
|} id manifest keeper)
    in
    install "mine" mine;
    install "theirs" theirs
  in
  with_editor ~setup (fun ~plan ~keeper:_ ~file:_ ~revoke:_ ~save:_ ->
    let answer : R.answer = plan (fun ~prompt:_ ~tools ->
      let index = call tools "patchbay_catalog" (`Assoc []) in
      expect "read my catalog" true index;
      let listed = U.member "addons" (Yojson.Safe.from_string index.content) |> U.to_list |> List.map U.to_string in
      Alcotest.(check (list string)) "the person's Keeper is the visibility boundary" ["addon:demo/mine"] listed;
      let query id = call tools "patchbay_catalog" (`Assoc ["module", `String ("addon:demo/" ^ id)]) in
      expect "can inspect my Keeper's installation" true (query "mine");
      expect "cannot inspect a known installation of another owner" false (query "theirs");
      Ok "No changes") in
    if answer.status <> R.Ok_200 then Alcotest.fail answer.body)

let panel_draft ?(reader = "Read the question") ?(analyst = "Assess the evidence") preset =
  Printf.sprintf {|[patch]
name = "Review"
operator_authority = true
enabled = false
[[utilities]]
id = "question"
kind = "panel_input"
preset = %S
[[utilities]]
id = "reader"
kind = "model"
preset = %S
instructions = %S
[[utilities]]
id = "evidence"
kind = "collect"
preset = %S
min_answered = 1
[[utilities]]
id = "analyst"
kind = "compare"
preset = %S
instructions = %S
[[utilities]]
id = "result"
kind = "panel_output"
preset = %S
[[cables]]
id = "read"
from = "utility:question.out.fire"
to = "utility:reader.in.trigger"
[[cables]]
id = "include-question"
from = "utility:question.out.fire"
to = "utility:evidence.in.trigger"
[[cables]]
id = "include-review"
from = "utility:reader.out.fire"
to = "utility:evidence.in.trigger"
[[cables]]
id = "assess"
from = "utility:evidence.out.fire"
to = "utility:analyst.in.trigger"
[[cables]]
id = "reply"
from = "utility:analyst.out.fire"
to = "utility:result.in.trigger"
|} preset preset reader preset preset analyst preset

let local_panels () =
  with_person (fun t router me csrf ->
    with_zone_published t @@ fun () ->
    let keeper = M.make_the_keeper router (pat_with router me ~csrf editing) in
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    Fs_compat.mkdir_p (P.patches_dir ~config_root);
    Fs_compat.save_file (P.patch_file_path ~config_root ~id:"neighbor") (panel_draft "elsewhere");
    let authorized = admit t {
      Masc.Auth_gate.credentials = { Authz_credential_presentation.authorization = [];
        internal_token = []; session_cookies = [List.assoc Q.session_cookie me.cookies]; query_credential = false };
      method_ = Q.Unsafe; origin = Q.Same_origin; csrf = Some csrf }
    in
    let plan draft_toml turn =
      Http_plan.plan ~base_path:t.base ~current:(fun () -> Runtime.refresh authorized)
        ~turn ~patch_id ~expected_revision:None ~draft_toml ~follow_up:None ~plan:instruction
    in
    let inspect tools name = call tools "patchbay_catalog" (`Assoc ["module", `String name]) in
    let incoming = connection "domain:tasks.out.task_done" "panel:review.in.deliberate" in
    let outgoing = addition ~source:"panel:review.out.settled" keeper in
    let turn capture ~prompt ~tools =
      let index = call tools "patchbay_catalog" (`Assoc []) in
      expect "operator reads the draft catalog" true index;
      let modules = U.to_list (U.member "modules" (Yojson.Safe.from_string index.content)) in
      let addresses = List.concat_map (fun group -> U.to_list (U.member "addresses" group)) modules in
      Alcotest.(check int) "one panel for all its utilities" 1
        (List.length (List.filter (fun addr -> addr = `String "panel:review") addresses));
      Alcotest.(check bool) "other patches are absent" false (List.mem (`String "panel:elsewhere") addresses);
      let ports = inspect tools "panel:review" in
      expect "the panel is addressable" true ports;
      expect "no cross-patch lookup" false (inspect tools "panel:elsewhere");
      expect "no model lookup" false (inspect tools "utility:reader");
      expect "no comparison lookup" false (inspect tools "utility:analyst");
      expect "no cross-patch wiring" false (propose tools [addition ~source:"panel:elsewhere.out.settled" keeper]);
      let proposal = propose tools [incoming; outgoing] in
      expect "wire both ends of this panel" true proposal;
      capture (List.map Yojson.Safe.from_string [prompt; index.content; ports.content; proposal.content]);
      Ok "Review before saving"
    in
    let reviewed draft_toml =
      let seen = ref None in
      let result = plan draft_toml (turn (fun inputs -> seen := Some inputs)) in
      if result.status <> R.Ok_200 then Alcotest.fail result.body;
      let toml = U.to_string (U.member "toml" (Yojson.Safe.from_string result.body)) in
      let patch = get_ok (P.parse_toml ~id:patch_id toml) in
      let before = get_ok (P.parse_toml ~id:patch_id draft_toml) in
      Alcotest.(check bool) "the editor retains private model and comparison settings" true
        (patch.utilities = before.utilities);
      let changes = Patchbay_cable_changes.between ~before:before.cables ~after:patch.cables in
      Alcotest.(check bool) "internal wiring survives the proposal" true (List.is_empty changes.removed);
      let ends (c : Patchbay_signal.cable) =
        Patchbay_first_class.out_jack_to_string c.from_jack,
        Patchbay_first_class.in_jack_to_string c.to_jack
      in
      Alcotest.(check (list (pair string string))) "both connections reach the reviewed draft"
        ["domain:tasks.out.task_done", "panel:review.in.deliberate";
         "panel:review.out.settled", "keeper:" ^ keeper ^ ".in.inbox"]
        (List.map ends changes.added);
      match !seen with
      | Some inputs -> patch.utilities, inputs
      | None -> Alcotest.fail "the planning turn did not run"
    in
    let original, first = reviewed (panel_draft "review") in
    let revised, second =
      reviewed (panel_draft ~reader:"Another private task" ~analyst:"A second opinion" "review")
    in
    Alcotest.(check bool) "the editor has different private instructions" true (original <> revised);
    Alcotest.(check bool) "changing private instructions leaves the planner's inputs unchanged"
      true (List.equal Yojson.Safe.equal first second);
    let plain = plan draft (fun ~prompt:_ ~tools ->
      expect "the next draft cannot reuse the panel" false (inspect tools "panel:review");
      Ok "No changes") in
    if plain.status <> R.Ok_200 then Alcotest.fail plain.body;
    Alcotest.(check bool) "planning never writes a patch" false
      (Sys.file_exists (P.patch_file_path ~config_root ~id:patch_id)));
  with_editor (fun ~plan ~keeper:_ ~file:_ ~revoke:_ ~save:_ ->
    let result : R.answer = plan ~draft_toml:(panel_draft "review")
      (fun ~prompt:_ ~tools:_ -> Alcotest.fail "a PAT must not start a panel turn") in
    Alcotest.(check bool) "operator's PAT has no operator session" true (result.status = R.Forbidden_403))

(* A model may name members of the group it was shown, and no one else. *)
let group_members () =
  let module F = Patchbay_first_class in
  let module Jacks = Masc.Patchbay_offered_in_jacks in
  let module Offered = Masc.Patchbay_offered_jacks in
  let module Plan = Server_patch_plan in
  let team = F.Mod_group (get_ok (F.validate_slug "team")) in
  let at address =
    if F.equal_module_addr address team then
      let in_jack = {F.target = team; port = F.In_group_dispatch_one} in
      Some {Jacks.in_jacks = [{Jacks.in_jack; authority = F.port_authority in_jack.port}];
            out_jacks = []; in_jack_forms = []}
    else if F.equal_module_addr address F.Mod_tasks then
      Some {Jacks.in_jacks = []; in_jack_forms = [];
            out_jacks = Offered.offered_out_jacks_of_owner ~rings:(Fun.const true) address}
    else None
  in
  let members group = if F.equal_module_addr (F.Mod_group group) team then ["build"; "design"; "lead"] else [] in
  let read () = Ok {Plan.index = `Assoc []; at; schedules = []; members; finished_goals = []} in
  let named ?(condition="any") names =
    match connection "domain:tasks.out.task_submitted" "group:team.in.dispatch_one" with
    | `Assoc fields -> `Assoc (("members", names) :: ("when", `String condition) ::
        List.remove_assoc "when" (List.remove_assoc "members" fields))
    | _ -> Alcotest.fail "a connection is an object"
  in
  let turn ~prompt:_ ~tools =
    expect "a name the group does not have" false (propose tools [named (`List [`String "build"; `String "stranger"])]);
    expect "a name that is not text" false (propose tools [named (`List [`Int 1])]);
    expect "a filter cannot name a group outside the catalog" false
      (propose tools [named ~condition:"group_goals:hidden" `Null]);
    expect "two of its members following the team's goals" true
      (propose tools [named ~condition:"group_goals:team" (`List [`String "build"; `String "design"])]);
    Ok "done"
  in
  let initial = get_ok (P.parse_toml ~id:patch_id draft) in
  match get_ok (Plan.ask ~read ~check:Result.ok ~turn ~plan:instruction (Plan.start initial)) with
  | Plan.Proposed {proposal; _} ->
      Alcotest.(check bool) "the proposal carries the two names" true
        (List.exists (fun (c : Patchbay_signal.cable) ->
             match c.to_members, c.filter with
             | These_members names, Filter_group_goals id ->
                 F.equal_module_addr (F.Mod_group id) team && List.equal String.equal ["build"; "design"] names
             | _ -> false)
           proposal.draft.cables)
  | _ -> Alcotest.fail "expected a proposal"

let schedule_targets () =
  let module F = Patchbay_first_class in
  let module Jacks = Masc.Patchbay_offered_in_jacks in
  let module Offered = Masc.Patchbay_offered_jacks in
  let module Plan = Server_patch_plan in
  let schedule = F.Mod_schedule "digest" in
  let goal = F.Mod_goal (F.Specific_goal "launch") in
  let at address =
    let target = F.equal_module_addr address in
    if target (F.Mod_keeper "alice") || target (F.Mod_keeper "bob") then
      let inbox = {F.target = address; port = F.In_keeper_inbox} in
      Some {Jacks.in_jacks = [{Jacks.in_jack = inbox; authority = F.port_authority inbox.port}];
            out_jacks = []; in_jack_forms = []}
    else if target schedule || target goal then
      Some {Jacks.in_jacks = []; in_jack_forms = [];
            out_jacks = Offered.offered_out_jacks_of_owner ~rings:(Fun.const true) address}
    else None
  in
  let read () = Ok {Plan.index = `Assoc []; at; schedules = ["digest", Some "alice"]; members = Fun.const []; finished_goals = [goal]} in
  let turn ~prompt:_ ~tools =
    let tick = addition ~source:"schedule:digest.out.tick" in
    expect "a listed Keeper who cannot receive this schedule" false (propose tools [tick "bob"]);
    expect "a completed goal is silent" false
      (propose tools [addition ~source:"goal:launch.out.executing" "alice"]);
    expect "the actual scheduled Keeper" true (propose tools [tick "alice"]);
    Ok "done"
  in
  let initial = get_ok (P.parse_toml ~id:patch_id draft) in
  match get_ok (Plan.ask ~read ~check:Result.ok ~turn ~plan:instruction (Plan.start initial)) with
  | Plan.Proposed {proposal; catalog; _} ->
      let module Sample = Server_patch_plan_sample in
      let module Changes = Patchbay_cable_changes in
      let source = "schedule:digest.out.tick" in
      let sample = get_ok (Sample.read (`Assoc
          ["from", `String source; "actor", `Null; "goal_id", `Null])) in
      let available catalog draft changes =
        Sample.choices ~catalog draft changes |> U.to_list
        |> List.map (fun row -> U.member "from" row |> U.to_string)
      in
      let check = Alcotest.(check (list string)) in
      check "a visible schedule is testable" [source]
        (available catalog proposal.draft proposal.changes);
      let removal = Changes.between ~before:proposal.draft.cables ~after:[] in
      check "can test that removing the last connection stops delivery" [source]
        (available catalog initial removal);
      let recipient catalog =
        match get_ok (Sample.event catalog sample) with
        | Patchbay_producer.Schedule_due {keeper_name; _} -> keeper_name
        | _ -> Alcotest.fail "expected the schedule's event"
      in
      Alcotest.(check string) "use the scheduled Keeper" "alice" (recipient catalog);
      Alcotest.(check string) "resolve a reassigned schedule at trial time" "bob"
        (recipient {catalog with schedules = ["digest", Some "bob"]});
      let active = ref catalog in
      let read () = Ok !active in
      let history = [{Plan.request = "예약 알림을 빼 줘"; answer = "제거했습니다."}] in
      let edit = get_ok (Plan.resume ~read ~check:Result.ok ~history ~preview:(Some []) proposal.draft) in
      let id = match removal.removed with
        | [c] -> `String c.id
        | _ -> Alcotest.fail "expected the scheduled route"
      in
      let restore tools = propose tools ~sources:["2.1"] ~restore:[id] [] in
      let ask turn = Plan.ask ~read ~check:Result.ok ~turn ~plan:"원래대로 복구해 줘" edit in
      let shifted = ask (fun ~prompt:_ ~tools ->
        expect "restore the scheduled recipient" true (restore tools);
        active := {catalog with schedules = ["digest", Some "bob"]};
        Ok "") in
      Alcotest.(check bool) "recheck the schedule even when the net edit is empty" true
        (Result.is_error shifted);
      let _ = get_ok (ask (fun ~prompt ~tools ->
        Alcotest.(check bool) "do not offer an unavailable original" true
          (U.member "restorable_cables" (Yojson.Safe.from_string prompt) = `List []);
        expect "a known id cannot restore a reassigned schedule" false (restore tools);
        Ok "예약 대상이 변경되었습니다.")) in
      List.iter (fun unavailable ->
        check "no untestable choice" [] (available unavailable proposal.draft proposal.changes);
        check "removed sources must still be available" [] (available unavailable initial removal);
        Alcotest.(check bool) "a stale picker cannot bypass the check" true
          (Result.is_error (Sample.event unavailable sample)))
        [{catalog with schedules = []};
         {catalog with schedules = ["digest", None]};
         {catalog with schedules = ["digest", Some "hidden"]};
         {catalog with at = (fun addr -> if F.equal_module_addr addr schedule then None else at addr)}]
  | Replied _ | Restored _ -> Alcotest.fail "expected the repaired proposal"

let proposal () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save:_ ->
    let turn ~prompt ~tools =
      let input = Yojson.Safe.from_string prompt in
      Alcotest.(check string) "the exact user plan" instruction (request_text (U.member "plan" input));
      Alcotest.(check bool) "no draft metadata" false (contains ~sub:"not model input" prompt);
      Alcotest.(check (list string)) "only two tools"
        ["patchbay_catalog"; "patchbay_propose"]
        (List.map (fun (tool : Tool.dynamic_tool) -> tool.name) tools);
      expect "catalog" true (call tools "patchbay_catalog" (`Assoc []));
      expect "actual recipient" true (call tools "patchbay_catalog" (`Assoc ["module", `String ("keeper:" ^ keeper)]));
      expect "no fictional recipient" false (propose tools [addition "missing"]);
      expect "no activation operation" false (propose tools ~extra:["enabled", `Bool true] [addition keeper]);
      expect "no duplicate" false (propose tools [addition keeper; addition keeper]);
      expect "accepted after correction" true (propose tools [addition keeper]);
      Ok "반려할 때는 누구에게 전할까요?"
    in
    let answer : R.answer = plan turn in
    if answer.status <> R.Ok_200 then Alcotest.fail answer.body;
    let json = Yojson.Safe.from_string answer.body in
    Alcotest.(check string) "question accompanying a partial solution"
      "반려할 때는 누구에게 전할까요?" (U.to_string (U.member "note" json));
    let patch = get_ok (P.parse_toml ~id:patch_id (U.to_string (U.member "toml" json))) in
    Alcotest.(check bool) "a new patch stays off" false patch.enabled;
    Alcotest.(check string) "preserve description" "not model input" patch.description;
    (match patch.cables with
     | [cable] ->
       Alcotest.(check string) "recipient" ("keeper:" ^ keeper ^ ".in.inbox")
         (Patchbay_first_class.in_jack_to_string cable.to_jack);
       Alcotest.(check (list string)) "the shown change is the checked addition" [cable.id]
         (List.map U.to_string (U.to_list (U.member "added" json)))
     | _ -> Alcotest.fail "proposal changed other connections");
    let message = "완료할 때만 전달해 주세요." in
    let history = [{Server_patch_plan.request = instruction; answer = U.member "note" json |> U.to_string}] in
    let follow_up = {Http_plan.history; proposal_toml = Some (U.member "toml" json |> U.to_string)} in
    let unchanged : R.answer = plan ~message ~follow_up (fun ~prompt ~tools ->
      expect "an empty edit must not resubmit the old proposal" false (propose tools []);
      let id = U.member "current_cables" (Yojson.Safe.from_string prompt) |> U.index 0 |> U.member "id" in
      expect "removing and recreating the same route must not create an empty comparison" false
        (propose tools ~remove:[id] [addition keeper]);
      Ok "완료한 사람에게도 전달할까요?") in
    let clarification = Yojson.Safe.from_string unchanged.body in
    Alcotest.(check bool) "only the question survives an unchanged follow-up" true
      (unchanged.status = R.Ok_200 && U.member "kind" clarification = `String "reply"
       && not (List.mem_assoc "since_previous" (U.to_assoc clarification))
       && U.member "toml" clarification = `Null);
    let refined : R.answer = plan ~message ~follow_up (fun ~prompt ~tools ->
      let input = Yojson.Safe.from_string prompt in
      Alcotest.(check string) "send only the new instruction as the current request" message
        (U.member "plan" input |> request_text);
      let id = U.member "current_cables" input |> U.index 0 |> U.member "id" in
      expect "replace the provisional route" true
        (propose tools ~remove:[id] [addition ~source:"domain:tasks.out.task_done" keeper]);
      Ok "done") in
    if refined.status <> R.Ok_200 then Alcotest.fail refined.body;
    let final = Yojson.Safe.from_string refined.body in
    Alcotest.(check bool) "removing a provisional cable never removes an editor cable" true
      (U.member "removed" final = `List []);
    let step = U.member "since_previous" final in
    Alcotest.(check bool) "both sides of a replacement remain visible, even if an id is reused" true
      (U.member "removed" step = U.member "added" json && U.member "added" step = U.member "added" final);
    let result = get_ok (P.parse_toml ~id:patch_id (U.member "toml" final |> U.to_string)) in
    Alcotest.(check (list string)) "only the replacement remains" ["domain:tasks.out.task_done"]
      (List.map (fun (c : Patchbay_signal.cable) -> Patchbay_first_class.out_jack_to_string c.from_jack) result.cables);
    let missing = draft ^ {|[[cables]]
id = "missing"
from = "domain:tasks.out.task_submitted"
to = "keeper:missing.in.inbox"
|} in
    let rejected : R.answer = plan ~follow_up:{follow_up with proposal_toml = Some missing}
      (fun ~prompt:_ ~tools:_ -> Alcotest.fail "do not spend a turn on an unavailable preview") in
    Alcotest.(check bool) "recheck the previous destination before calling" true (rejected.status = R.Bad_request_400);
    Alcotest.(check bool) "no save" false (Sys.file_exists file))

(* A saved/imported document can have distinct cable ids with the same
   routing semantics. The planner removes a specific id, not a route count. *)
let parallel_removal ~remove ~keep ~continue_after () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save:_ ->
    let cable id = Printf.sprintf {|[[cables]]
id = "%s"
from = "domain:tasks.out.task_submitted"
to = "keeper:%s.in.inbox"
|} id keeper in
    let draft_toml = draft ^ cable "a" ^ cable "b" in
    let message = Printf.sprintf "제출 알림 중 %s만 빼고 %s는 남겨 줘." remove keep in
    let require_proposal (answer : R.answer) =
      if answer.status <> R.Ok_200 then Alcotest.fail answer.body;
      let json = Yojson.Safe.from_string answer.body in
      let toml = U.member "toml" json |> U.to_string in
      let doc = get_ok (P.parse_toml ~id:patch_id toml) in
      Alcotest.(check (list string)) "remove exactly the requested id" [remove]
        (U.member "removed" json |> U.to_list |> List.map U.to_string);
      let alert (c : Patchbay_signal.cable) =
        if String.equal (Patchbay_first_class.out_jack_to_string c.from_jack)
            "domain:tasks.out.task_submitted" then Some c.id else None
      in
      Alcotest.(check (list string)) "the other alert retains its identity"
        [keep] (List.filter_map alert doc.cables);
      Alcotest.(check bool) "proposals never save" false (Sys.file_exists file);
      json, toml
    in
    let answer = plan ~draft_toml ~message (fun ~prompt:_ ~tools ->
      expect "remove an existing cable" true (propose tools ~remove:[`String remove] []);
      Ok "") in
    let first, toml = require_proposal answer in
    if continue_after then begin
      let history = [{Server_patch_plan.request = message;
                      answer = U.member "explanation" first |> U.to_string}] in
      let follow_up = {Http_plan.history; proposal_toml = Some toml} in
      let next = plan ~draft_toml ~follow_up ~message:"완료 알림도 추가해 줘."
        (fun ~prompt ~tools ->
          let line = Yojson.Safe.from_string prompt |> U.member "plan" |> U.index 0 |> U.member "id" in
          expect "add an independent completion alert" true
            (propose tools ~sources:[U.to_string line] [addition ~source:"domain:tasks.out.task_done" keeper]);
          Ok "") in
      let second, _ = require_proposal next in
      let links = U.member "evidence" second |> U.member "links" |> U.to_list in
      Alcotest.(check bool) "carry the original removal through the next turn" true
        (List.exists (fun row -> U.member "id" row = `String remove
                             && U.member "previous_id" row = `String remove) links)
    end)

let restore_original () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save:_ ->
    (* Neither turn names the original wake, filter, gate or exclusion. *)
    let draft_toml = draft ^ Printf.sprintf {|[[cables]]
id = "log"
from = "domain:tasks.out.task_started"
to = "keeper:%s.in.inbox"
wake = "at_tick"
when = "has_ref:goal"
gate = "approval_clear"
exclude_actor = true
|} keeper in
    let read (answer : R.answer) =
      if answer.status <> R.Ok_200 then Alcotest.fail answer.body;
      Yojson.Safe.from_string answer.body
    in
    let message = "시작 기록은 빼고, 완료할 때 알림을 추가해 줘." in
    let first = read (plan ~message ~draft_toml (fun ~prompt:_ ~tools ->
      expect "cannot restore a cable already in the editor" false
        (propose tools ~restore:[`String "log"] []);
      expect "replace the existing rule" true
        (propose tools ~remove:[`String "log"] [addition ~source:"domain:tasks.out.task_done" keeper]);
      Ok "")) in
    let preview = U.member "toml" first |> U.to_string in
    let history = [{Server_patch_plan.request = message; answer = U.member "explanation" first |> U.to_string}] in
    let follow_up = {Http_plan.history; proposal_toml = Some preview} in
    let original = get_ok (P.parse_toml ~id:patch_id draft_toml) in
    let restore ~also_remove ~prompt ~tools =
      let input = Yojson.Safe.from_string prompt in
      let row = match U.member "restorable_cables" input with
        | `List [row] -> row
        | _ -> Alcotest.fail "offer only the missing original cable"
      in
      let id = U.member "id" row in
      Alcotest.(check bool) "offer the editor identity and settings" true
        (id = `String "log" && U.member "wake" row = `String "at_tick"
         && U.member "when" row = `String "has_ref:goal" && U.member "exclude_actor" row = `Bool true
         && U.member "gate" row = `String "approval_clear");
      let sources = [U.member "plan" input |> U.index 0 |> U.member "id" |> U.to_string] in
      let current = U.member "current_cables" input |> U.index 0 |> U.member "id" in
      expect "a provisional id has no original" false (propose tools ~sources ~restore:[current] []);
      expect "restore once" false (propose tools ~sources ~restore:[id; id] []);
      expect "cite the request even on a restore" false (propose tools ~sources:[] ~restore:[id] []);
      let altered = cite sources (`Assoc ["id", id; "wake", `String "now"]) in
      let fields = List.remove_assoc "restore" (U.to_assoc (changes [])) in
      expect "cannot overwrite original settings" false
        (call tools "patchbay_propose" (`Assoc (("restore", `List [altered]) :: fields)));
      let remove = if also_remove then [current] else [] in
      expect "copy from the original by id" true (propose tools ~sources ~remove ~restore:[id] []);
      Ok ""
    in
    let partial = read (plan ~message:"시작 기록도 원래대로 살려 줘." ~draft_toml ~follow_up
        (restore ~also_remove:false)) in
    let doc = get_ok (P.parse_toml ~id:patch_id (U.member "toml" partial |> U.to_string)) in
    let log (c : Patchbay_signal.cable) = String.equal c.id "log" in
    Alcotest.(check bool) "exact original plus the other pending change" true
      (List.filter log doc.cables = original.cables
       && List.filter (fun c -> not (log c)) doc.cables = (get_ok (P.parse_toml ~id:patch_id preview)).cables
       && U.member "removed" partial = `List []
       && U.member "added" (U.member "since_previous" partial) = `List [`String "log"]);
    let reset = read (plan ~message:"원래대로 돌리고 완료 알림도 취소해 줘." ~draft_toml ~follow_up
        (restore ~also_remove:true)) in
    Alcotest.(check bool) "return to the editor without an empty proposal or a write" true
      (U.member "kind" reset = `String "restored" && U.member "toml" reset = `Null
       && not (Sys.file_exists file)))

let review_sources () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save:_ ->
    let message = "제출 알림\n\n완료 알림\n제출 알림" in
    let answer : R.answer = plan ~message (fun ~prompt ~tools ->
      let lines = U.member "plan" (Yojson.Safe.from_string prompt) in
      Alcotest.(check string) "preserve the exact text including gaps" message (request_text lines);
      let third = U.member "id" (U.index 2 lines) |> U.to_string in
      let done_ = addition ~source:"domain:tasks.out.task_done" keeper in
      List.iter (fun sources ->
        expect "a missing, repeated or imaginary source cannot justify a change" false
          (propose tools [cite sources done_]))
        [[]; ["1.2"]; ["2.1"]; [third; third]];
      expect "an edit can refer to two distinct occurrences of the same text" true
        (propose tools [cite ["1.1"; "1.4"] (addition keeper); cite [third] done_]);
      Ok "확인해 주세요") in
    if answer.status <> R.Ok_200 then Alcotest.fail answer.body;
    let json = Yojson.Safe.from_string answer.body in
    let evidence = U.member "evidence" json in
    let links = U.member "links" evidence |> U.to_list in
    let doc = get_ok (P.parse_toml ~id:patch_id (U.member "toml" json |> U.to_string)) in
    let sources (c : Patchbay_signal.cable) =
      let link = List.find (fun row -> U.member "id" row = `String c.id) links in
      U.member "sources" link |> U.to_list |> List.map U.to_string
    in
    Alcotest.(check (list (list string))) "sources follow the validated cable"
      [["1.1"; "1.4"]; ["1.3"]] (List.map sources doc.cables);
    Alcotest.(check bool) "no write" false (Sys.file_exists file))

let review_selection () =
  with_person (fun t router me csrf ->
    with_zone_published t @@ fun () ->
    let writer = pat_with router me ~csrf editing in
    let token = pat_with router me ~csrf planning in
    let keeper = M.make_the_keeper router writer in
    let review ?(headers = bearer token) ?(extra=[]) ?(revision=`Null) text =
      let fields = ["draft_toml", `String draft; "selection_toml", `String text;
        "patch_id", `String patch_id; "runtime_id", `String runtime; "expected_revision", revision] in
      send (fresh_browser ()) router ~meth:"POST" ~path:Http_plan.review_path
        ~headers ~body:(Yojson.Safe.to_string (`Assoc (fields @ extra)))
    in
    let selected name = Printf.sprintf {|[patch]
name = "ignore this change"
enabled = true
[[cables]]
id = "cable-2"
from = "domain:tasks.out.task_done"
to = "keeper:%s.in.inbox"
|} name in
    let only_second = selected keeper in
    let status = Alcotest.(check int) in
    status "requires a person" 401 (review ~headers:[] only_second).status;
    status "no plan on the review path" 400 (review ~extra:["plan", `String instruction] only_second).status;
    status "reject a selection with no effective edit" 400 (review draft).status;
    status "an unseen destination is not available" 400 (review (selected "missing")).status;
    let result = review only_second in
    if result.status <> 200 then Alcotest.fail result.body;
    let answer = Yojson.Safe.from_string result.body in
    let doc = get_ok (P.parse_toml ~id:patch_id (U.member "toml" answer |> U.to_string)) in
    Alcotest.(check bool) "return only the selected route with its reviewed id on a disabled base"
      true (not doc.enabled && String.equal doc.name "Work" && String.equal doc.description "not model input"
            && U.member "added" answer = `List [`String "cable-2"] && U.member "removed" answer = `List []
            && List.map (fun (c : Patchbay_signal.cable) -> c.id) doc.cables = ["cable-2"]);
    let queue () =
      get_ok (Keeper_event_queue_persistence.durable_state_exists_result
        ~base_path:t.base ~keeper_name:keeper),
      get_ok (Masc.Keeper_registry_event_queue.durable_state_result
        ~base_path:t.base keeper)
    in
    let before = queue () in
    let run ?(actor=`Null) ?(source="domain:tasks.out.task_done") text =
      review ~extra:["sample", `Assoc [
        "from", `String source; "actor", actor; "goal_id", `Null]] text in
    let effects (answer : reply) =
      if answer.status <> 200 then Alcotest.fail answer.body;
      let sample = U.member "sample" (Yojson.Safe.from_string answer.body) in
      U.member "effects" sample |> U.to_list |> List.map (fun decision ->
        U.member "kind" decision |> U.to_string,
        U.member "cables" decision |> U.to_list |> List.map U.to_string)
    in
    let routed = Alcotest.(check (list (pair string (list string)))) in
    let exclude = only_second ^ "exclude_actor = true\n" in
    routed "the selected edge alone would wake its recipient" ["wake", ["cable-2"]]
      (effects (run exclude));
    routed "a different event passes no cable" []
      (effects (run ~source:"domain:tasks.out.task_submitted" exclude));
    routed "the actor does not hear their own move" []
      (effects (run ~actor:(`String keeper) exclude));
    routed "a Task without a Goal pointer stops at the filter" []
      (effects (run (only_second ^ "when = \"has_ref:goal\"\n")));
    routed "a personal PAT cannot read pending approvals" ["gate_unread", ["cable-2"]]
      (effects (run (only_second ^ "gate = \"approval_clear\"\n")));
    status "cannot infer a Keeper which is not offered" 400 (run ~actor:(`String "unknown") exclude).status;
    status "unsupported example leaves the draft alone" 400
      (run ~source:"domain:tasks.out.all" exclude).status;
    Alcotest.(check bool) "no queued or consumed rows" true
      (not (fst before) && before = queue ());
    let passages = get_ok (Masc.Patchbay_passage_store.read
        ~masc_root:(Common.masc_dir_from_base_path ~base_path:t.base) ~now:(Unix.gettimeofday ())) in
    Alcotest.(check bool) "even a would-be wake has no passage" true (passages.oldest_at = None);
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    Alcotest.(check bool) "review does not publish" false
      (Sys.file_exists (P.patch_file_path ~config_root ~id:patch_id));
    let _saved = save_patch router writer "[patch]\nname = \"Other\"\nenabled = false\n" in
    status "someone saved first" 409 (review only_second).status)

let proposal_comparison () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save:_ ->
    let preview = Printf.sprintf {|[patch]
name = "Work"
enabled = false
[[cables]]
id = "shown-review"
from = "domain:tasks.out.task_submitted"
to = "keeper:%s.in.inbox"
[[cables]]
id = "shown-notice"
from = "domain:tasks.out.task_done"
to = "keeper:%s.in.inbox"
|} keeper keeper in
    let follow_up = {
      Http_plan.history = [{Server_patch_plan.request = instruction; answer = "제출과 완료"}];
      proposal_toml = Some preview
    } in
    let answer : R.answer = plan ~follow_up (fun ~prompt ~tools ->
      let current = U.member "current_cables" (Yojson.Safe.from_string prompt) |> U.to_list in
      let submitted = List.find_opt (fun row ->
        U.member "from" row = `String "domain:tasks.out.task_submitted") current in
      let id = match submitted with
        | None -> Alcotest.fail "the earlier submission route did not reach the model"
        | Some row -> U.member "id" row
      in
      Alcotest.(check bool) "the checker assigns the tool's id" false (id = `String "shown-review");
      let result = propose tools ~remove:[id] [] in
      expect "keep only the completion notice" true result;
      let receipt = Yojson.Safe.from_string result.content in
      Alcotest.(check bool) "the tool sees the removal from its own current cables" true
        (U.member "added" receipt = `List []
         && List.map (U.member "id") (U.member "removed" receipt |> U.to_list) = [id]);
      Ok "done") in
    if answer.status <> R.Ok_200 then Alcotest.fail answer.body;
    let json = Yojson.Safe.from_string answer.body in
    let step = U.member "since_previous" json in
    Alcotest.(check bool) "the removal points to the visible suggestion" true
      (U.member "removed" step = `List [`String "shown-review"] && U.member "added" step = `List []);
    let doc = get_ok (P.parse_toml ~id:patch_id (U.member "toml" json |> U.to_string)) in
    (match doc.cables with
     | [kept] ->
         let carried = U.member "evidence" json |> U.member "links" |> U.index 0 in
         Alcotest.(check bool) "a surviving route points to the previous displayed id despite renumbering"
           true (U.member "id" carried = `String kept.id
                 && U.member "previous_id" carried = `String "shown-notice");
         Alcotest.(check string) "the remaining route" "domain:tasks.out.task_done"
           (Patchbay_first_class.out_jack_to_string kept.from_jack);
         Alcotest.(check bool) "the original draft gains that route and loses nothing" true
           (U.member "added" json = `List [`String kept.id] && U.member "removed" json = `List [])
     | _ -> Alcotest.fail "only one cable should remain");
    Alcotest.(check bool) "comparison cannot publish" false (Sys.file_exists file))

let failure () =
  with_editor (fun ~plan ~keeper ~file ~revoke:_ ~save ->
    let accepted tools = expect "proposal" true (propose tools [addition keeper]) in
    let answer : R.answer = plan (fun ~prompt:_ ~tools ->
      accepted tools;
      expect "later proposal refused" false (propose tools [addition "absent"]);
      Ok "담당자를 알려주세요.") in
    let reply = Yojson.Safe.from_string answer.body in
    Alcotest.(check string) "rejection clears prior proposal" "reply" (U.to_string (U.member "kind" reply));
    Alcotest.(check bool) "does not return the rejected draft" true (U.member "toml" reply = `Null);
    let failed : R.answer = plan (fun ~prompt:_ ~tools -> accepted tools; Error "turn failed") in
    Alcotest.(check bool) "unsettled turn cannot offer a change" true (failed.status = R.Bad_gateway_502);
    Alcotest.(check bool) "still no save" false (Sys.file_exists file);
    let concurrent : R.answer = plan (fun ~prompt:_ ~tools ->
      accepted tools;
      ignore (save "[patch]\nname = \"Another draft\"\nenabled = false\n");
      Ok "done") in
    Alcotest.(check bool) "another draft took this id" true (concurrent.status = R.Conflict_409);
    Alcotest.(check bool) "do not return the superseded draft" true
      (U.member "toml" (Yojson.Safe.from_string concurrent.body) = `Null);
    let stored = get_ok (P.parse_stored ~id:patch_id (Fs_compat.load_file file)) in
    Alcotest.(check string) "the concurrent save stands" "Another draft" stored.name)

let revoked () =
  with_editor (fun ~plan ~keeper ~file ~revoke ~save:_ ->
    let answer : R.answer = plan (fun ~prompt:_ ~tools ->
      expect "initial proposal" true (propose tools [addition keeper]);
      revoke ();
      expect "catalogue closed immediately" false (call tools "patchbay_catalog" (`Assoc []));
      Ok "done") in
    Alcotest.(check bool) "no handoff on revoked credentials" true
      (answer.status = R.Forbidden_403 && U.member "toml" (Yojson.Safe.from_string answer.body) = `Null);
    Alcotest.(check bool) "no hidden save" false (Sys.file_exists file))

let interrupted_preview cause () =
  with_editor (fun ~plan ~keeper ~file:_ ~revoke ~save ->
    let initial : R.answer = plan (fun ~prompt:_ ~tools ->
      expect "a valid first proposal" true (propose tools [addition keeper]);
      Ok "done") in
    let follow_up = {
      Http_plan.history = [{Server_patch_plan.request = instruction; answer = "done"}];
      proposal_toml = Some (U.member "toml" (Yojson.Safe.from_string initial.body) |> U.to_string)
    } in
    let interrupt, expected = match cause with
      | `Revoke -> revoke, R.Forbidden_403
      | `Save ->
          (fun () -> ignore (save "[patch]\nname = \"Concurrent\"\nenabled = false\n")), R.Conflict_409
    in
    let wrap_current refresh =
      let step = ref `Admit in
      fun () ->
        (match !step with
         | `Admit -> step := `Preview
         | `Preview -> step := `Interrupted; interrupt ()
         | `Interrupted -> ());
        refresh ()
    in
    let result : R.answer = plan ~wrap_current ~follow_up
      (fun ~prompt:_ ~tools:_ -> Alcotest.fail "must not start a turn") in
    Alcotest.(check bool) "report the interruption without a proposal" true
      (result.status = expected && U.member "toml" (Yojson.Safe.from_string result.body) = `Null))

let suites =
  [ "Patch plan", [
      Alcotest.test_case "tool offers all delivery modes on a direct add-on cable" `Quick delivery_modes;
      Alcotest.test_case "a mixed removal cannot edit a host-managed channel" `Quick protected_route;
      Alcotest.test_case "only this person's Keeper installations" `Quick private_addons;
      Alcotest.test_case "plan with the panel ports without disclosing model instructions" `Quick local_panels;
      Alcotest.test_case "schedule target and finished Goal" `Quick schedule_targets;
      Alcotest.test_case "named members of a group" `Quick group_members;
      Alcotest.test_case "only declared clients that support isolation" `Quick isolated_clients;
      Alcotest.test_case "a personal isolated client proposes through the HTTP route" `Quick
        (codex_handoff ~isolated:true ~existing:false);
      Alcotest.test_case "the HTTP planner accepts a saved revision and leaves its patch alone" `Quick
        (codex_handoff ~isolated:true ~existing:true);
      Alcotest.test_case "a client that fails isolation receives no plan" `Quick
        (codex_handoff ~isolated:false ~existing:false);
      Alcotest.test_case "revoked between proposal and return" `Quick revoked;
      Alcotest.test_case "revoked while resuming" `Quick (interrupted_preview `Revoke);
      Alcotest.test_case "saved elsewhere while resuming" `Quick (interrupted_preview `Save);
      Alcotest.test_case "direct own-account scope and CSRF" `Quick permissions;
      Alcotest.test_case "real catalogue, scripted turn, checked draft only" `Quick proposal;
      Alcotest.test_case "remove the first of two identical alerts by id" `Quick
        (parallel_removal ~remove:"a" ~keep:"b" ~continue_after:false);
      Alcotest.test_case "keep the second alert removed across a follow-up" `Quick
        (parallel_removal ~remove:"b" ~keep:"a" ~continue_after:true);
      Alcotest.test_case "restore original settings or undo the entire proposal" `Quick restore_original;
      Alcotest.test_case "relate validated changes to the actual user's lines" `Quick review_sources;
      Alcotest.test_case "recheck a selection without invoking a client or publishing" `Quick review_selection;
      Alcotest.test_case "compare with both the displayed suggestion and the editor" `Quick proposal_comparison;
      Alcotest.test_case "no stale suggestion after refusal, failure or simultaneous save" `Quick failure
    ] ]
