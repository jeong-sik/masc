(** A Keeper turn on an ACP host ({!Keeper_acp_runtime.run}) whose agent is
    a mock, once with the server's root switch, where the host is pooled
    and outlives the turn, and once without it, where the host is the
    turn's own. A [Native_none] host runs in a folder made for it alone,
    which goes with the host; the Keeper's eviction says how it went. A
    [Native_read] host runs in the Keeper's own folder, which stays, and so
    does the empty folder a Keeper's own turns run in on Muse Code. *)

open Alcotest
open Masc

(* Answers [initialize], [session/new] and [session/prompt], and anything
   else with an empty result. It starts by writing the arguments after its
   own three to [<first argument>.argv], and adds each prompt it gets to
   [<first argument>.prompts], one a line. At [session/new] it writes its
   working folder to its first argument. With "lock" as its second, it then
   makes a [locked] folder there that no removal can empty: a file in a
   folder whose mode is 0o500. *)
let mock_agent =
  {|#!/usr/bin/env python3
import json, os, signal, sys, time

cwd_marker = sys.argv[1]
lock = sys.argv[2] == "lock"
scenario = sys.argv[3]
recovering = False
with open(cwd_marker + ".argv", "w") as started:
    json.dump(sys.argv[4:], started)
with open(cwd_marker + ".vibe-home", "w") as given:
    given.write(os.environ.get("VIBE_HOME", ""))
with open(cwd_marker + ".home", "w") as given:
    given.write(os.environ.get("HOME", ""))
# agy keeps its conversations and its own files in the folder it is given.
if "--gemini-dir" in sys.argv:
    gemini_dir = sys.argv[sys.argv.index("--gemini-dir") + 1]
    with open(cwd_marker + ".gemini-dir", "w") as given:
        given.write(gemini_dir)
    for name in ("conversations", "brain", "log"):
        folder = os.path.join(gemini_dir, "antigravity-cli", name)
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, "of-a-host"), "a") as written:
            written.write("host\n")

def stamp(event):
    with open(cwd_marker + ".events", "a") as log:
        log.write("%s %.9f\n" % (event, time.time()))

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def compaction_frames(method):
    if scenario != "memory" or not supports_compaction:
        return
    with open(cwd_marker + ".frames") as f:
        for frame in json.load(f)[method]:
            send({"jsonrpc": "2.0", "method": "session/update",
                  "params": {"sessionId": session, **frame}})

# Muse Code keeps a journal of the session under its HOME.
def muse_journal(session):
    folder = os.path.join(os.environ["HOME"], ".local", "share", "muse", "sessions",
                          "2026", "12", "23", session)
    os.makedirs(folder, exist_ok=True)
    return open(os.path.join(folder, "session.jsonl"), "a")

def stop_at_boundary():
    import http.client, urllib.parse
    root = sys.argv[sys.argv.index("--gemini-dir") + 1]
    with open(os.path.join(root, "config", "mcp_config.json")) as f:
        server, = json.load(f)["mcpServers"].values()
    url = urllib.parse.urlsplit(server["url"])
    assert url.hostname in ("127.0.0.1", "::1", "localhost")
    headers = dict(server["headers"])
    headers.update({"Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
    def post(method, params, ident=None):
        body = {"jsonrpc": "2.0", "method": method, "params": params}
        if ident is not None:
            body["id"] = ident
        conn = http.client.HTTPConnection(url.hostname, url.port, timeout=5)
        conn.request("POST", url.path, body=json.dumps(body), headers=headers)
        response = conn.getresponse()
        data = response.read()
        conn.close()
        assert response.status in (200, 202)
        if ident is not None:
            return json.loads(data)["result"]
    init = post("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                             "clientInfo": {"name": "host-test", "version": "1"}}, 1)
    headers["MCP-Protocol-Version"] = init["protocolVersion"]
    post("notifications/initialized", {})
    tool, = post("tools/list", {}, 2)["tools"]
    stamp("calling")
    post("tools/call", {"name": tool["name"], "arguments": {}}, 3)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method == "session/cancel" and scenario == "stop":
        stamp("cancelled")
        send({"jsonrpc": "2.0", "id": prompt_id,
              "error": {"code": 429, "message": "rate limit exceeded"}})
        continue
    if method is None or req_id is None:
        continue
    # A host that gives no answer and ends only when the test lets it go.
    if scenario == "linger":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        stamp(method)
        while not os.path.exists(cwd_marker + ".let-go"):
            time.sleep(0.01)
        break
    if scenario == method:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        stamp(method)
        send({"jsonrpc": "2.0", "id": req_id,
              "error": {"code": 429, "message": "rate limit exceeded"}})
        sys.stdin.read()
        stamp("closed")
        break
    if scenario == "fork" and method in ("initialize", "session/new", "session/prompt"):
        stamp(method)
    if scenario in ("recover", "resume"):
        if method in ("initialize", "session/resume", "session/load", "session/new", "session/prompt"):
            stamp(method)
    if scenario == "recover":
        if method in ("session/resume", "session/load"):
            recovering = True
            send({"jsonrpc": "2.0", "id": req_id,
                  "error": {"code": 429, "message": "rate limit exceeded"}})
            continue
    if method == "initialize":
        caps = {"loadSession": True, "sessionCapabilities": {"resume": {}}} if scenario in ("recover", "resume") else {}
        if scenario == "memory":
            caps = {"loadSession": True}
            client = msg["params"]["clientCapabilities"]
            supports_compaction = isinstance(client.get("session", {}).get("compaction"), dict)
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1, "agentCapabilities": caps}})
    elif method == "session/new":
        # muse names a session by a UUID.
        session = "fresh" if recovering else "01a2113e-b6c0-7f71-bab2-c29018711194"
        with open(cwd_marker, "w") as marker:
            marker.write(os.getcwd())
        if lock:
            locked = os.path.join(os.getcwd(), "locked")
            os.mkdir(locked)
            with open(os.path.join(locked, "kept"), "w") as kept:
                kept.write("kept")
            os.chmod(locked, 0o500)
        if scenario == "sealed-session":
            # The client stores a read-only package inside its session log.
            home = os.environ["VIBE_HOME"]
            logs = os.environ["VIBE_SESSION_LOGGING__SAVE_DIR"]
            assert os.path.commonpath([logs, home]) == home
            package = os.path.join(logs, "packages", "one")
            os.makedirs(package)
            entry = os.path.join(package, "plugin.json")
            with open(entry, "w") as output:
                output.write("{}")
            os.chmod(entry, 0o400)
            os.chmod(package, 0o500)
            os.chmod(os.path.dirname(package), 0o500)
            with open(cwd_marker + ".package", "w") as marker:
                marker.write(entry)
        if scenario in ("quota", "muse-compaction", "muse-unexplained"):
            muse_journal(session).close()
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": session, "configOptions": []}})
    elif method in ("session/resume", "session/load"):
        session = msg["params"]["sessionId"]
        if scenario == "memory":
            stamp(method)
        compaction_frames(method)
        send({"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": []}})
    elif method == "session/prompt":
        with open(cwd_marker + ".prompts", "a") as prompts:
            prompts.write(json.dumps(msg["params"]["prompt"]) + "\n")
        compaction_frames(method)
        if scenario in ("capacity", "body", "body-after-text", "client-limit"):
            first = not os.path.exists(cwd_marker + ".events")
            text = json.dumps(msg["params"]["prompt"])
            if "FORK-CURRENT" not in text:
                stamp("missing")
            elif "FORK-PRIOR" in text:
                stamp("prior")
            elif "FORK-REFERENCE" in text:
                stamp("reference")
            else:
                stamp("unknown")
            if first and scenario != "client-limit":
                if scenario == "body-after-text":
                    send({"jsonrpc":"2.0", "method":"session/update", "params":{
                        "sessionId":session, "update":{"sessionUpdate":"agent_message_chunk",
                            "content":{"type":"text", "text":"PARTIAL"}}}})
                send({"jsonrpc":"2.0", "id":req_id, "error":{
                    "code":-32000 if scenario == "capacity" else 413,
                    "message":"maximum context window reached",
                    "data":{"error":{"code":"context_length_exceeded","n_ctx":128000}}}})
                continue
        if scenario == "stop":
            prompt_id = req_id
            stop_at_boundary()
            continue
        if scenario in ("quota", "muse-compaction", "muse-unexplained",
                        "vibe-compaction", "vibe-todo"):
            # Muse Code writes the compaction down under the id it then reports
            # it with. Mistral Vibe marks its compaction and names its own tools.
            if scenario in ("quota", "muse-compaction"):
                with muse_journal(session) as journal:
                    journal.write(json.dumps({
                        "id": "compaction", "schema_version": 1, "payload_schema_version": 1,
                        "payload": {"kind": "run", "run_id": "run-1", "event": {
                            "kind": "context_compaction_candidate",
                            "status": "rejected"}}}) + "\n")
            mark = {
                "vibe-compaction": {"kind": "think",
                                    "_meta": {"checkpoint_kind": "compaction"}},
                "vibe-todo": {"toolCallId": "todo", "title": "Todo list updated",
                              "kind": "other", "_meta": {"tool_name": "vibe.todo"}},
            }.get(scenario, {})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": session,
                "update": {"sessionUpdate": "tool_call", "toolCallId": "compaction",
                           "title": "Context compacted", "status": "completed", **mark}}})
            refusal = {"code": -32603, "message": "No answer"}
            if scenario == "quota":
                refusal = {
                    "code": -32603, "message": "Subscription quota exhausted",
                    "data": {"error": {
                        "kind": "modelError", "message": "Subscription quota exhausted",
                        "retryable": False,
                        "quota": {"limitKind": "tierLimit", "resetsAtMs": 4102444800000}}}}
            send({"jsonrpc": "2.0", "id": req_id, "error": refusal})
            continue
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": session,
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "ANSWER"}}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "stopReason": "end_turn",
            "usage": {"inputTokens": 10, "outputTokens": 1, "totalTokens": 11}}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|}
;;

(* Where the host's root switch comes from. *)
type host_switch =
  | Root_switch  (** The server's root switch: the host is pooled. *)
  | Turn_switch  (** None: the host is made for the turn and ends with it. *)

let host_switch_name = function
  | Root_switch -> "pooled_host"
  | Turn_switch -> "turn_host"
;;

let exists path =
  match Unix.lstat path with
  | (_ : Unix.stats) -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let events marker =
  In_channel.with_open_bin (marker ^ ".events") In_channel.input_lines
  |> List.map (fun line -> Scanf.sscanf line "%s %f" (fun name at -> name, at))
;;

let skip_as_root () =
  if Unix.geteuid () = 0
  then (
    prerr_endline
      "skipped: root removes a folder whose mode is 0o500, so no removal is left";
    skip ())
;;

(* Unlocks and removes the folder the mock locked under [cwd], if any. *)
let remove_locked cwd =
  let locked = Filename.concat cwd "locked" in
  if exists locked then Unix.chmod locked 0o700;
  Fs_compat.remove_tree cwd
;;

(* A fresh base path, user config directory, mock agent and Keeper. [f]
   gets them and the file the mock writes its working folder to. *)
let with_keeper keeper_name f =
  Masc_test_deps.with_user_config_dir (fun config_dir ->
    let base_path = Filename.temp_dir "masc-acp-host-folders-" "" |> Unix.realpath in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree base_path)
      (fun () ->
         Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
         let script = Filename.concat base_path "mock_agent.py" in
         Out_channel.with_open_bin script (fun output -> output_string output mock_agent);
         let cwd_marker = Filename.concat base_path "host-cwd" in
         f ~config_dir ~base_path ~script ~cwd_marker))
;;

(* One Keeper turn on the mock, by [host_switch]. Without [posture] the turn
   runs at the one the Keeper's file leaves to the client: none. *)
let expect_answer (outcome : Keeper_official_client_attempt.outcome) =
  match outcome.result with
  | Ok (_ : Runtime_agent.run_result) -> ()
  | Error error -> failf "the turn failed: %s" (Agent_core.Error.to_string error)
;;

let run_turn ?(driver = Runtime_acp_driver.Antigravity) ?effort
      ?(scenario = "answer") ?(check_attempt = expect_answer) ?host
      ?input_source ?on_guidance_prepared ?hooks ?composed_context ?on_memory_capacity_refusal ?fork_history
      ?(on_transmitted_model_input=ignore)
      ?(tools = []) ?on_official_client_tool_boundary
      ?official_client_continuation ?official_task_reference
      ?(initial_messages = []) ?librarian_front ?on_carried_front ?on_model_input_window_observation
      ?(within = fun turn -> turn ())
      ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock ?posture host_switch =
  let config : Runtime_execution.acp_client =
    { driver
    ; cli_path = "python3"
    ; args = [ script; cwd_marker; (if lock then "lock" else "keep"); scenario ]
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_driver.keep_cli_default
    ; effort
    ; mode = None
    ; contributor_mode = Runtime_acp_driver.default_contributor_mode
    ; oauth_source = None
    }
  in
  let runtime_id = "host-folders.agy" in
  let host = match host with
    | Some host -> host
    | None -> Masc_test_deps.host_account (Runtime_account_access.Acp_client config.driver)
  in
  let turn () =
    let outcome =
      Keeper_acp_runtime.run
        ~input_speaker:None
        ~keeper_turn_ref:None
        ~on_history_ready:(fun (_ : Keeper_acp_runtime.history_update) -> ())
        ~input_limit:
          (Result.get_ok
             (Agent_core.Llm_provider.Input_budget.of_agent_window
                ~model_id:runtime_id
                ~max_context_tokens:400_000))
        ~read_retained_media:None
        ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
        ~host
        ~configured_reasoning_effort:effort
        ~input_source:(Option.value input_source
           ~default:(Keeper_request_source.Keeper_history { trace_id = keeper_name }))
        ?on_guidance_prepared ?composed_context ?on_memory_capacity_refusal ?fork_history
        ?official_client_continuation ?official_task_reference
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
        ~history_front:Keeper_turn_history.starts_whole
        ~accepts_image_input:false
        ?required_native_posture:posture
        ~runtime_id
        ~keeper_name
        ~pre_tool_rejects:(ref [])
        ~base_path
        ~goal:"QUESTION"
        ~goal_blocks:None
        ~system_prompt:"System prompt."
        ~tools
        ?on_official_client_tool_boundary
        ~initial_messages
        ?librarian_front
        ?on_carried_front
        ?on_model_input_window_observation
        ~model_input_projection:None
        ~on_transmitted_model_input
        ~hooks
        ~context_injector:None
        ~context:(match tools with [] -> None | _ :: _ -> Some (Agent_core.Context.create ()))
        ~event_bus:None
        ~raw_trace:None
        ~on_event:None
        ~effect_cell:(Keeper_official_client_attempt.Effect_cell.create ())
        ~config
        ()
    in
    check_attempt outcome
  in
  let snapshot = Eio_context.snapshot_state () in
  Fun.protect
    ~finally:(fun () -> Eio_context.restore_state snapshot)
    (fun () ->
       Eio_context.set_env env;
       match host_switch with
       | Root_switch ->
         Eio.Switch.run (fun sw ->
           Eio_context.with_test_env
             ~net:(Eio.Stdenv.net env)
             ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env)
             ~sw
             (fun () ->
                within turn;
                Keeper_acp_host.evict_keeper ~keeper_name))
       | Turn_switch ->
         check bool "no root switch, so the turn makes its own host" true
           (Option.is_none (Eio_context.get_root_switch_opt ()));
         within turn;
         Keeper_acp_host.evict_keeper ~keeper_name)
;;

let outcome_label = function
  | Runtime_acp_host_folders.Closed -> "closed"
  | Runtime_acp_host_folders.Child_not_reaped -> "child not reaped"
  | Runtime_acp_host_folders.Host_folders_left (first, rest) ->
    "folders left: "
    ^ String.concat ", " (List.map Runtime_acp_host_folders.folder_left_to_string (first :: rest))
;;

(* The folder made for a [Native_none] host goes with it: the eviction
   finds every host ended with its folders removed. *)
let test_an_isolated_host_folder_goes_with_the_host host_switch () =
  let keeper_name = "isolated-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let outcome =
        run_turn
          ~env
          ~base_path
          ~keeper_name
          ~script
          ~cwd_marker
          ~lock:false
          ~posture:Runtime_native_tools.Native_none
          host_switch
      in
      let cwd = read_file cwd_marker in
      check string "the eviction" "closed" (outcome_label outcome);
      check bool "the host ran in a folder made for it" true
        (Option.is_some (Runtime_process_folder.owner (Filename.basename (Filename.dirname cwd))));
      check bool "that folder is gone" false (exists cwd)))
;;

let git args =
  let output =
    Unix.open_process_args_full "git"
      (Array.of_list ("git" :: args))
      [| "PATH=" ^ Sys.getenv "PATH"; "GIT_CONFIG_NOSYSTEM=1"; "GIT_CONFIG_GLOBAL=/dev/null" |]
  in
  let stdout, _, _ = output in
  let text = String.trim (In_channel.input_all stdout) in
  match Unix.close_process_full output with
  | Unix.WEXITED 0 -> text
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
    failf "git %s failed" (String.concat " " args)
;;

(* Muse Code and Kimi Code read files in the folders above their cwd, up to
   the nearest repository, and Muse Code starts the programs one of them
   names. A Keeper's commands can make a repository of the temporary folder,
   and could leave files in the private one before it was closed to them. *)
let test_a_walk_up_from_a_made_folder_ends_at_our_own () =
  let temp_dir = Filename.temp_dir "masc-walk-up-" "" |> Unix.realpath in
  let before = Filename.get_temp_dir_name () in
  Filename.set_temp_dir_name temp_dir;
  Fun.protect
    ~finally:(fun () ->
      Filename.set_temp_dir_name before;
      Fs_compat.remove_tree temp_dir)
  @@ fun () ->
  let private_dir = Runtime_process_folder.private_dir_in temp_dir in
  Unix.mkdir private_dir 0o755;
  List.iter
    (fun folder ->
       ignore (git [ "init"; "--quiet"; folder ]);
       Fs_compat.save_file (Filename.concat folder ".mcp.json") "{}")
    [ temp_dir; private_dir ];
  let repository_of folder = git [ "-C"; folder; "rev-parse"; "--show-toplevel" ] in
  let folder = Runtime_process_folder.create ~purpose:"walk" in
  let own = Filename.dirname folder in
  check (array string) "the folder is empty" [||] (Sys.readdir folder);
  check string "the nearest repository is this process's own" own (repository_of folder);
  check (list string) "nothing left before is in it" [ ".git"; Filename.basename folder ]
    (Sys.readdir own |> Array.to_list |> List.sort String.compare);
  check string "it lies in the private folder" private_dir (Filename.dirname own);
  check int "which is this user's alone" 0o700 ((Unix.stat private_dir).Unix.st_perm land 0o777);
  check string "the next folder lies beside it" own
    (Filename.dirname (Runtime_process_folder.create ~purpose:"walk"));
  Fs_compat.remove_tree own;
  let again = Runtime_process_folder.create ~purpose:"walk" in
  check string "a folder the system cleaned away is made again" (Filename.dirname again)
    (repository_of again);
  Fs_compat.remove_tree private_dir;
  Unix.symlink temp_dir private_dir;
  (match Runtime_process_folder.create ~purpose:"walk" with
   | (_ : string) -> fail "a link put in its place was taken"
   | exception Sys_error detail ->
     check bool "the refusal names it" true (String_util.contains_substring detail private_dir));
  Unix.unlink private_dir
;;

(* Some of these programs are masc again. A folder one of them leaves behind
   goes with ours, so it lies beside ours. *)
let test_a_program_with_our_temporary_folder_works_in_the_same_one () =
  let temp_dir = Filename.temp_dir "masc-own-temp-" "" |> Unix.realpath in
  let before = Filename.get_temp_dir_name () in
  Filename.set_temp_dir_name temp_dir;
  Fun.protect
    ~finally:(fun () ->
      Filename.set_temp_dir_name before;
      Fs_compat.remove_tree temp_dir)
  @@ fun () ->
  let private_dir = Runtime_process_folder.private_dir_in temp_dir in
  check
    (result (array string) string)
    "its variables name the private folder"
    (Ok [| "TMPDIR=" ^ private_dir; "PATH=/bin"; "TMP=/elsewhere" |])
    (Runtime_process_folder.environment [| "PATH=/bin"; "TMPDIR=/shared"; "TMP=/elsewhere" |]);
  Filename.set_temp_dir_name private_dir;
  check (result string string) "which is private to it too" (Ok private_dir)
    (Runtime_process_folder.private_dir ());
  check string "its own folder lies in it" private_dir
    (Filename.dirname (Runtime_process_folder.temp_dir ()))
;;

(* An operator may keep the user's config directory in a repository of their
   own. Muse Code takes no file from it, and git there passes the Keepers'
   folders by, where it would fail on a repository that has no commit. *)
let test_muse_codes_folder_in_a_repository_of_the_operators () =
  let keeper_name = "muse-in-a-repository" in
  with_keeper keeper_name (fun ~config_dir ~base_path ~script:_ ~cwd_marker:_ ->
    let operators = Filename.dirname config_dir in
    ignore (git [ "init"; "--quiet"; operators ]);
    Fs_compat.save_file (Filename.concat operators "AGENTS.md") "The operator's.\n";
    match
      Keeper_native_cwd.muse_empty_workspace ~config_dir:(Some config_dir) ~base_path ~keeper_name
    with
    | Error detail -> fail detail
    | Ok folder ->
      check (array string) "the folder is empty" [||] (Sys.readdir folder);
      check string "the nearest repository holds the Keepers' folders only"
        (Filename.dirname folder)
        (git [ "-C"; folder; "rev-parse"; "--show-toplevel" ]);
      ignore (git [ "-C"; operators; "add"; "--all" ]);
      check string "the operator's repository takes their own file only" "AGENTS.md"
        (git [ "-C"; operators; "ls-files" ]))
;;

(* What a run that nothing resumes was given goes with its host. A Keeper's
   turn is saved where the operator's client saves its own. *)
let test_a_sessionless_run_saves_in_a_home_of_its_own host_switch () =
  let keeper_name = "home-of-its-own" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let operator = Filename.concat base_path "operator-vibe" in
    Unix.mkdir operator 0o700;
    let prompts = Filename.concat operator "prompts" in
    let retained = Filename.concat prompts "personal" in
    Unix.mkdir prompts 0o700;
    Out_channel.with_open_bin retained (fun oc -> output_string oc keeper_name);
    Unix.chmod prompts 0o500;
    let previous = Sys.getenv_opt "VIBE_HOME" in
    Unix.putenv "VIBE_HOME" operator;
    Fun.protect
      ~finally:(fun () ->
        Unix.chmod prompts 0o700;
        match previous with
        | Some home -> Unix.putenv "VIBE_HOME" home
        | None -> Unix.unsetenv "VIBE_HOME")
    @@ fun () ->
    let home_of ?(scenario = "answer") ?(check_attempt = ignore) input_source =
      Eio_main.run (fun env ->
        let closed =
          run_turn
             ~driver:Runtime_acp_driver.Mistral_vibe
             ~scenario
             ~input_source
             ~env
             ~base_path
             ~keeper_name
             ~script
             ~cwd_marker
             ~lock:false
             ~posture:Runtime_native_tools.Native_none
             ~check_attempt
             host_switch
        in
        match closed with
        | Runtime_acp_host_folders.Closed -> ()
        | Runtime_acp_host_folders.Child_not_reaped | Runtime_acp_host_folders.Host_folders_left _ ->
          fail (outcome_label closed));
      let given = cwd_marker ^ ".vibe-home" in
      let home = read_file given in
      Sys.remove given;
      home
    in
    let open Keeper_request_source in
    List.iter
      (fun (name, input_source) ->
         let home = home_of ~scenario:"sealed-session" ~check_attempt:expect_answer input_source in
         let marker = cwd_marker ^ ".package" in
         check bool "the package went with the host" false (exists (read_file marker));
         Sys.remove marker;
         check bool (name ^ " has a home of its own") false
           (String.equal home "" || String.equal home operator);
         check bool (name ^ " leaves no home") false (exists home);
         check int "operator directory behind the link keeps its mode" 0o500 (Unix.stat prompts).st_perm;
         check string "operator file survives" keeper_name (read_file retained))
      [ "a fork", Sessionless Fork_snapshot
      ; "a patch walk", Sessionless Patch_walk
      ; "a completion review", Sessionless Completion_review
      ];
    check string "a Keeper's turn uses the operator's" operator
      (home_of (Keeper_history { trace_id = keeper_name })))
;;

(* Muse Code finds its sessions through HOME. The Keeper's own stays for the
   next turn to resume from; a review gets one that goes with its host. *)
let test_only_a_keepers_turn_keeps_its_muse_home host_switch () =
  let keeper_name = "muse-home" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let home_of input_source =
      Eio_main.run (fun env ->
        ignore
          (run_turn
             ~driver:Runtime_acp_driver.Muse_code
             ~input_source
             ~env
             ~base_path
             ~keeper_name
             ~script
             ~cwd_marker
             ~lock:false
             ~posture:Runtime_native_tools.Native_none
             ~check_attempt:(fun (_ : Keeper_official_client_attempt.outcome) -> ())
             host_switch));
      let given = cwd_marker ^ ".home" in
      let home = read_file given in
      Sys.remove given;
      home
    in
    let open Keeper_request_source in
    let review = home_of (Sessionless Completion_review) in
    check bool "a review's home is made for its host" true
      (Option.is_some (Runtime_process_folder.owner (Filename.basename (Filename.dirname review))));
    check bool "it goes with the host" false (exists review);
    let turn = home_of (Keeper_history { trace_id = keeper_name }) in
    check bool "the Keeper's home stays" true (exists turn);
    check string "the next turn has the same one" turn
      (home_of (Keeper_history { trace_id = keeper_name })))
;;

let entries folder = Sys.readdir folder |> Array.to_list |> List.sort String.compare

(* agy finds a conversation only in the folder it was started with. The
   Keeper's own stays, holding the conversations and nothing else; a review
   gets one that goes with its host. *)
let test_only_a_keepers_turn_keeps_its_antigravity_folder host_switch () =
  let keeper_name = "agy-folder" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let folder_of input_source =
      Eio_main.run (fun env ->
        ignore
          (run_turn
             ~input_source
             ~env
             ~base_path
             ~keeper_name
             ~script
             ~cwd_marker
             ~lock:false
             ~posture:Runtime_native_tools.Native_none
             ~check_attempt:(fun (_ : Keeper_official_client_attempt.outcome) -> ())
             host_switch));
      let given = cwd_marker ^ ".gemini-dir" in
      let folder = read_file given in
      Sys.remove given;
      folder
    in
    let open Keeper_request_source in
    check bool "a review's folder goes with its host" false
      (exists (folder_of (Sessionless Completion_review)));
    let turn = folder_of (Keeper_history { trace_id = keeper_name }) in
    check (list string) "what MASC wrote for the host is gone" [ "antigravity-cli" ]
      (entries turn);
    check (list string) "the conversations stay" [ "brain"; "conversations" ]
      (entries (Filename.concat turn "antigravity-cli"));
    check string "the next turn has the same folder" turn
      (folder_of (Keeper_history { trace_id = keeper_name }));
    check string "with the first host's conversation in it" "host\nhost\n"
      (read_file (Filename.concat turn "antigravity-cli/conversations/of-a-host")))
;;

(* A Keeper's pooled host with no turn on it. *)
let acquire_host ?(scenario = "answer") ~env ~sw ~base_path ~keeper_name ~script ~cwd_marker
      ~runtime_id ~kept_home driver cli_path =
  let config : Runtime_execution.acp_client =
    { driver
    ; cli_path
    ; args = [ script; cwd_marker; "keep"; scenario ]
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_driver.keep_cli_default
    ; effort = None
    ; mode = None
    ; contributor_mode = Runtime_acp_driver.default_contributor_mode
    ; oauth_source = None
    }
  in
  let clock = Eio.Stdenv.clock env in
  Keeper_acp_host.acquire_persistent_entry
    ~on_initialize_error:(fun (_ : Runtime_acp_error.error) -> ())
    ~root_sw:sw
    ~env
    ~proc_mgr:(Runtime_acp_client.foreground_process_mgr ~clock ())
    ~clock
    { keeper_name
    ; base_path
    ; runtime_id
    ; tool_surface_sha256 = Agent_core_sha256.digest_string "tools"
    ; cwd = Keeper_acp_pool.Isolated_per_spawn
    ; config
    ; native_posture = Runtime_native_tools.Native_none
    ; skills_dirs = []
    ; pinned_tool_specs = []
    ; agent_compaction = None
    ; git_author_environment = []
    ; kept_home
    ; keeps_session = Option.is_some kept_home
    ; resumed_session = None
    }
;;

(* Two Antigravity hosts of a Keeper never run in the folder at once: a start
   that fails would take the files of a host that goes on. A host of another
   client has no part in the folder and outlives that start. *)
let test_an_antigravity_start_that_fails ~earlier ~earlier_stays () =
  let keeper_name = "agy-one-at-a-time" in
  with_keeper keeper_name (fun ~config_dir ~base_path ~script ~cwd_marker ->
    let kept_home =
      match
        Keeper_native_cwd.antigravity_dir ~config_dir:(Some config_dir) ~base_path ~keeper_name
      with
      | Ok folder -> folder
      | Error detail -> fail detail
    in
    let snapshot = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () -> Eio_context.restore_state snapshot) @@ fun () ->
    Eio_main.run (fun env ->
      Eio_context.set_env env;
      Eio.Switch.run (fun sw ->
        let acquire = acquire_host ~env ~sw ~base_path ~keeper_name ~script ~cwd_marker in
        let kept_by driver =
          if driver = Runtime_acp_driver.Antigravity then Some kept_home else None
        in
        match acquire ~runtime_id:"first" ~kept_home:(kept_by earlier) earlier "python3" with
        | Error error -> failf "the first host: %s" (Runtime_acp_error.error_to_string error)
        | Ok (first : Keeper_acp_host.pool_entry) ->
          check bool "the first host runs" true (Runtime_acp_connection.is_alive first.client);
          (match
             acquire
               ~runtime_id:"second"
               ~kept_home:(Some kept_home)
               Runtime_acp_driver.Antigravity
               (Filename.concat base_path "no-such-client")
           with
           | Ok (_ : Keeper_acp_host.pool_entry) -> fail "a missing client started"
           | Error (_ : Runtime_acp_error.error) -> ());
          check bool "it runs on after the start that failed" earlier_stays
            (Runtime_acp_connection.is_alive first.client));
      (* The switch ends after both hosts have cleaned up. *)
      check (list string) "only conversations are left"
        (if earlier_stays then [] else [ "brain"; "conversations" ])
        (entries (Filename.concat kept_home "antigravity-cli"))))
;;

(* A host whose child was not reaped in time ends while the folder holds the
   next one's files. *)
let test_a_replaced_host_leaves_the_files_of_the_next () =
  let module Kept = Runtime_antigravity_kept_dir in
  let folder = Filename.temp_dir "masc-agy-kept-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) @@ fun () ->
  Eio_main.run (fun _env ->
    let left_by host =
      Kept.leave host (List.map Filename.basename) |> List.sort String.compare
    in
    let first = Kept.take folder in
    let second = Kept.take folder in
    Unix.mkdir (Filename.concat folder "config") 0o700;
    Unix.mkdir (Filename.concat folder "antigravity-cli/conversations") 0o700;
    Unix.mkdir (Filename.concat folder "antigravity-cli/mcp") 0o700;
    check (list string) "the replaced host takes nothing away" [] (left_by first);
    check int "a sweep fails on nothing" 0 (List.length (Kept.sweep folder));
    check bool "a sweep leaves the files of a host that runs" true
      (exists (Filename.concat folder "config"));
    check (list string) "the last one takes all but the conversations" [ "config"; "mcp" ]
      (left_by second);
    check (list string) "once" [] (left_by second))
;;

(* The folder's [antigravity-cli] led to the operator's own agy folder. *)
let test_a_linked_antigravity_folder_is_refused_and_left () =
  let module Kept = Runtime_antigravity_kept_dir in
  let root = Filename.temp_dir "masc-agy-linked-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let folder = Filename.concat root "keeper" in
  let operator = Filename.concat root "operator" in
  let login = Filename.concat operator "antigravity-oauth-token" in
  Unix.mkdir folder 0o700;
  Unix.mkdir operator 0o700;
  Out_channel.with_open_bin login (fun output -> output_string output "login");
  Unix.symlink operator (Filename.concat folder "antigravity-cli");
  Eio_main.run (fun _env ->
    (match Kept.take folder with
     | (_ : Kept.t) -> fail "a host took a folder that leads elsewhere"
     | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    check int "a sweep fails on nothing" 0 (List.length (Kept.sweep folder)));
  check bool "the operator's login stays" true (exists login)
;;

(* A folder in [home] as muse leaves one for a session it saved. *)
let save_muse_session ~home session_id =
  let folder =
    Filename.concat home (".local/share/muse/sessions/2026/12/23/" ^ session_id)
  in
  Fs_compat.mkdir_p folder;
  Out_channel.with_open_bin (Filename.concat folder "session.jsonl") ignore;
  folder
;;

let unnamed_muse_session = "01a20c17-4e5a-7d02-9b11-5a1f0c3d7e21"

let test_muse_resume_cleanup ~saved () =
  let keeper_name = "muse-named" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let turn () =
        let settled : Keeper_official_client_session_store.t option ref = ref None in
        let closed =
          run_turn ~driver:Runtime_acp_driver.Muse_code ~env ~base_path ~keeper_name ~script
            ~cwd_marker ~lock:false ~posture:Runtime_native_tools.Native_none ~scenario:"resume"
            ~check_attempt:(fun outcome ->
              expect_answer outcome;
              settled := outcome.settled_session)
            Root_switch
        in
        check string "evicted between turns" "closed" (outcome_label closed);
        match !settled with
        | Some { phase = Settled { session_id; turn_id = _ }; _ } -> session_id
        | Some _ | None -> fail "the turn settled no session"
      in
      let first = turn () in
      let home = read_file (cwd_marker ^ ".home") in
      let unnamed = save_muse_session ~home unnamed_muse_session in
      let named = if saved then Some (save_muse_session ~home first) else None in
      let index = Filename.concat home ".local/share/muse/session-index.db" in
      Out_channel.with_open_bin index ignore;
      Unix.unlink (cwd_marker ^ ".events");
      check string "the next turn settles the same session" first (turn ());
      check bool "a new host resumed it" true
        (List.mem_assoc "session/resume" (events cwd_marker));
      Option.iter (fun path -> check bool "its folder stays" true (exists path)) named;
      check bool "without the resume folder every session stays" (not saved) (exists unnamed);
      check bool "the index follows the same decision" (not saved) (exists index)))
;;

(* [f] gets the home of a Muse Code Keeper and what starts a pooled host in it,
   with no turn on it. *)
let with_muse_home keeper_name f =
  with_keeper keeper_name (fun ~config_dir ~base_path ~script ~cwd_marker ->
    let home =
      match Keeper_native_cwd.muse_home ~config_dir:(Some config_dir) ~base_path ~keeper_name with
      | Ok home -> home
      | Error detail -> fail detail
    in
    let snapshot = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () -> Eio_context.restore_state snapshot) @@ fun () ->
    Eio_main.run (fun env ->
      Eio_context.set_env env;
      Eio.Switch.run (fun sw ->
        let start ?scenario ?(runtime_id = "first") () =
          match
            acquire_host ?scenario ~env ~sw ~base_path ~keeper_name ~script ~cwd_marker
              ~runtime_id ~kept_home:(Some home) Runtime_acp_driver.Muse_code "python3"
          with
          | Ok (host : Keeper_acp_host.pool_entry) -> host
          | Error error -> failf "the host: %s" (Runtime_acp_error.error_to_string error)
        in
        f ~clock:(Eio.Stdenv.clock env) ~base_path ~cwd_marker ~home ~start)))
;;

(* A turn that goes on with a live host leaves its home alone. A host for
   another runtime of the Keeper starts after that one has ended, so the
   sessions can go. *)
let test_a_live_muse_host_keeps_its_home () =
  with_muse_home "muse-live" (fun ~clock:_ ~base_path:_ ~cwd_marker:_ ~home ~start ->
    let first = start () in
    let saved = save_muse_session ~home unnamed_muse_session in
    check bool "the next turn gets the same host" true (start () == first);
    check bool "and the session it saved stays" true (exists saved);
    let (_ : Keeper_acp_host.pool_entry) = start ~runtime_id:"second" () in
    check bool "a host of another runtime starts without it" false (exists saved))
;;

let test_an_unreadable_binding_keeps_every_muse_session damage () =
  let keeper_name = "muse-unreadable" in
  with_muse_home keeper_name (fun ~clock:_ ~base_path ~cwd_marker:_ ~home ~start ->
    let binding =
      match Keeper_official_client_session_store.path ~base_path ~keeper_name with
      | Ok path -> path
      | Error detail -> fail detail
    in
    Fs_compat.mkdir_p (Filename.dirname binding);
    damage binding;
    let saved = save_muse_session ~home unnamed_muse_session in
    let index = Filename.concat home ".local/share/muse/session-index.db" in
    Out_channel.with_open_bin index ignore;
    let (_ : Keeper_acp_host.pool_entry) = start () in
    check bool "the session may be one it names" true (exists saved);
    check bool "the index stays with it" true (exists index))
;;

let leave_broken_link path =
  Unix.symlink (path ^ ".missing") path
;;

let leave_broken_retained_link primary =
  let runtimes = Filename.concat (Filename.dirname primary) "runtimes" in
  Fs_compat.mkdir_p runtimes;
  leave_broken_link (Filename.concat runtimes "retained.json")
;;

(* A turn cancelled while its host starts leaves that host in no pool, and the
   child can take a while to end. *)
let test_a_muse_host_that_is_still_ending_keeps_its_home () =
  let keeper_name = "muse-ending" in
  with_muse_home keeper_name (fun ~clock ~base_path:_ ~cwd_marker ~home ~start ->
    let wait_until condition =
      Eio.Time.with_timeout_exn clock 30. (fun () ->
        while not (condition ()) do
          Eio.Time.sleep clock 0.01
        done)
    in
    Eio.Fiber.first
      (fun () ->
         let (_ : Keeper_acp_host.pool_entry) = start ~scenario:"linger" () in
         fail "a host that gives no answer started")
      (fun () -> wait_until (fun () -> exists (cwd_marker ^ ".events")));
    let saved = save_muse_session ~home unnamed_muse_session in
    let (_ : Keeper_acp_host.pool_entry) = start () in
    check bool "the session stays while that host is in the home" true (exists saved);
    Out_channel.with_open_bin (cwd_marker ^ ".let-go") ignore;
    wait_until (fun () ->
      let (_ : Runtime_acp_host_folders.close_outcome) = Keeper_acp_host.evict_keeper ~keeper_name in
      let (_ : Keeper_acp_host.pool_entry) = start () in
      not (exists saved)))
;;

(* A [Native_none] host's folder that its removal cannot empty is what the
   Keeper's eviction names, so the eviction learned how the host ended. *)
let test_an_isolated_host_folder_left_is_named host_switch () =
  skip_as_root ();
  let keeper_name = "isolated-left-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let outcome =
        Fun.protect
          ~finally:(fun () -> if exists cwd_marker then remove_locked (read_file cwd_marker))
          (fun () ->
             run_turn
               ~env
               ~base_path
               ~keeper_name
               ~script
               ~cwd_marker
               ~lock:true
               ~posture:Runtime_native_tools.Native_none
               host_switch)
      in
      match outcome with
      | Runtime_acp_host_folders.Host_folders_left ({ path; detail = _ }, []) ->
        check string "the eviction names the host's folder" (read_file cwd_marker) path
      | Runtime_acp_host_folders.Host_folders_left (_, _ :: _)
      | Runtime_acp_host_folders.Closed
      | Runtime_acp_host_folders.Child_not_reaped ->
        failf "expected the host's folder left, got %s" (outcome_label outcome)))
;;

(* A [Native_read] host runs in the Keeper's own folder, which outlives the
   host. *)
let test_the_keepers_folder_stays host_switch () =
  let keeper_name = "keeper-folder-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir ~base_path ~script ~cwd_marker ->
    let keeper_folder =
      match
        Keeper_acp_runtime.For_testing.native_cwd_of_posture
          ~config_dir:(Some config_dir)
          ~base_path
          ~keeper_name
          ~driver:Runtime_acp_driver.Antigravity
          ~posture_source:(Runtime_native_tools.Program_defined Native_read)
          Runtime_native_tools.Native_read
      with
      | Ok (Keeper_acp_pool.Keeper_folder dir) -> dir
      | Ok Keeper_acp_pool.Isolated_per_spawn -> fail "a Native_read host got a folder of its own"
      | Error error -> failf "the Keeper's folder: %s" (Agent_core.Error.to_string error)
    in
    Eio_main.run (fun env ->
      let outcome =
        run_turn
          ~env
          ~base_path
          ~keeper_name
          ~script
          ~cwd_marker
          ~lock:false
          ~posture:Runtime_native_tools.Native_read
          host_switch
      in
      check string "the eviction" "closed" (outcome_label outcome);
      check string "the host ran in the Keeper's folder" (Unix.realpath keeper_folder)
        (read_file cwd_marker);
      check bool "the Keeper's folder stays" true (exists keeper_folder)))
;;

(* muse resumes no session whose first folder is gone, so the next host of a
   Muse Code Keeper with no native tools runs where the one before it did, and
   finds that folder empty. *)
let test_the_next_muse_host_runs_in_the_same_folder host_switch () =
  let keeper_name = "muse-folder-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let folder_of_a_host () =
        let outcome =
          run_turn
            ~driver:Runtime_acp_driver.Muse_code
            ~env
            ~base_path
            ~keeper_name
            ~script
            ~cwd_marker
            ~lock:false
            host_switch
        in
        check string "the eviction" "closed" (outcome_label outcome);
        let cwd = read_file cwd_marker in
        check bool "the folder outlives the host" true (exists cwd);
        check (array string) "the folder is empty" [||] (Sys.readdir cwd);
        cwd
      in
      let first = folder_of_a_host () in
      Sys.remove (cwd_marker ^ ".argv");
      let second = folder_of_a_host () in
      check bool "a second host started" true (exists (cwd_marker ^ ".argv"));
      check string "it ran where the first did" first second))
;;

(* A Muse Code host takes effort only when it starts and refuses a turn that
   asks for another. The turn asks for its runtime's effort, so the answer
   and the argument show both ways of making a host start at it. *)
let test_a_muse_host_starts_at_the_runtimes_effort host_switch () =
  let keeper_name = "effort-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      ignore
        (run_turn
           ~driver:Runtime_acp_driver.Muse_code
           ~effort:Llm_provider.Reasoning_effort.Low
           ~env
           ~base_path
           ~keeper_name
           ~script
           ~cwd_marker
           ~lock:false
           ~posture:Runtime_native_tools.Native_none
           host_switch
         : Runtime_acp_host_folders.close_outcome);
      let started =
        Yojson.Safe.from_file (cwd_marker ^ ".argv")
        |> Yojson.Safe.Util.to_list
        |> List.map Yojson.Safe.Util.to_string
      in
      check (list string) "the effort the host started with" [ {|reasoning_effort="low"|} ]
        (List.filter (String.starts_with ~prefix:"reasoning_effort=") started)))
;;

(* RFC-a-keeper-built-in-tool-reads-only-its-own-folder §2.2: a declared
   folder is read without asking, so one inside a MASC private folder, or
   holding one, is refused before the host starts. *)
let test_declared_folders_stay_out_of_private_folders () =
  let root = Filename.temp_dir "acp-declared-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let mk path =
    Unix.mkdir path 0o700;
    path
  in
  let base_path = mk (Filename.concat root "base") in
  let masc_dir = mk (Common.masc_dir_from_base_path ~base_path) in
  let config_dir = mk (Filename.concat root "config") in
  let skills = mk (Filename.concat root "skills") in
  let declared skills_dirs =
    Keeper_acp_runtime.For_testing.declared_skills_dirs ~config_dir:(Some config_dir)
      ~base_path
      { driver = Runtime_acp_driver.Mistral_vibe
      ; cli_path = "vibe"
      ; args = []
      ; strip_env = []
      ; skills_dirs
      ; model = Runtime_acp_driver.keep_cli_default
      ; effort = None
      ; mode = None
      ; contributor_mode = Runtime_acp_driver.default_contributor_mode
      ; oauth_source = None
      }
  in
  (match declared [ skills; skills ] with
   | Ok dirs -> check (list string) "a folder outside them is kept once" [ skills ] dirs
   | Error error -> failf "a folder outside them: %s" (Agent_core.Error.to_string error));
  List.iter
    (fun (label, dir) ->
       match declared [ skills; dir ] with
       | Error (_ : Agent_core.Error.t) -> ()
       | Ok (_ : string list) -> failf "%s was accepted" label)
    [ "a folder in <base-path>/.masc", mk (Filename.concat masc_dir "skills")
    ; "a folder in the MASC user folder", mk (Filename.concat config_dir "skills")
    ; "a folder holding <base-path>/.masc", base_path
    ; "a folder holding the MASC user folder", root
    ]
;;

let unwrap = function
  | Ok value -> value
  | Error why -> fail (Runtime_acp_error.error_to_string why)
;;

(* The mock agent with no turn around it. *)
let start_client ~fs ~clock ~sw ~base_path ~script ~cwd_marker scenario =
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  let config =
    { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:base_path) with cli_path="python3"
    ; args=[script; cwd_marker; "keep"; scenario] } in
  unwrap (Runtime_acp_client.start ~fs ~sw ~clock ~proc_mgr ~config
    ~native_posture:Runtime_native_tools.Native_none ())
;;

(* A call can wait for the ones ahead of it longer than its client waits. The
   host then starts nothing, and no result comes that would close a block. *)
let test_a_withdrawn_call_opens_no_block () =
  with_keeper "withdrawn-call" (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let client =
        start_client ~fs:env#fs ~clock:env#clock ~sw ~base_path ~script ~cwd_marker "answer" in
      let ran = ref [] and blocks = ref [] in
      let tool : Keeper_official_client_host.dynamic_tool =
        { name = "probe"
        ; description = "Records that it ran"
        ; input_schema = `Assoc [ "type", `String "object" ]
        ; loading = Runtime_official_client_tool.On_demand
        ; result_bound = Runtime_official_client_tool.Unbounded
        ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
        ; call_effect = Agent_core.Tool.(Always Effect_possible)
        ; call =
            (fun ~call_id _ ->
              let started =
                Runtime_tool_withdrawal.start (fun () -> ran := call_id :: !ran) in
              { success = Option.is_some started; content = "probed"; content_blocks = None
              ; abort_turn = None; on_response_sent = None })
        }
      in
      let binding : Keeper_acp_host.active_turn_binding =
        { client
        ; tools = [ tool ]
        ; on_tool_started =
            (fun ~call_id ~tool_name:_ ~arguments:_ ->
              blocks := ("opened", call_id) :: !blocks;
              true)
        ; on_tool_finished = (fun ~call_id -> blocks := ("closed", call_id) :: !blocks)
        }
      in
      let succeeds call_id ~withdrawn =
        let call = Runtime_tool_withdrawal.create () in
        if withdrawn then Runtime_tool_withdrawal.withdraw call;
        let response =
          Runtime_tool_withdrawal.during call (fun () ->
            Keeper_acp_host.answer_call binding tool ~call_id ~arguments:(`Assoc []))
        in
        response.Runtime_official_client_mcp_http.outcome.Runtime_official_client_mcp.success
      in
      check bool "the withdrawn call is refused" false (succeeds "left" ~withdrawn:true);
      check (list (pair string string)) "and opens no block" [] !blocks;
      check bool "the next call succeeds" true (succeeds "kept" ~withdrawn:false);
      check (list string) "only the next call ran" [ "kept" ] !ran;
      check (list (pair string string)) "and its block is closed"
        [ "opened", "kept"; "closed", "kept" ] (List.rev !blocks);
      Runtime_acp_connection.close client)))
;;

let test_cancelled_admission () =
  with_keeper "cancelled-fork" (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let client =
        start_client ~fs:env#fs ~clock:env#clock ~sw ~base_path ~script ~cwd_marker "fork" in
      let session = unwrap (Runtime_acp_session.new_session client ~cwd:base_path ()) in
      let writes = ref 0 in
      let prompt ?project_context before_send =
        Runtime_acp_client.prompt client ~session_id:session.session_id ~blocks:[Text_block "fixture"]
          ~before_send ?project_context ~on_prompt_sent:(fun () -> incr writes) () in
      (* Even a non-cancellable observation may return after cancellation.
         It cannot turn a cancelled wait into a write. *)
      let waiting, entered = Eio.Promise.create () and finish, resume = Eio.Promise.create () in
      let delayed () =
        Eio.Cancel.protect (fun () ->
          Eio.Promise.resolve entered ();
          Eio.Promise.await finish);
        Ok () in
      Eio.Fiber.first
        (fun () ->
           ignore (prompt ~project_context:(fun _ -> fail "refreshed a cancelled prompt") delayed);
           fail "cancelled admission returned")
        (fun () -> Eio.Promise.await waiting; Eio.Promise.resolve resume ());
      check int "no prompt was sent" 0 !writes;
      check (list string) "only session setup reached the client"
        ["initialize"; "session/new"] (List.map fst (events cwd_marker));
      (match prompt (fun () -> raise Exit) with
       | exception Exit -> ()
       | Ok _ | Error _ -> fail "observation failure lost");
      ignore (unwrap (prompt (fun () -> Ok ())));
      check int "lock can still admit a new prompt" 1 !writes;
      check (list string) "only one prompt"
        ["initialize"; "session/new"; "session/prompt"] (List.map fst (events cwd_marker));
      Runtime_acp_connection.close client)))
;;

let selected_time (outcome : Keeper_official_client_attempt.outcome) =
  match outcome.provider_returned_at with
  | Some at -> at
  | None -> fail "the host returned a result without a time"
;;

(* The fake agent timestamps the RPC just before sending and the EOF
   caused by cleanup. No sleeps or minimum duration are needed. *)
let test_setup_refusal host_switch scenario () =
  let keeper_name = "refusal-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let at = ref None in
      let check_attempt (outcome : Keeper_official_client_attempt.outcome) =
        match outcome.result with
        | Error (Agent_core.Error.Provider (Llm_provider.Error.RateLimit _)) ->
          at := Some (selected_time outcome)
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok _ -> fail "the session accepted the refused request"
      in
      let closed =
        run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
          ~posture:Runtime_native_tools.Native_none ~scenario ~check_attempt host_switch
      in
      check string "the refusing agent was reaped" "closed" (outcome_label closed);
      match !at, events cwd_marker with
      | Some at, [ (sent, before); ("closed", after) ] ->
        check string "failed RPC" scenario sent;
        check bool "selected between the refusal and cleanup" true
          (before <= at && at <= after)
      | _ -> fail "missing refusal or close marker"))
;;

(* Revoke either while initializing or while opening the session.
   The child records each frame before sending its response. *)
let test_fork_admission host_switch after_open () =
  let keeper_name = "fork-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let revoked = ref false in
      let on_guidance_prepared () =
        if exists (if after_open then cwd_marker else cwd_marker ^ ".events") then (
          revoked := true;
          Error (Agent_core.Error.Internal "fixture revoked"))
        else Ok () in
      let check_attempt (outcome : Keeper_official_client_attempt.outcome) =
        check bool "admission checked after initialization" true !revoked;
        check bool "no prompt result" true (Result.is_error outcome.result);
        check bool "explicit pre-dispatch evidence" true
          (outcome.Keeper_official_client_attempt.dispatch
           = Keeper_attempt_dispatch.Rejected_before_dispatch) in
      let closed =
        run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
          ~posture:Runtime_native_tools.Native_none ~scenario:"fork"
          ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
          ~on_guidance_prepared ~check_attempt
          ~on_transmitted_model_input:(fun _ -> fail "refused prompt counted as sent") host_switch
      in
      check string "disposable client closed" "closed" (outcome_label closed);
      check (list string) "no writes after refusal"
        (if after_open then ["initialize"; "session/new"] else ["initialize"])
        (List.map fst (events cwd_marker))))
;;

type capacity_request = Overflow | Body | After_output | Local_limit

let test_capacity host_switch ~sessionless request () =
  let scenario = match request with
    | Overflow -> "capacity" | Body -> "body"
    | After_output -> "body-after-text" | Local_limit -> "client-limit" in
  let module Access = Keeper_request_tool_access in
  let keeper_name = "capacity-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let history = Access.fork_history () in
      let reductions = ref 0 in
      let frames = ref 0 in
      let prepare _ =
        incr frames;
        Access.begin_request history;
        let access = Access.create ~offered:[] ~deferred_names:[] ~loader_alive:false
                     |> Access.with_fork_history history in
        let prior = if not (Access.attach_previous access) then "FORK-REFERENCE"
          else if request = Local_limit then
            "FORK-PRIOR" ^ String.make Runtime_acp_driver.antigravity_message_max_bytes 'z'
          else "FORK-PRIOR" in
        Agent_core.Hooks.AdjustParams {Agent_core.Hooks.default_turn_params with
          extra_system_context=Some ("FORK-CURRENT " ^ prior)} in
      let hooks = {Agent_core.Hooks.empty with before_turn_params=Some prepare} in
      let on_memory_capacity_refusal ~refusal =
        check bool "typed refusal" true (Keeper_context_overflow.is_size_refusal refusal);
        incr reductions;
        Keeper_run_tools_hooks.on_fork_capacity_refusal history ~refusal in
      let input_source = if sessionless then Some Keeper_request_source.(Sessionless Fork_snapshot)
        else None in
      let check_attempt (outcome:Keeper_official_client_attempt.outcome) =
        if request = After_output || (request = Local_limit && sessionless) then
          check bool "non-retryable failure" true
            (match outcome.result with Error e -> not (Keeper_context_overflow.is_size_refusal e)
                                    | Ok _ -> false)
        else if sessionless then
          check bool "the isolated input cannot retry" true
            (match outcome.result with Error e -> Keeper_context_overflow.is_size_refusal e | Ok _ -> false)
        else expect_answer outcome in
      ignore (run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
        ~posture:Runtime_native_tools.Native_none ~scenario ?input_source
        ~fork_history:history ~on_memory_capacity_refusal ~hooks ~check_attempt host_switch);
      let retry = not sessionless && request <> After_output in
      check int "prepared frames" (if retry then 2 else 1) !frames;
      check int "provider refusal callbacks" (if retry && request <> Local_limit then 1 else 0) !reductions;
      let wire =
        (if request = Local_limit then [] else ["prior"])
        @ (if retry then ["reference"] else []) in
      let sent = if Sys.file_exists (cwd_marker ^ ".events") then
          List.map fst (events cwd_marker) else [] in
      check (list string) "what the host actually received" wire sent))
;;

(* The host refuses the first prompt for its size, so the stored turns are
   compacted and a fresh session starts from the handoff list. That list keeps
   the last three turns, and Memory read the first ten: turns 11 and 12 go out
   whole. The history's own numbers reach neither record of the start. *)
let test_a_fresh_start_sends_every_turn_memory_has_not_read () =
  let module Store = Keeper_canonical_turn_store in
  let module Front = Model_input_front.Stored in
  let module Window = Runtime_model_input_tail_window in
  let keeper_name = "handoff-start" in
  let turns = List.init 12 succ in
  let turn_id turn = Printf.sprintf "%s#%d" keeper_name turn in
  let question = Printf.sprintf "question-%d." and answer = Printf.sprintf "answer-%d." in
  let history_turn turn =
    let open Agent_core.Types in
    let id = Printf.sprintf "call-%d" turn in
    [ make_message
        ~metadata:[ Store.canonical_turn_id_metadata_key, `String (turn_id turn) ]
        ~role:User
        [ Text (question turn) ]
    ; make_message ~role:Assistant [ ToolUse { id; name = "read_file"; input = `Assoc [] } ]
    ; make_message
        ~tool_call_id:id
        ~role:Tool
        [ ToolResult
            { tool_use_id = id
            ; content = String.make 12_000 'r'
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; make_message ~role:Assistant [ Text (answer turn) ]
    ]
  in
  let history = List.concat_map history_turn turns in
  let atoms_read = 10 * 3 and messages_read = 10 * 4 in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    List.iter
      (fun turn ->
         match
           Store.commit_turn
             ~keepers_dir
             ~keeper_id:keeper_name
             ~turn_id:(Ids.Turn_id.of_string (turn_id turn))
             ~runtime_kind:Store.Acp_cli
             ~runtime_id:"host-folders.agy"
             ~user_input:(question turn)
             ~input_speaker:None
             ~tool_calls_json:(`List [])
             ~assistant_output:(answer turn)
             ~usage_json:(`Assoc [])
             ~created_at:(float_of_int turn)
             ()
         with
         | Ok (_ : Store.canonical_turn) -> ()
         | Error error -> fail (Store.store_error_to_string error))
      turns;
    let windows = ref [] and starts = ref [] in
    Eio_main.run (fun env ->
      ignore
        (run_turn
           ~env
           ~base_path
           ~keeper_name
           ~script
           ~cwd_marker
           ~lock:false
           ~posture:Runtime_native_tools.Native_none
           ~scenario:"capacity"
           ~initial_messages:history
           ~librarian_front:
             (Keeper_turn_continuity.Covered
                { end_atom = atoms_read; working_state = None })
           ~on_carried_front:(fun _ ~transmitted_bytes:_ ~sends_from ->
             starts := sends_from :: !starts)
           ~on_model_input_window_observation:(fun window -> windows := window :: !windows)
           Turn_switch
         : Runtime_acp_host_folders.close_outcome));
    let prompts = In_channel.with_open_bin (cwd_marker ^ ".prompts") In_channel.input_lines in
    let sends prompt turn =
      ( turn
      , String_util.contains_substring prompt (question turn)
      , String_util.contains_substring prompt (answer turn) )
    in
    (match prompts with
     | [ refused; fresh ] ->
       let kept = [ 10; 11; 12 ] in
       let unread_only = [ 10, false, false; 11, true, true; 12, true, true ] in
       check (list (triple int bool bool)) "the refused start sent the history's unread turns"
         unread_only (List.map (sends refused) kept);
       check (list (triple int bool bool)) "and so does the start from the handoff list"
         unread_only (List.map (sends fresh) kept)
     | prompts -> failf "expected a refused prompt and a fresh one, got %d" (List.length prompts));
    (match !starts with
     | Keeper_request_start.From_handoff_list
       :: Keeper_request_start.From_message { message; rows_before = _ }
       :: _ ->
       check int "the refused start is a place in the history" messages_read message
     | _ -> fail "the fresh start was recorded as a place in the history");
    match !windows with
    | { Window.model_input_front = Front.Handoff_list; transmitted_atoms }
      :: { Window.model_input_front = Front.At_atom { message; digest = _ }; transmitted_atoms = _ }
      :: _ ->
      check int "the fresh start carried both turns" 4 transmitted_atoms;
      check int "the refused window opens on the history's message" messages_read message
    | _ -> fail "the fresh window was recorded as a place in the history")
;;

(* A session may need to shrink its input after the host was admitted.
   The runtime can acquire a personal owner between the two starts. *)
let test_host_recheck host_switch ~before_first () =
  let module Accounts = Runtime_account_access in
  let keeper_name = "owner-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[keeper_name] @@ fun fixture ->
      let open Authz_types in
      let runtime_id = "host-folders.agy" in
      let request = Accounts.Operator_keeper_turn {keeper_name; runtime_id = Some runtime_id} in
      let host = Accounts.authorize_host_for request (Accounts.Acp_client Runtime_acp_driver.Antigravity)
                 |> Result.get_ok in
      let assign_person () =
        let zone = fixture.zone and user_id = fixture.worker_user_id in
        let provider_account_id = Provider_account_id.of_string "fixture-account" |> Result.get_ok in
        (match Authz_provider_account.link zone ~user_id ~provider_account_id
                 ~integration_id:(Integration_id.of_string "claude_code" |> Result.get_ok) with
         | Ok () -> ()
         | Error err -> fail (Authz_provider_account.error_to_string err));
        match Authz_runtime.make zone ~user_id ~provider_account_id
                ~runtime_id:(Runtime_id.of_string runtime_id |> Result.get_ok)
                ~asked:{Authz_runtime_event.model = "claude-sonnet-5"; effort = None; thinking = None}
                ~self_effects:Effect.(Set.of_list [Read_state; Invoke_model; Use_tool])
                ~draw:(fun () -> "grant-fixture-acp") with
        | Ok _ -> ()
        | Error err -> fail (Authz_write.error_detail err)
      in
      if before_first then assign_person ();
      let on_memory_capacity_refusal ~refusal =
        check bool "provider refused the first prompt" true (Keeper_context_overflow.is_size_refusal refusal);
        if not before_first then assign_person ();
        Ok Keeper_memory_delivery_reprojection.Reprojected
      in
      let check_attempt (outcome : Keeper_official_client_attempt.outcome) =
        let writes =
          if Sys.file_exists (cwd_marker ^ ".events") then List.length (events cwd_marker) else 0
        in
        check int "no prompt on a reassigned runtime" (if before_first then 0 else 1) writes;
        (match outcome.result with
         | Error error when Keeper_account_refusal.of_core_error error
             = Some Keeper_account_refusal.Operator_turn_refused -> ()
         | _ -> fail "the attempt did not retain the operator's refusal");
        let dispatch = outcome.Keeper_official_client_attempt.dispatch in
        check bool "do not erase a previous dispatch" true
          (dispatch = if before_first then Keeper_attempt_dispatch.Rejected_before_dispatch
                      else Keeper_attempt_dispatch.Dispatched)
      in
      ignore (run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
        ~posture:Runtime_native_tools.Native_none ~scenario:"capacity" ~host
        ~on_memory_capacity_refusal ~check_attempt host_switch)))
;;

let acp_delivery (outcome : Keeper_official_client_attempt.outcome) =
  expect_answer outcome;
  let result = Result.get_ok outcome.result in
  match (Option.get result.runtime_observation).client_session with
  | Some (Acp_session delivery) -> delivery
  | Some (Claude_code_session _ | Codex_start _ | Codex_resume _) | None ->
    fail "no ACP delivery for the completed answer"
;;

let memory_turn ?driver ?memory_block ~env ~base_path ~keeper_name ~script ~cwd_marker ~scenario
    ?within ~check_attempt marker =
  let assembly = Keeper_context_assembly.assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:None ~blocks:[ Prompt_block_id.Memory_os_recall, marker ]
    |> Keeper_context_assembly.with_memory_block memory_block in
  let hooks =
    { Agent_core.Hooks.empty with before_turn_params = Some (function
        | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
          Agent_core.Hooks.AdjustParams
            { current_params with extra_system_context = assembly.extra_system_context }
        | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _
        | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue) }
  in
  let closed =
    run_turn ?driver ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
      ~posture:Runtime_native_tools.Native_none ~scenario ~hooks ?within
      ~composed_context:(fun () -> Some assembly) ~check_attempt Root_switch
  in
  check string "evicted between hosts" "closed" (outcome_label closed)
;;

(* Compare the host decision with the messages the other process read. A
   new host resumes the same session from the Keeper's settled store. *)
let test_acp_memory_delivery () =
  let module D = Runtime_prompt_delivery in
  let keeper_name = "acp-memory-delivery" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let send marker expected =
        let check_attempt outcome =
          check bool "the completed input owns this decision" true (acp_delivery outcome = expected)
        in
        memory_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~scenario:"resume"
          ~check_attempt marker
      in
      let first = "MEMORY-ORIGINAL" and changed = "MEMORY-REPLACEMENT" in
      send first D.Acp_start;
      send first (D.Acp_resume [ Memory_os_recall, Held ]);
      send changed (D.Acp_resume [ Memory_os_recall, Whole ]);
      match In_channel.with_open_bin (cwd_marker ^ ".prompts") In_channel.input_lines with
      | [ opening; same; next ] ->
        check bool "first memory sent on start" true (String_util.contains_substring opening first);
        check bool "held memory omitted" false (String_util.contains_substring same first);
        check bool "changed memory sent on resume" true (String_util.contains_substring next changed);
        check bool "superseded memory omitted" false (String_util.contains_substring next first)
      | prompts -> failf "expected three prompts, got %d" (List.length prompts)))
;;

(* The peer sends compactions only to a client that negotiated v1 support.
   All counts grow, so no occupancy heuristic can explain these resends. *)
let test_acp_memory_compaction ~driver ~vibe_checkpoint () =
  let module D = Runtime_prompt_delivery in
  let module Store = Keeper_official_client_session_store in
  let keeper_name = "acp-memory-" ^ Runtime_acp_driver.driver_to_string driver in
  let marker = "RECALL-BODY-828f" in
  let memory_id = Keeper_memory_os_types.memory_id_of_claim marker in
  let memory_block : Keeper_context_assembly.memory_block =
    { memory_head = ""; memory_rows = [memory_id, marker]; memory_tail = "" } in
  let summary = "PRIVATE-SUMMARY-1c67" in
  let text = `Assoc [ "type", `String "text"; "text", `String summary ] in
  let update ?(foreign = false) fields =
    let target = if foreign then [ "sessionId", `String "a-different-session" ] else [] in
    `Assoc (("update", `Assoc fields) :: target)
  in
  let status ?foreign ?(patch = []) id value =
    update ?foreign
      ([ "sessionUpdate", `String "compaction_update"
       ; "compactionId", `String id; "status", `String value ] @ patch)
  in
  let chunk id =
    update [ "sessionUpdate", `String "compaction_summary_chunk"
           ; "compactionId", `String id; "content", text ]
  in
  let checkpoint id phase =
    update [ "sessionUpdate", `String "tool_call"; "toolCallId", `String id
           ; "kind", `String "think"; "status", `String phase
           ; "_meta", `Assoc ["checkpoint_kind", `String "compaction"] ]
  in
  let used n =
    update [ "sessionUpdate", `String "usage_update"; "size", `Int 400000; "used", `Int n ]
  in
  let held = D.Acp_resume [ Memory_os_recall, Held ] in
  let whole = D.Acp_resume [ Memory_os_recall, Whole ] in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let host scenario =
        let result = ref None in
        let check_attempt outcome = result := Some outcome in
        let within turn =
          let step ?(replay = []) name frames expected keeps =
            Yojson.Safe.to_file (cwd_marker ^ ".frames")
              (`Assoc [ "session/load", `List replay; "session/prompt", `List frames ]);
            result := None;
            turn ();
            let outcome = Option.get !result in
            check bool (name ^ ": delivery") true (acp_delivery outcome = expected);
            check string (name ^ ": compaction content stays out of the reply") "ANSWER"
              (Agent_core.Types.text_of_content (Result.get_ok outcome.result).response.content);
            let sent = In_channel.with_open_bin (cwd_marker ^ ".prompts") In_channel.input_lines
              |> List.rev |> List.hd in
            check bool (name ^ ": peer received the current body") (expected <> held)
              (String_util.contains_substring sent marker);
            check bool (name ^ ": no summary in the prompt") false
              (String_util.contains_substring sent summary);
            let settled = Option.get outcome.settled_session in
            let frontier = Option.get settled.Store.context_frontier in
            let retains context =
              List.exists (fun (item : Store.held_context) -> item.context = context) frontier.held_context
            in
            check bool (name ^ ": block retained") keeps
              (retains (Store.Context_block Prompt_block_id.Memory_os_recall));
            check bool (name ^ ": row retained") keeps
              (retains (Store.Context_memory_row { memory_id }))
          in
          scenario step
        in
        memory_turn ~driver ~memory_block
          ~env ~base_path ~keeper_name ~script ~cwd_marker ~scenario:"memory"
          ~within ~check_attempt marker
      in
      let after_checkpoint = if vibe_checkpoint then whole else held in
      host (fun step ->
        step "opening" [used 100] D.Acp_start true;
        step "completed even if usage grows"
          [ chunk "a"; status "a" "completed"; used 200; chunk "a" ] held false;
        step "failed, cancelled and foreign"
          [ status "b" "in_progress"; chunk "b"; status "b" "failed"
          ; status ~foreign:true "c" "completed"; status "c" "cancelled" ] whole true;
        step "same completion patched"
          [ status ~patch:["summary", `List [text]] "a" "completed"; chunk "a" ] held true;
        step "separate ids"
          [ chunk "d"; status "e" "in_progress"; status "e" "cancelled" ] held false;
        step "a terminal frame resolves its own id" [status "d" "failed"] whole true;
        step "a future status" [status "f" "_pending"] held false;
        step "completion while refreshing" [status "f" "completed"; used 300] whole false;
        step "stable again" [] whole true;
        step "invalid identity" [update [ "sessionUpdate", `String "compaction_update"
                                        ; "status", `String "completed" ]] held false;
        step "one refresh after the invalid frame" [] whole true;
        step "Vibe's checkpoint id is independent of an ACP compaction id"
          [ checkpoint "a" "in_progress"
          ; update [ "sessionUpdate", `String "tool_call_update"
                   ; "toolCallId", `String "a"; "status", `String "completed" ]
          ; used 400 ] held (not vibe_checkpoint);
        step "the checkpoint belongs to the reporting driver" [] after_checkpoint true);
      host (fun step ->
        step ~replay:[ chunk "a"; status ~patch:["summary", `Null] "a" "completed" ]
          "replay before sending" [] whole true;
        step "replay was covered by the settled prompt" [] held true);
      host (fun step ->
        step ~replay:[checkpoint "replayed" "completed"]
          "a replayed checkpoint is driver-specific" [] after_checkpoint true;
        step "the replayed checkpoint is covered" [] held true)))
;;

(* Each half fits the host's message limit. A settled Keeper would send
   only the second half. A completion during load makes the actual prompt
   include both, after the original size check. *)
let test_compaction_at_client_limit ~reducible () =
  let module Access = Keeper_request_tool_access in
  let keeper_name = if reducible then "acp-replay-fit" else "acp-replay-refused" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let modes = Keeper_tool_approval_mode.shared () in
    let set mode =
      match Keeper_tool_approval_mode.set modes ~base_path ~actor:"fixture" ~keeper_name mode with
      | Ok _ -> ()
      | Error detail -> fail detail
    in
    let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
    Fun.protect ~finally:(fun () -> set previous) @@ fun () ->
    set Keeper_tool_approval_mode.Yolo;
    Eio_main.run (fun env ->
      let half = Runtime_acp_driver.antigravity_message_max_bytes / 2 in
      let body = "MEMORY-REPLAY" ^ String.make half 'm' in
      let send ?fork_history ~replay ~extra ~check_attempt () =
        Yojson.Safe.to_file (cwd_marker ^ ".frames")
          (`Assoc [ "session/load", `List replay; "session/prompt", `List [] ]);
        let issued = ref None in
        let prepare _ =
          let blocks = (Prompt_block_id.Memory_os_recall, body) :: extra () in
          let assembly = Keeper_context_assembly.assemble ~dynamic_context_partition:None
              ~existing_extra_system_context:None ~blocks in
          issued := Some assembly;
          Agent_core.Hooks.AdjustParams { Agent_core.Hooks.default_turn_params with
            extra_system_context = assembly.extra_system_context }
        in
        let hooks = { Agent_core.Hooks.empty with before_turn_params = Some prepare } in
        ignore (run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
          ~posture:Runtime_native_tools.Native_full ~scenario:"memory" ~hooks ?fork_history
          ~composed_context:(fun () -> !issued) ~check_attempt Root_switch)
      in
      send ~replay:[] ~extra:(fun () -> []) ~check_attempt:expect_answer ();
      let fork_history = if reducible then Some (Access.fork_history ()) else None in
      let extra () =
        let attach =
          match fork_history with
          | None -> true
          | Some history ->
            Access.begin_request history;
            let access = Access.create ~offered:[] ~deferred_names:[] ~loader_alive:false
              |> Access.with_fork_history history in
            Access.attach_previous access
        in
        [ Prompt_block_id.Temporal_summary,
          (if attach then "FORK-PRIOR" ^ String.make half 'p' else "FORK-REFERENCE") ]
      in
      let check_attempt (outcome : Keeper_official_client_attempt.outcome) =
        if reducible then expect_answer outcome
        else (
          let refusal =
            match outcome.result with
            | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest
                { reason = Llm_provider.Retry.Attempt_rejected; _ }) as error) -> error
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> fail "the client would truncate the restored prompt"
          in
          check bool "no write began" true (outcome.dispatch = Rejected_before_dispatch);
          check bool "eligible for another runtime" true
            (Keeper_lane_walk.another_may_serve ~dispatch:outcome.dispatch refusal);
          check bool "no native effect fence on an unsent prompt" true
            (outcome.effect_disposition = No_effect_observed);
          check bool "there was no provider response" true (Option.is_none outcome.provider_returned_at))
      in
      let replay = [ `Assoc ["update", `Assoc [ "sessionUpdate", `String "compaction_update"
                                            ; "compactionId", `String "load-pressure"
                                            ; "status", `String "completed" ]] ] in
      send ?fork_history ~replay ~extra ~check_attempt ();
      check bool "the prepared delta got as far as session/load" true
        (List.mem_assoc "session/load" (events cwd_marker));
      match In_channel.with_open_bin (cwd_marker ^ ".prompts") In_channel.input_lines with
      | [ opening ] when not reducible ->
        check bool "only the initial memory went out" true (String_util.contains_substring opening body)
      | [ _; submitted ] when reducible ->
        check bool "full current memory survived reduction" true (String_util.contains_substring submitted body);
        check bool "previous work reached the peer by reference" true
          (String_util.contains_substring submitted "FORK-REFERENCE");
        check bool "no oversized body reached the peer" false
          (String_util.contains_substring submitted "FORK-PRIOR")
      | sent -> failf "unexpected prompts on the wire: %d" (List.length sent)))
;;

let test_recovered_session host_switch () =
  let keeper_name = "recover-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let run check_attempt =
        let closed =
          run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
            ~posture:Runtime_native_tools.Native_none ~scenario:"recover" ~check_attempt host_switch
        in
        check string "evicted between turns" "closed" (outcome_label closed)
      in
      run expect_answer;
      Unix.unlink (cwd_marker ^ ".events");
      run (fun outcome ->
        expect_answer outcome;
        let calls = events cwd_marker in
        check (list string) "resume and load failed before the fresh prompt"
          [ "initialize"; "session/resume"; "session/load"; "session/new"; "session/prompt" ]
          (List.map fst calls);
        check bool "only the successful prompt owns the result time" true
          (List.assoc "session/prompt" calls <= selected_time outcome);
        (match outcome.settled_session with
         | Some { phase = Settled { session_id; _ }; _ } ->
           check string "the new session settled" "fresh" session_id
         | _ -> fail "the fresh session did not settle");
        check bool "a discarded resume cannot report block actions" true
          (acp_delivery outcome = Runtime_prompt_delivery.Acp_start);
        check (option bool) "the prompt ran on a new session" (Some false)
          (Result.get_ok outcome.result).session_resumed)))
;;

(* A review, a walk or a fork continues no session, also one its own name
   left in the store, and leaves that session to the Keeper's next turn. *)
let test_a_sessionless_run_continues_no_session host_switch () =
  let keeper_name = "continues-none-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let calls ?input_source check_attempt =
        let closed =
          run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
            ~posture:Runtime_native_tools.Native_none ~scenario:"recover" ?input_source
            ~check_attempt host_switch
        in
        check string "evicted between turns" "closed" (outcome_label closed);
        let calls = List.map fst (events cwd_marker) in
        Unix.unlink (cwd_marker ^ ".events");
        calls
      in
      let started = [ "initialize"; "session/new"; "session/prompt" ] in
      check (list string) "a Keeper's first turn" started (calls expect_answer);
      check (list string) "a review starts its own session" started
        (calls ~input_source:Keeper_request_source.(Sessionless Completion_review)
           (fun outcome ->
              expect_answer outcome;
              check bool "and settles none" true (Option.is_none outcome.settled_session)));
      check bool "the Keeper's next turn asks for its session" true
        (List.mem "session/resume" (calls expect_answer))))
;;

let asked = "Compare the two reports."

(* A chat request whose first turn settled a session, then waited. [expect] is
   given [continue], which runs the turn that goes on with it; the events from
   then on are that turn's alone. *)
let with_a_waiting_request ~keeper_name ~scenario host_switch expect =
  let require = function Ok value -> value | Error detail -> fail detail in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let run ?official_client_continuation ?official_task_reference check_attempt =
        let closed =
          run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
            ~posture:Runtime_native_tools.Native_none ~scenario
            ?official_client_continuation ?official_task_reference ~check_attempt host_switch
        in
        check string "evicted between turns" "closed" (outcome_label closed)
      in
      let settled : Keeper_official_client_session_store.t option ref = ref None in
      run (fun outcome ->
        expect_answer outcome;
        settled := outcome.settled_session);
      let operation_id =
        Keeper_chat_operation.Operation_id.of_string "acp-continuation" |> require in
      let frame =
        match
          Keeper_semantic_execution.create
            ~id:(Keeper_execution_scope_id.direct_operation operation_id)
            ~input:(`String asked) ~sources:[] ~now:1.
        with
        | Ok execution -> execution.frame
        | Error error -> fail (Keeper_semantic_execution.error_to_string error)
      in
      let original_turn : Keeper_semantic_execution.official_client_checkpoint =
        match !settled with
        | Some
            { phase = Settled { session_id; turn_id }
            ; client_kind
            ; runtime_id
            ; tool_surface_sha256
            ; _
            } -> { client_kind; runtime_id; session_id; turn_id; tool_surface_sha256; frame }
        | Some _ | None -> fail "the first turn settled no session"
      in
      Unix.unlink (cwd_marker ^ ".events");
      expect ~cwd_marker
        ~continue:
          (run ~official_client_continuation:original_turn
             ~official_task_reference:
               (Keeper_official_task_reference.create ~operation_id ~message:asked
                  ~original_turn))))
;;

(* It goes on in the session that holds its conversation. The turn's own
   prompt is a host cue, so the agent gets what the person asked in front of
   it. *)
let test_a_continuation_carries_its_request host_switch () =
  let keeper_name = "continue-" ^ host_switch_name host_switch in
  with_a_waiting_request ~keeper_name ~scenario:"resume" host_switch
    (fun ~cwd_marker ~continue ->
       continue (fun outcome ->
         expect_answer outcome;
         check (option bool) "the request went on in its session" (Some true)
           (Result.get_ok outcome.result).session_resumed);
       check (list string) "no new session was opened"
         [ "initialize"; "session/resume"; "session/prompt" ]
         (List.map fst (events cwd_marker));
       match In_channel.with_open_bin (cwd_marker ^ ".prompts") In_channel.input_lines with
       | [ (_ : string); continued ] ->
         check bool "the agent was given what the person asked" true
           (String_util.contains_substring continued asked)
       | prompts -> failf "expected two prompts, got %d" (List.length prompts))
;;

(* A new session would not hold the conversation the request belongs to, so
   the turn ends without one. *)
let test_a_continuation_starts_no_other_session host_switch () =
  let keeper_name = "no-other-" ^ host_switch_name host_switch in
  with_a_waiting_request ~keeper_name ~scenario:"recover" host_switch
    (fun ~cwd_marker ~continue ->
       continue (fun outcome ->
         match outcome.result with
         | Error error
           when Keeper_official_client_session_refusal.(
                  of_core_error error = Some Gate_continuation_unresumable) -> ()
         | Error error ->
           failf "another refusal: %s" (Agent_core.Error.to_string error)
         | Ok (_ : Runtime_agent.run_result) -> fail "the request went on without its session");
       check (list string) "nothing was asked of another session"
         [ "initialize"; "session/resume"; "session/load" ]
         (List.map fst (events cwd_marker)))
;;

(* A deferred tool stops the host. The agent settles its prompt with a
   429 only when it sees the cancel notification. The selected result
   and its timestamp must both belong to the stop. *)
let test_stop_precedes_cancelled_result () =
  let keeper_name = "stopped-host" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let tool =
        Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
          (fun _ -> Ok { Agent_core.Types.content = "done"; content_blocks = None; _meta = None })
      in
      let on_official_client_tool_boundary ~tool_name =
        Ok (Some (Keeper_official_client_host.Terminal_tool_boundary
                    { tool_name; outcome = Durable_stimulus_deferred }))
      in
      let selected = ref None in
      let check_attempt (outcome : Keeper_official_client_attempt.outcome) =
        match outcome.result with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok { stop_reason = Runtime_agent.Yielded_to_durable_stimulus _; _ } ->
          check bool "the stopped turn settled" true (Option.is_some outcome.settled_session);
          (* A cancel timeout also settles the turn but evicts the
             host. A reply on the wire keeps the isolated folder. *)
          check bool "the cancelled prompt settled on the live host" true
            (exists (read_file cwd_marker));
          check (option (float 0.)) "no quota carried by the stop" None outcome.quota_reset_at;
          selected := Some (selected_time outcome)
        | Ok _ -> fail "lost the host stop"
      in
      let closed =
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
          run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
            ~posture:Runtime_native_tools.Native_none ~scenario:"stop" ~check_attempt
            ~tools:[tool] ~on_official_client_tool_boundary Root_switch)
      in
      check string "the stopped agent was reaped" "closed" (outcome_label closed);
      check bool "eviction removed that host" false (exists (read_file cwd_marker));
      match !selected, events cwd_marker with
      | Some at, [ ("calling", before); ("cancelled", after) ] ->
        check bool "host stop observed before the agent received cancel" true
          (before <= at && at <= after)
      | _ -> fail "missing tool call or prompt cancellation"))
;;

(* A person stops the turn while one of its tools runs. A pooled host runs that tool in its
   own switch, so it does not end with the turn's. The Keeper's next turn can begin as soon
   as this one is over, and by then it must be able to read which call was cut. *)
let test_a_stopped_turn_leaves_word_of_the_call_it_cut host_switch () =
  let module Outbox = Keeper_client_tool_outbox in
  let keeper_name = "stopped-by-a-person-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let running, runs = Eio.Promise.create () in
      let tool =
        Agent_core.Tool.create ~name:"push" ~description:"Push a branch" ~parameters:[] (fun _ ->
          Eio.Promise.resolve runs ();
          (* Slow to stop, so a turn that does not wait for it is over first. *)
          Fun.protect Eio.Fiber.await_cancel ~finally:(fun () ->
            Eio.Cancel.protect (fun () -> Eio.Time.sleep (Eio.Stdenv.clock env) 0.5)))
      in
      let stopped turn =
        (match
           Eio.Switch.run (fun sw ->
             Eio.Fiber.fork ~sw turn;
             Eio.Promise.await running;
             Eio.Switch.fail sw Keeper_registry_types.Operator_interrupt)
         with
         | () -> fail "the turn outlived its stop"
         | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ());
        match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only with
        | Error detail -> fail detail
        | Ok kept ->
          check (list string) "the word opens no turn by itself" [] (Outbox.wake_receipts kept);
          check (list string) "the word is there when the turn is over" [ "push" ]
            (List.filter_map
               (fun receipt_id ->
                  Option.map
                    (fun (call : Outbox.Summary.t) -> call.tool_name)
                    (Outbox.receipt_summary kept ~receipt_id))
               (Outbox.receipt_ids kept))
      in
      ignore
        (Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
           run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock:false
             ~posture:Runtime_native_tools.Native_none ~scenario:"stop" ~tools:[ tool ]
             ~check_attempt:(fun _ -> fail "the stopped turn returned")
             ~within:stopped host_switch)
         : Runtime_acp_host_folders.close_outcome)))
;;

(* 2100-01-01, the reset the mock's "quota" scenario states: ahead of any clock
   this suite runs on, and far past the day a relative wait is kept to. *)
let mock_quota_resets_at = 4102444800.

(* An account that is a mock agent under [driver]. It writes its files at
   [marker] and plays [scenario]. *)
type account =
  { driver : string
  ; marker : string
  ; scenario : string
  }

(* One Keeper turn over an order that asks [accounts] one after the other.
   [check_turn] gets how the turn ended while the runtimes are still loaded. *)
let walk_turn ?on_attempt_effect ~base_path ~keeper_name ~script ~check_turn accounts =
  let config_path = Filename.concat base_path "runtime.toml" in
  Out_channel.with_open_bin config_path (fun output ->
    Printf.fprintf output
      {|[runtime]
default = "main"
[runtime.orders.main]
steps = [%s]
|}
      (String.concat ", "
         (List.map
            (fun { driver; _ } -> Printf.sprintf {|{ service = %S, model = "default" }|} driver)
            accounts));
    List.iter
      (fun { driver; marker; scenario } ->
         Printf.fprintf output
           {|[providers.%s_acp]
protocol = "acp"
driver = %S
command = "python3"
args = [%S, %S, "keep", %S]
[runtime.services.%s.models.default]
max-context = 200000
|}
           driver driver script marker scenario driver)
      accounts);
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  let context = Eio_context.snapshot_state () in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state context;
      Runtime_quota_window.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime;
      List.iter
        (fun { marker; _ } ->
           if exists marker
           then (
             let cwd = read_file marker in
             if exists cwd then Unix.rmdir cwd))
        accounts)
  @@ fun () ->
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.with_test_env
        ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env)
        ~sw
        (fun () ->
           (match Runtime.init_default ~config_path with
            | Ok () -> ()
            | Error detail -> fail detail);
           let turn =
             Keeper_turn_driver.run_named
               ?on_attempt_effect
               ~input_source:(Keeper_request_source.Keeper_history { trace_id = keeper_name })
               ~raw_trace:None
               ~walk_owner:Keeper_walk_owner.One_shot_walk
               ~runtime_id:"main"
               ~keeper_name
               ~base_path
               ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
               ~system_prompt:"System prompt."
               ~goal:"QUESTION"
               ~agent_core_tools:[]
               ~sw
               ~net:(Eio.Stdenv.net env)
               ()
           in
           check string "the eviction" "closed"
             (outcome_label (Keeper_acp_host.evict_keeper ~keeper_name));
           check_turn turn)))
;;

let ended_for_review error =
  match Keeper_internal_error.classify_masc_internal_error error with
  | Some (Keeper_internal_error.Provider_attempt_effect_fenced _) -> true
  | Some _ | None -> false
;;

(* Muse Code 1.5.1 over a spent subscription (2026-12-23): it compacts its own
   context, which leaves nothing outside to review, and then refuses the prompt
   with the moment the quota comes back. The account rests until that moment, so
   the next turn starts on another model. *)
let test_a_dated_quota_refusal_rests_the_account () =
  let keeper_name = "spent-subscription" in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    walk_turn
      ~base_path
      ~keeper_name
      ~script
      ~check_turn:(fun turn ->
        let refusal =
          match turn with
          | Ok _ -> fail "a refused prompt was answered"
          | Error error ->
            let text = Agent_core.Error.to_string error in
            if ended_for_review error
            then failf "the compaction was taken for an effect: %s" text;
            text
        in
        let scope =
          match Runtime.quota_scope_of_runtime_id "muse_code_acp.default" with
          | Some scope -> scope
          | None -> fail "the mock's runtime has no quota scope"
        in
        match Runtime_quota_window.spent ~scope ~now:(Unix.gettimeofday ()) with
        | Some { rest = Reset_stated at; _ } ->
          check (float 0.) "the account rests until the stated moment" mock_quota_resets_at at
        | Some { rest = Observed_until _; _ } -> failf "the stated moment was lost: %s" refusal
        | None -> failf "the refusal rested nothing: %s" refusal)
      [ { driver = "muse_code"; marker = cwd_marker; scenario = "quota" } ])
;;

(* The first model reports one call of its own and then gives no answer, for no
   reason masc can type. When the call was work on its own session, such as a
   compaction or its to-do list, nothing reached outside and the turn asks the
   next model. When nothing says what the call was, asking again could repeat
   it. *)
let test_the_model_after_a_call_of_the_first ~driver ~scenario ~next ~asks_next () =
  let keeper_name = "after-" ^ scenario in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    let next_marker = cwd_marker ^ ".next" in
    let observed = ref [] in
    walk_turn
      ~on_attempt_effect:(fun reading -> observed := reading :: !observed)
      ~base_path
      ~keeper_name
      ~script
      ~check_turn:(fun turn ->
        check bool "the first model was asked" true (exists (cwd_marker ^ ".prompts"));
        check bool "the next model was asked" asks_next (exists (next_marker ^ ".prompts"));
        check int "one reading for each returning candidate"
          (if asks_next then 2 else 1) (List.length !observed);
        check bool "only the unexplained call poses a repeat risk" (not asks_next)
          (List.mem Keeper_provider_attempt_effect.Effect_attempted !observed);
        match turn, asks_next with
        | Ok _, true -> ()
        | Ok _, false -> fail "a model answered after a call that nothing explains"
        | Error error, true ->
          failf "the next model did not answer: %s" (Agent_core.Error.to_string error)
        | Error error, false ->
          check bool
            ("the turn ends for review: " ^ Agent_core.Error.to_string error)
            true (ended_for_review error))
      [ { driver; marker = cwd_marker; scenario }
      ; { driver = next; marker = next_marker; scenario = "answer" }
      ])
;;

let () =
  run
    "keeper_acp_host_folders"
    (List.map
       (fun host_switch ->
          ( host_switch_name host_switch
          , [ test_case "an isolated host's folder goes with the host" `Quick
                (test_an_isolated_host_folder_goes_with_the_host host_switch)
            ; test_case "an isolated host's folder left is named" `Quick
                (test_an_isolated_host_folder_left_is_named host_switch)
            ; test_case "a sessionless run saves in a home of its own" `Quick
                (test_a_sessionless_run_saves_in_a_home_of_its_own host_switch)
            ; test_case "only a Keeper's turn keeps its Muse Code home" `Quick
                (test_only_a_keepers_turn_keeps_its_muse_home host_switch)
            ; test_case "only a Keeper's turn keeps its Antigravity folder" `Quick
                (test_only_a_keepers_turn_keeps_its_antigravity_folder host_switch)
            ; test_case "a sessionless run continues no session" `Quick
                (test_a_sessionless_run_continues_no_session host_switch)
            ; test_case "the Keeper's folder stays" `Quick
                (test_the_keepers_folder_stays host_switch)
            ; test_case "the next Muse Code host runs in the same folder" `Quick
                (test_the_next_muse_host_runs_in_the_same_folder host_switch)
            ; test_case "a Muse Code host starts at the runtime's effort" `Quick
                (test_a_muse_host_starts_at_the_runtimes_effort host_switch)
            ; test_case "initialize refusal precedes eviction" `Quick
                (test_setup_refusal host_switch "initialize")
            ; test_case "session refusal precedes eviction" `Quick
                (test_setup_refusal host_switch "session/new")
            ; test_case "recheck fork before session guidance" `Quick
                (test_fork_admission host_switch false)
            ; test_case "recheck fork after opening the session" `Quick
                (test_fork_admission host_switch true)
            ; test_case "capacity refusal keeps the current result" `Quick
                (test_capacity host_switch ~sessionless:false Overflow)
            ; test_case "sessionless refusals cannot replay" `Quick
                (test_capacity host_switch ~sessionless:true Overflow)
            ; test_case "a clean 413 retries with a reference" `Quick
                (test_capacity host_switch ~sessionless:false Body)
            ; test_case "no retry after text followed by 413" `Quick
                (test_capacity host_switch ~sessionless:false After_output)
            ; test_case "local framing drops only prior before sending" `Quick
                (test_capacity host_switch ~sessionless:false Local_limit)
            ; test_case "sessionless local limit never sends" `Quick
                (test_capacity host_switch ~sessionless:true Local_limit)
            ; test_case "operator runtime changes before the first ACP send" `Quick
                (test_host_recheck host_switch ~before_first:true)
            ; test_case "operator runtime changes after capacity refusal" `Quick
                (test_host_recheck host_switch ~before_first:false)
            ; test_case "fresh prompt replaces resume and load errors" `Quick
                (test_recovered_session host_switch)
            ; test_case "a continuation carries what the person asked" `Quick
                (test_a_continuation_carries_its_request host_switch)
            ; test_case "a continuation starts no other session" `Quick
                (test_a_continuation_starts_no_other_session host_switch)
            ; test_case "a stopped turn leaves word of the call it cut" `Quick
                (test_a_stopped_turn_leaves_word_of_the_call_it_cut host_switch)
            ] ))
       [ Root_switch; Turn_switch ]
     @ [ "made folders"
         , [ test_case "a walk up from one ends at masc's own" `Quick
               test_a_walk_up_from_a_made_folder_ends_at_our_own
           ; test_case "a program with our temporary folder works in the same one" `Quick
               test_a_program_with_our_temporary_folder_works_in_the_same_one
           ; test_case "Muse Code's folder in a repository of the operator's" `Quick
               test_muse_codes_folder_in_a_repository_of_the_operators
           ] ]
     @ [ "declared folders"
         , [ test_case "declared folders stay out of private folders" `Quick
               test_declared_folders_stay_out_of_private_folders
           ] ]
     @ [ "an Antigravity folder"
         , [ test_case "the earlier host ends before the next one starts" `Quick
               (test_an_antigravity_start_that_fails
                  ~earlier:Runtime_acp_driver.Antigravity
                  ~earlier_stays:false)
           ; test_case "a host of another client outlives a start that fails" `Quick
               (test_an_antigravity_start_that_fails
                  ~earlier:Runtime_acp_driver.Mistral_vibe
                  ~earlier_stays:true)
           ; test_case "a replaced host leaves the files of the next" `Quick
               test_a_replaced_host_leaves_the_files_of_the_next
           ; test_case "a link to another folder is refused and left" `Quick
               test_a_linked_antigravity_folder_is_refused_and_left
           ] ]
     @ [ "memory delivery",
           [ test_case "the final input agrees with the ACP peer" `Quick test_acp_memory_delivery
           ; test_case "Antigravity uses standard compaction and ignores Vibe checkpoints" `Quick
               (test_acp_memory_compaction ~driver:Antigravity ~vibe_checkpoint:false)
           ; test_case "Vibe checkpoints and standard compactions invalidate recall independently" `Quick
               (test_acp_memory_compaction ~driver:Mistral_vibe ~vibe_checkpoint:true)
           ; test_case "a local refresh refusal leaves the next runtime eligible" `Quick
               (test_compaction_at_client_limit ~reducible:false)
           ; test_case "after a refresh the prior fork can still move to a reference" `Quick
               (test_compaction_at_client_limit ~reducible:true) ]
       ; "a Muse Code home"
         , [ test_case "a turn resumes in a home without unnamed sessions" `Quick
               (test_muse_resume_cleanup ~saved:true)
           ; test_case "a missing resume folder preserves the whole home" `Quick
               (test_muse_resume_cleanup ~saved:false)
           ; test_case "a live host keeps its home" `Quick test_a_live_muse_host_keeps_its_home
           ; test_case "an unreadable binding keeps every session" `Quick
               (test_an_unreadable_binding_keeps_every_muse_session (fun path ->
                 Out_channel.with_open_bin path (fun output -> output_string output "{}")))
           ; test_case "a broken primary link keeps every session" `Quick
               (test_an_unreadable_binding_keeps_every_muse_session leave_broken_link)
           ; test_case "a broken retained link keeps every session" `Quick
               (test_an_unreadable_binding_keeps_every_muse_session leave_broken_retained_link)
           ; test_case "a host that is still ending keeps its home" `Quick
               test_a_muse_host_that_is_still_ending_keeps_its_home
           ] ]
     @ [ "handoff list"
         , [ test_case "a fresh start sends every turn Memory has not read" `Quick
               test_a_fresh_start_sends_every_turn_memory_has_not_read
           ] ]
     @ [ "quota"
         , [ test_case "a dated refusal rests the account until its reset" `Quick
               test_a_dated_quota_refusal_rests_the_account
           ] ]
     @ [ "the client's own calls"
         , [ test_case "Muse Code's compaction lets the next model answer" `Quick
               (test_the_model_after_a_call_of_the_first ~driver:"muse_code"
                  ~scenario:"muse-compaction" ~next:"mistral_vibe" ~asks_next:true)
           ; test_case "Mistral Vibe's compaction lets the next model answer" `Quick
               (test_the_model_after_a_call_of_the_first ~driver:"mistral_vibe"
                  ~scenario:"vibe-compaction" ~next:"muse_code" ~asks_next:true)
           ; test_case "Mistral Vibe's to-do list lets the next model answer" `Quick
               (test_the_model_after_a_call_of_the_first ~driver:"mistral_vibe"
                  ~scenario:"vibe-todo" ~next:"muse_code" ~asks_next:true)
           ; test_case "a call nothing explains ends the turn" `Quick
               (test_the_model_after_a_call_of_the_first ~driver:"muse_code"
                  ~scenario:"muse-unexplained" ~next:"mistral_vibe" ~asks_next:false)
           ] ]
     @ [ "writer", [test_case "cancel during input admission" `Quick test_cancelled_admission]
       ; "a call", [ test_case "a withdrawn call opens no block" `Quick
                       test_a_withdrawn_call_opens_no_block ]
       ; "stop", [ test_case "a late 429 cannot replace the host stop" `Quick
                     test_stop_precedes_cancelled_result ] ])
;;
