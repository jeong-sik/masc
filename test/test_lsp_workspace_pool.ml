open Alcotest

let temp_dir prefix =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fs_compat.realpath_lenient path
;;

let touch path =
  Fs_compat.mkdir_p (Filename.dirname path);
  let oc = open_out path in
  close_out oc
;;

let with_path path f =
  let prior = Sys.getenv_opt "PATH" in
  Unix.putenv "PATH" path;
  Fun.protect
    ~finally:(fun () ->
      match prior with
      | Some value -> Unix.putenv "PATH" value
      | None -> Unix.putenv "PATH" "")
    f
;;

(* --- where a language server gets rooted ------------------------------- *)

let test_root_is_the_clone_not_the_sandbox () =
  (* A Keeper's sandbox holds its clones under repos/<id>/. Rooting a language
     server at the sandbox root puts it one level above every project in it. *)
  let sandbox = temp_dir "masc-sandbox" in
  let clone = Filename.concat sandbox "repos/some-repo" in
  touch (Filename.concat clone "dune-project");
  let file = Filename.concat clone "lib/thing.ml" in
  touch file;
  match Lsp_project_root.resolve ~language:Lsp_process_manager.Ocaml ~file ~boundary:sandbox with
  | Lsp_project_root.Project_root root -> check string "rooted at the clone" clone root
  | Lsp_project_root.No_project_root _ -> fail "found no root"
  | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox"
;;

let test_root_is_the_nearest_marker () =
  let sandbox = temp_dir "masc-sandbox" in
  touch (Filename.concat sandbox "dune-project");
  let inner = Filename.concat sandbox "vendor/dep" in
  touch (Filename.concat inner "dune-project");
  let file = Filename.concat inner "src/dep.ml" in
  touch file;
  match Lsp_project_root.resolve ~language:Lsp_process_manager.Ocaml ~file ~boundary:sandbox with
  | Lsp_project_root.Project_root root -> check string "nearest wins" inner root
  | Lsp_project_root.No_project_root _ -> fail "found no root"
  | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox"
;;

let test_no_marker_is_not_the_boundary () =
  (* Answering the sandbox root here would start a server that indexes a
     directory of unrelated clones and answers every question badly. *)
  let sandbox = temp_dir "masc-sandbox" in
  let file = Filename.concat sandbox "loose/script.ml" in
  touch file;
  match Lsp_project_root.resolve ~language:Lsp_process_manager.Ocaml ~file ~boundary:sandbox with
  | Lsp_project_root.No_project_root { markers; _ } ->
    check bool "names the markers it looked for" true (List.mem "dune-project" markers)
  | Lsp_project_root.Project_root root -> failf "rooted at %s with no marker anywhere" root
  | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox"
;;

let test_marker_above_the_boundary_is_not_reached () =
  let outer = temp_dir "masc-outer" in
  touch (Filename.concat outer "dune-project");
  let sandbox = Filename.concat outer "sandbox" in
  let file = Filename.concat sandbox "a.ml" in
  touch file;
  match Lsp_project_root.resolve ~language:Lsp_process_manager.Ocaml ~file ~boundary:sandbox with
  | Lsp_project_root.No_project_root _ -> ()
  | Lsp_project_root.Project_root root -> failf "walked past the boundary to %s" root
  | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox"
;;

let test_file_outside_the_boundary_says_so () =
  let sandbox = temp_dir "masc-sandbox" in
  let elsewhere = temp_dir "masc-elsewhere" in
  let file = Filename.concat elsewhere "a.ml" in
  touch file;
  match Lsp_project_root.resolve ~language:Lsp_process_manager.Ocaml ~file ~boundary:sandbox with
  | Lsp_project_root.Outside_boundary { boundary; _ } ->
    check string "names the boundary" sandbox boundary
  | Lsp_project_root.Project_root root -> failf "answered %s for a file outside" root
  | Lsp_project_root.No_project_root _ -> fail "read it as a rootless file inside"
;;

let test_markers_cover_every_language () =
  (* The variant makes this exhaustive at compile time; the assertion is that
     no language was given an empty marker list to satisfy the compiler. *)
  List.iter
    (fun language ->
      let lang_id = Lsp_process_manager.lang_id_of_language language in
      check
        bool
        (Printf.sprintf "%s has a root marker" lang_id)
        true
        (Lsp_process_manager.root_markers_of_language language <> []);
      check
        bool
        (Printf.sprintf "%s has a command" lang_id)
        true
        (fst (Lsp_process_manager.command_of_language language) <> ""))
    Lsp_process_manager.all_languages
;;

(* RFC keeper-lsp-runs-inside-the-sandbox D8: a language with no project file
   of its own is rooted at its checkout, not at the Keeper root above every
   clone. [.git] is a directory in a clone and a file in a git worktree. *)
let checkout_rooted_languages =
  Lsp_process_manager.[ Bash, "run.sh"; Json, "data.json"; Yaml, "config.yaml"; Csharp, "App.cs"; Markdown, "README.md" ]

let resolved_root ~language ~file ~boundary =
  touch file;
  match Lsp_project_root.resolve ~language ~file ~boundary with
  | Lsp_project_root.Project_root root -> Some root
  | Lsp_project_root.No_project_root _ -> None
  | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox"
;;

let test_a_language_without_a_project_file_is_rooted_at_its_checkout () =
  let sandbox = temp_dir "masc-sandbox" in
  let clone = Filename.concat sandbox "repos/clone" in
  Fs_compat.mkdir_p (Filename.concat clone ".git");
  let worktree = Filename.concat sandbox "repos/clone-worktree" in
  touch (Filename.concat worktree ".git");
  List.iter
    (fun (language, name) ->
      let lang_id = Lsp_process_manager.lang_id_of_language language in
      List.iter
        (fun (kind, checkout) ->
          check
            (option string)
            (Printf.sprintf "%s in a %s is rooted at it" lang_id kind)
            (Some checkout)
            (resolved_root ~language ~file:(Filename.concat checkout ("docs/deep/" ^ name)) ~boundary:sandbox))
        [ "clone", clone; "git worktree", worktree ])
    checkout_rooted_languages
;;

let test_a_file_outside_every_checkout_has_no_root () =
  (* Rooting it at the Keeper root would give its server every clone at
     once, so it is refused like a Python file with no project. *)
  let sandbox = temp_dir "masc-sandbox" in
  Fs_compat.mkdir_p (Filename.concat sandbox "repos/clone/.git");
  List.iter
    (fun (language, name) ->
      let file = Filename.concat sandbox ("deploy/" ^ name) in
      touch file;
      match Lsp_project_root.resolve ~language ~file ~boundary:sandbox with
      | Lsp_project_root.No_project_root { markers; _ } ->
        check (list string) "names the checkout marker" [ ".git" ] markers
      | Lsp_project_root.Project_root root -> failf "rooted %s at %s with no checkout above it" name root
      | Lsp_project_root.Outside_boundary _ -> fail "called the file outside the sandbox")
    checkout_rooted_languages
;;

let test_python_is_rooted_at_its_project_or_else_its_checkout () =
  let sandbox = temp_dir "masc-sandbox" in
  let clone = Filename.concat sandbox "repos/clone" in
  Fs_compat.mkdir_p (Filename.concat clone ".git");
  let language = Lsp_process_manager.Python in
  check
    (option string)
    "a checkout with no Python project file is the root"
    (Some clone)
    (resolved_root ~language ~file:(Filename.concat clone "scripts/tool.py") ~boundary:sandbox);
  let package = Filename.concat clone "packages/svc" in
  touch (Filename.concat package "pyproject.toml");
  check
    (option string)
    "a nearer pyproject.toml wins over the checkout"
    (Some package)
    (resolved_root ~language ~file:(Filename.concat package "svc/main.py") ~boundary:sandbox);
  check
    (option string)
    "a Python file with neither is refused"
    None
    (resolved_root ~language ~file:(Filename.concat sandbox "loose/tool.py") ~boundary:sandbox)
;;

(* --- what the pool answers when there is no server --------------------- *)

let test_missing_command_is_not_an_empty_answer () =
  Eio_main.run (fun env ->
    Lsp_workspace_pool.with_pool
      ~clock:(Eio.Stdenv.clock env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~servers:Lsp_process_manager.command_of_language
      (fun pool ->
      let workspace_root = temp_dir "masc-ws" in
      with_path "" (fun () ->
        match
          Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Ocaml ~workspace_root
        with
        | Error (Lsp_workspace_pool.Server_unavailable { lang_id; command }) ->
          check string "names the language" "ocaml" lang_id;
          check string "names the command a host would install" "ocamllsp" command
        | Error (Lsp_workspace_pool.Server_failed { failure; _ }) ->
          failf "collapsed a missing command into a failure: %a"
            Lsp_workspace_pool.pp_failure failure
        | Ok _ -> fail "started a server with an empty PATH")))
;;

(* --- one server per workspace, against a real ocamllsp ------------------ *)

let ocamllsp_present () = Executable_path.path_has_executable "ocamllsp"

let ocaml_workspace prefix =
  let root = temp_dir prefix in
  touch (Filename.concat root "dune-project");
  root
;;

let test_two_roots_do_not_share_a_server () =
  Eio_main.run (fun env ->
    Lsp_workspace_pool.with_pool
      ~clock:(Eio.Stdenv.clock env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~servers:Lsp_process_manager.command_of_language
      (fun pool ->
      let ensure workspace_root =
        match
          Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Ocaml ~workspace_root
        with
        | Ok proc -> proc
        | Error err -> failf "%a" Lsp_workspace_pool.pp_error err
      in
      let a = ocaml_workspace "masc-ws-a" in
      let b = ocaml_workspace "masc-ws-b" in
      let first = ensure a in
      let second = ensure b in
      let again = ensure a in
      (* Asserted on the records the pool hands back, not on a log line.
         [start_locked] is the only place a record is made and it always
         spawns, so two distinct records are two children — and Eio does not
         expose a pid to check that more directly. *)
      check
        bool
        "the same root is the same server"
        true
        (first == again);
      check
        bool
        "a different root is a different server"
        true
        (first != second)))
;;

let real_server_cases =
  if ocamllsp_present ()
  then
    [ test_case "two roots do not share a server" `Slow test_two_roots_do_not_share_a_server ]
  else (
    print_endline
      "[lsp_workspace_pool] ocamllsp is not on PATH - skipping the case that needs one";
    [])
;;

(* A controlled server, not a timer: proof/check answers only after didOpen
   and wrong-owner diagnostics have been sent. The test then explicitly
   releases the matching analysis observation. *)
let analysis_server = {py|
import json, signal, sys
from pathlib import Path
from urllib.parse import unquote, urlsplit
active = None
last = None
checks = []
versions = []
closes = []
references = []
hold_references = False
held_references = []
process_ids = []
reference_checks = []
# Answers the client sent to this server's own requests, keyed by the
# serialized id so 7 and "7" stay apart.
replies = {}
awaiting_replies = None
def send(value):
    body = json.dumps(dict(jsonrpc='2.0', **value)).encode()
    sys.stdout.buffer.write(('Content-Length: %d\r\n\r\n' % len(body)).encode() + body)
    sys.stdout.buffer.flush()
def state():
    return dict(versions=versions, closes=closes, references=references, process_ids=process_ids)
def answer(ident):
    send(dict(id=ident, result=state()))
def diagnostics(uri, version):
    params = dict(uri=uri, diagnostics=[])
    if version is not None: params['version'] = version
    send(dict(method='textDocument/publishDiagnostics', params=params))
while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line == b'\r\n': break
        key, value = line.decode().split(':', 1)
        headers[key.lower()] = value.strip()
    msg = json.loads(sys.stdin.buffer.read(int(headers['content-length'])))
    if 'method' not in msg:
        replies[json.dumps(msg.get('id'))] = msg
        if awaiting_replies is not None:
            original, asked = awaiting_replies
            if all(json.dumps(ident) in replies for ident in asked):
                awaiting_replies = None
                send(dict(id=original, result=[replies[json.dumps(ident)] for ident in asked]))
        continue
    method = msg.get('method')
    params = msg.get('params') or {}
    if method == 'initialize':
        process_ids.append(params['processId'] if 'processId' in params else 'absent')
        send(dict(id=msg['id'], result=dict(capabilities={})))
    elif method == 'textDocument/didOpen':
        active = dict(params['textDocument'], analyzed=False)
        last = active
        versions.append(active['version'])
        diagnostics(active['uri'] + '/other.py', active['version'])
        diagnostics(active['uri'], active['version'] - 1)
        diagnostics(active['uri'], None)
        waiting = []
        for ident, opened in checks:
            if len(versions) >= opened: answer(ident)
            else: waiting.append((ident, opened))
        checks = waiting
    elif method == 'proof/check':
        opened = params.get('after_open', 0)
        if active is None or len(versions) < opened: checks.append((msg['id'], opened))
        else: answer(msg['id'])
    elif method == 'proof/state': answer(msg['id'])
    elif method == 'proof/payload': answer(msg['id'])
    elif method == 'proof/awaitReference':
        if references: answer(msg['id'])
        else: reference_checks.append(msg['id'])
    elif method == 'proof/holdReferences': hold_references = True
    elif method == 'proof/releaseReferences':
        for value in held_references: send(value)
        held_references.clear()
    elif method == 'proof/blockInput':
        signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGUSR1})
        answer(msg['id'])
        signal.sigwait({signal.SIGUSR1})
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGUSR1})
    elif method == 'proof/analyzed':
        if active is not None: active['analyzed'] = True
        # Real Pyright normalizes the URI it received before publishing. Also
        # encode a path character differently so equality of wire strings
        # cannot accidentally stand in for local document identity.
        if last is not None:
            uri = Path(unquote(urlsplit(last['uri']).path)).as_uri().replace('phrase', '%70hrase')
            diagnostics(uri, last['version'])
    elif method == 'proof/crash': sys.exit(0)
    elif method == 'proof/refuse':
        send(dict(id=msg['id'], error=dict(code=-32803, message='refused on purpose')))
    elif method == 'textDocument/references':
        references.append(dict(version=active['version'], params=params))
        lines = [0, 1] if active['analyzed'] else [0]
        value = dict(id=msg['id'], result=[dict(uri=active['uri'], range=dict(
            start=dict(line=line, character=0), end=dict(line=line, character=1))) for line in lines])
        if hold_references: held_references.append(value)
        else: send(value)
        for ident in reference_checks: answer(ident)
        reference_checks.clear()
    elif method == 'textDocument/didClose':
        closes.append(active['version'])
        active = None
    elif method == 'proof/collide':
        # The server's own request reuses the id of the client request it
        # answers right after.
        send(dict(id=msg['id'], method='workspace/configuration',
                  params=dict(items=[dict(section='python')])))
        send(dict(id=msg['id'], result='collide-answer'))
    elif method == 'proof/serverRequests':
        # Like a server that reads its settings before it answers: the client
        # request waits until every request below has its own answer.
        asked = [
            ('configuration', 'workspace/configuration',
             dict(items=[dict(section='python'), dict(scopeUri='file:///w', section='python.analysis')])),
            ('register', 'client/registerCapability',
             dict(registrations=[dict(id='watch', method='workspace/didChangeWatchedFiles',
                                      registerOptions=dict(watchers=[]))])),
            ('unregister', 'client/unregisterCapability',
             dict(unregisterations=[dict(id='watch', method='workspace/didChangeWatchedFiles')])),
            ('progress', 'window/workDoneProgress/create', dict(token='indexing')),
            ('choice', 'window/showMessageRequest',
             dict(type=3, message='Reload?', actions=[dict(title='Reload')])),
            (1000000 + msg['id'], 'proof/unknownServerRequest', None),
            ('bad-configuration', 'workspace/configuration', dict()),
        ]
        awaiting_replies = (msg['id'], [ident for ident, _, _ in asked])
        for ident, name, request_params in asked:
            request = dict(id=ident, method=name)
            if request_params is not None: request['params'] = request_params
            send(request)
    elif method == 'shutdown': send(dict(id=msg['id'], result=None))
    elif method == 'exit': sys.exit(0)
|py}

let with_analysis_server f =
  let root=temp_dir "masc-lsp-analysis" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let script=Filename.concat root "server.py" in
    let path=Filename.concat root "phrase.py" in
    Out_channel.with_open_bin script (fun channel -> output_string channel analysis_server);
    Out_channel.with_open_bin path (fun channel -> output_string channel "phrase = 1\nprint(phrase)\n");
    Eio_main.run (fun env ->
      Lsp_workspace_pool.with_pool ~clock:(Eio.Stdenv.clock env)
        ~proc_mgr:(Eio.Stdenv.process_mgr env)
        ~servers:(fun _ -> "python3",["python3";script])
        (fun pool -> Eio.Switch.run (fun sw -> f sw pool root path))))
;;

let pool_result = function
  | Ok value -> value
  | Error error -> failf "%a" Lsp_workspace_pool.pp_error error
;;
let analysis_control ?(after_open=0) pool root method_ =
  Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
    ~workspace_root:root ~method_ ~params:(`Assoc ["after_open",`Int after_open]) |> pool_result
;;
let release_analysis pool root =
  Lsp_workspace_pool.notify pool ~language:Lsp_process_manager.Python
    ~workspace_root:root ~method_:"proof/analyzed" ~params:(`Assoc []) |> pool_result
;;
let reference_query pool root path =
  match Lsp_questions.host_document ~path with
  | Error reason -> fail reason
  | Ok document ->
    Lsp_questions.ask pool ~language:Lsp_process_manager.Python ~workspace_root:root
      ~document ~request:(Lsp_questions.At { question = References; line = 1; character = 6 })
;;
let reference_answer promise = match Eio.Promise.await promise with
  | Ok (Ok (Lsp_questions.Locations locations)) -> locations
  | Ok (Ok (Hover_text _ | Symbols _)) -> fail "expected references"
  | Ok (Error error) -> failf "%a" Lsp_questions.pp_error error
  | Error exn -> raise exn
;;
let count_field name state = Yojson.Safe.Util.(state |> member name |> to_list |> List.length)

let test_versioned_analysis_and_cancel () = with_analysis_server (fun sw pool root path ->
  let read expected_calls =
    let query=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool root path) in
    let state=analysis_control pool root "proof/check" in
    check int "wrong URI, previous version and unversioned diagnostics cannot start references"
      expected_calls (count_field "references" state);
    release_analysis pool root;
    let locations=reference_answer query in
    check (list int) "one prepared question returns both original locations" [0;1]
      (List.map (fun (location:Lsp_questions.location) -> location.line) locations)
  in
  read 0;
  let cancellation,resolve=Eio.Promise.create () in
  let cancelled=Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun context ->
      Eio.Promise.resolve resolve context;
      reference_query pool root path)) in
  let context=Eio.Promise.await cancellation in
  let state=analysis_control pool root "proof/check" in
  check int "waiting analysis never sends an optimistic reference query" 1
    (count_field "references" state);
  Eio.Cancel.cancel context Exit;
  check bool "read cancellation propagates" true
    (match Eio.Promise.await cancelled with
     | Error (Eio.Cancel.Cancelled _) -> true
     | Error _ | Ok _ -> false);
  release_analysis pool root;
  read 1;
  let state=analysis_control pool root "proof/state" in
  check int "one query per successfully prepared read" 2 (count_field "references" state);
  check int "success and cancellation close every opened document" 3 (count_field "closes" state);
  let versions=Yojson.Safe.Util.(state |> member "versions" |> to_list |> List.map to_int) in
  check bool "fresh versions cannot borrow a cancelled or earlier analysis" true
    (match versions with [first;cancelled;last] -> first<cancelled && cancelled<last | _ -> false))
;;

let test_analysis_process_exit () = with_analysis_server (fun sw pool root path ->
  let query=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool root path) in
  ignore (analysis_control pool root "proof/check");
  Lsp_workspace_pool.notify pool ~language:Lsp_process_manager.Python ~workspace_root:root
    ~method_:"proof/crash" ~params:(`Assoc []) |> pool_result;
  check bool "an exited server fails the waiting read as its output ending" true
    (match Eio.Promise.await query with
     | Ok (Error (Lsp_questions.Server (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.Server_output_ended; _ }))) -> true
     | Ok (Error (Lsp_questions.Server (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                    | Server_write_failed _ | Server_disconnected _ | Server_answered_error _); _ }
                 | Lsp_workspace_pool.Server_unavailable _)
                 | Unparsed_answer _) | Ok _)
     | Error _ -> false))
;;

(* A JSON-RPC error answer is an answer: the server is still there, so the
   failure names the answer and the next question goes to the same process. *)
let test_error_answer_is_not_a_disconnect () = with_analysis_server (fun _sw pool root _path ->
  let before=Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Python
      ~workspace_root:root |> pool_result in
  check bool "an error answer is reported as the server's answer" true
    (match Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
             ~workspace_root:root ~method_:"proof/refuse" ~params:(`Assoc []) with
     | Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.Server_answered_error _; _ }) -> true
     | Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                    | Server_output_ended | Server_write_failed _ | Server_disconnected _); _ }
             | Lsp_workspace_pool.Server_unavailable _)
     | Ok _ -> false);
  ignore (analysis_control pool root "proof/state");
  let after=Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Python
      ~workspace_root:root |> pool_result in
  check bool "the server that answered with an error keeps serving" true (before == after))
;;

(* A borrowed process runs where its lender put it; here the lender is the
   test, holding the pipes the way a sandbox stdio session holds its flows.
   The pool must give the flows back -- reader stopped, nothing closed --
   while the lender still holds both open. A reader that waited for end of
   stdout would hang [with_borrowed] until the deadline below. A pool that
   closed a flow would fail the second lend: Eio ignores the lender's own
   later close of an already closed flow, so only using them again shows it. *)
let borrowed_return_deadline_sec = 10.0

let with_lent_server root f =
  let script=Filename.concat root "server.py" in
  Out_channel.with_open_bin script (fun channel -> output_string channel analysis_server);
  Eio_main.run (fun env ->
    let clock=Eio.Stdenv.clock env in
    let mgr=Eio.Stdenv.process_mgr env in
    Eio.Switch.run (fun sw ->
      let stdin_r,stdin_w=Eio.Process.pipe ~sw mgr in
      let stdout_r,stdout_w=Eio.Process.pipe ~sw mgr in
      let child=Eio.Process.spawn ~sw mgr ~stdin:stdin_r ~stdout:stdout_w ["python3";script] in
      Eio.Flow.close stdin_r;
      Eio.Flow.close stdout_w;
      let lend g = Eio.Time.with_timeout_exn clock borrowed_return_deadline_sec (fun () ->
        Lsp_workspace_pool.with_borrowed ~clock ~language:Lsp_process_manager.Python
          ~workspace_root:root
          ~to_server:(stdin_w :> Eio.Flow.sink_ty Eio.Std.r)
          ~from_server:(stdout_r :> Eio.Flow.source_ty Eio.Std.r) g) in
      f ~lend;
      Eio.Flow.close stdin_w;
      Eio.Flow.close stdout_r;
      Eio.Process.await child))

let output_ended = function
  | Error (Lsp_workspace_pool.Server_failed { failure = Lsp_workspace_pool.Server_output_ended; _ }) ->
    true
  | Error (Lsp_workspace_pool.Server_failed
      { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                 | Server_write_failed _ | Server_disconnected _
                                 | Server_answered_error _); _ }
          | Lsp_workspace_pool.Server_unavailable _)
  | Ok _ -> false

let test_borrowed_session () =
  let root=temp_dir "masc-lsp-borrowed" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let status = with_lent_server root (fun ~lend ->
      let returned=lend (fun pool ->
        let other=Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Python
            ~workspace_root:(Filename.concat root "other") in
        check bool "a pool over a borrowed session starts no server of its own" true
          (match other with
           | Error (Lsp_workspace_pool.Server_failed
               { failure = Lsp_workspace_pool.Server_disconnected _; _ }) -> true
           | Error (Lsp_workspace_pool.Server_failed
               { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                          | Server_output_ended | Server_write_failed _
                                          | Server_answered_error _); _ }
                   | Lsp_workspace_pool.Server_unavailable _)
           | Ok _ -> false);
        analysis_control pool root "proof/state") in
      (match returned with
       | Ok _state -> ()
       | Error error -> failf "first lend: %a" Lsp_workspace_pool.pp_error error);
      match lend (fun pool -> analysis_control pool root "proof/state") with
      | Error error -> failf "the flows did not survive the first lend: %a" Lsp_workspace_pool.pp_error error
      | Ok state ->
        check bool "initialize sends processId null, once per lend" true
          (Yojson.Safe.Util.(state |> member "process_ids" |> to_list) = [`Null; `Null])) in
    check bool "the server ends when its lender closes its stdin" true
      (match status with `Exited 0 -> true | `Exited _ | `Signaled _ -> false))
;;

(* After a lent server's output ends, a question in the same lend must end as
   that, at once: the reader has stopped, so nothing would read an answer to a
   request written after it. Before the reader recorded its stop, such a
   request waited out [request_timeout_sec]. *)
let test_borrowed_server_that_dies () =
  let root=temp_dir "masc-lsp-borrowed-dies" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    ignore (with_lent_server root (fun ~lend ->
      match lend (fun pool ->
        let ask () = Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
            ~workspace_root:root ~method_:"proof/state" ~params:(`Assoc []) in
        let crashed = Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
            ~workspace_root:root ~method_:"proof/crash" ~params:(`Assoc []) in
        let started = Unix.gettimeofday () in
        let after = ask () in
        crashed, after, Unix.gettimeofday () -. started) with
      | Error error -> failf "lend: %a" Lsp_workspace_pool.pp_error error
      | Ok (crashed, after, elapsed) ->
        check bool "the request the server died on ends with its output" true (output_ended crashed);
        check bool "a later request ends with the same output, not a missing server" true
          (output_ended after);
        check bool "the later request does not wait for an answer" true
          (elapsed < borrowed_return_deadline_sec /. 2.))))
;;

(* The request itself is pending when the server's stdout ends: the server
   reads it and exits without an answer. The router's reader rejects it, and
   the pool names that the server's output ending, not an answer. *)
let test_unanswered_request_ends_with_the_output () = with_analysis_server (fun _sw pool root _path ->
  check bool "a request the server left unanswered ends with its output" true
    (match Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
             ~workspace_root:root ~method_:"proof/crash" ~params:(`Assoc []) with
     | Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.Server_output_ended; _ }) -> true
     | Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                    | Server_write_failed _ | Server_disconnected _ | Server_answered_error _); _ }
             | Lsp_workspace_pool.Server_unavailable _)
     | Ok _ -> false))
;;

let test_concurrent_reference_documents () = with_analysis_server (fun sw pool root first_path ->
  let second_path=Filename.concat root "other.py" in
  Out_channel.with_open_bin second_path (fun channel -> output_string channel "phrase = 2\nprint(phrase)\n");
  let first=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool root first_path) in
  let second=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool root second_path) in
  let state=analysis_control ~after_open:1 pool root "proof/check" in
  check int "another document cannot replace the active prepared References read" 1
    (count_field "versions" state);
  check int "neither question runs before its analysis" 0 (count_field "references" state);
  release_analysis pool root;
  let state=analysis_control ~after_open:2 pool root "proof/check" in
  check int "first question settles before the second prepares" 1 (count_field "references" state);
  check int "first document is closed before the second opens" 1 (count_field "closes" state);
  release_analysis pool root;
  List.iter (fun (path,query) ->
    let locations=reference_answer query in
    check bool "each answer retains its own document identity" true
      (List.length locations=2 && List.for_all
        (fun (location:Lsp_questions.location) -> String.equal location.path path) locations))
    [first_path,first;second_path,second])
;;

let peer_document root =
  let peer=Filename.concat root "peer" in
  Unix.mkdir peer 0o700;
  let path=Filename.concat peer "phrase.py" in
  Out_channel.with_open_bin path (fun channel -> output_string channel "phrase = 2\nprint(phrase)\n");
  peer,path
;;
let control_notification pool root method_ =
  Lsp_workspace_pool.notify pool ~language:Lsp_process_manager.Python ~workspace_root:root
    ~method_ ~params:(`Assoc []) |> pool_result
;;
let test_other_process_exit_preserves_request () = with_analysis_server (fun sw pool root path ->
  let peer,peer_path=peer_document root in
  control_notification pool root "proof/holdReferences";
  let original=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool root path) in
  ignore (analysis_control pool root "proof/check");
  release_analysis pool root;
  ignore (analysis_control pool root "proof/awaitReference");
  let other=Eio.Fiber.fork_promise ~sw (fun () -> reference_query pool peer peer_path) in
  ignore (analysis_control pool peer "proof/check");
  control_notification pool peer "proof/crash";
  (match Eio.Promise.await other with
   | Ok (Error (Lsp_questions.Server (Lsp_workspace_pool.Server_failed
       { failure = Lsp_workspace_pool.Server_output_ended; _ }))) -> ()
   | Ok (Error (Lsp_questions.Server (Lsp_workspace_pool.Server_failed
       { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                    | Server_write_failed _ | Server_disconnected _ | Server_answered_error _); _ }
               | Lsp_workspace_pool.Server_unavailable _)
               | Unparsed_answer _) | Ok _)
   | Error _ -> fail "peer exit must fail its own analysis read as its output ending");
  ignore (analysis_control pool root "proof/state");
  control_notification pool root "proof/releaseReferences";
  let locations=reference_answer original in
  check int "another process EOF cannot reject this process's pending response" 2
    (List.length locations))
;;

let test_blocked_writer_does_not_hold_other_process () = with_analysis_server (fun sw pool root _path ->
  let peer,_peer_path=peer_document root in
  ignore (analysis_control pool peer "proof/blockInput");
  let cancellation,resolve=Eio.Promise.create () in
  let writing=Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun context ->
      Eio.Promise.resolve resolve context;
      (* Larger than the native pipe buffer; the controlled peer has stopped
         reading. This is a resource fixture, not a product content limit. *)
      Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
        ~workspace_root:peer ~method_:"proof/payload"
        ~params:(`Assoc ["body",`String (String.make 1_048_576 'x')]))) in
  let context=Eio.Promise.await cancellation in
  Eio.Fiber.yield ();
  check bool "the controlled peer leaves the write pending" false (Eio.Promise.is_resolved writing);
  let queued=Eio.Fiber.fork_promise ~sw (fun () ->
    Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python
      ~workspace_root:peer ~method_:"proof/queued" ~params:(`Assoc [])) in
  Eio.Fiber.yield ();
  ignore (analysis_control pool root "proof/state");
  Eio.Cancel.cancel context Exit;
  check bool "a partial-frame cancellation propagates" true
    (match Eio.Promise.await writing with
     | Error (Eio.Cancel.Cancelled _) -> true
     | Ok _ | Error _ -> false);
  check bool "queued writer sees an owned closed transport as a disconnect" true
    (match Eio.Promise.await queued with
     | Ok (Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.Server_disconnected _; _ })) -> true
     | Ok (Ok _ | Error (Lsp_workspace_pool.Server_failed
         { failure = Lsp_workspace_pool.(Server_not_started _ | Request_timed_out _
                                    | Server_output_ended | Server_write_failed _ | Server_answered_error _); _ }
                       | Lsp_workspace_pool.Server_unavailable _))
     | Error _ -> false);
  ignore (analysis_control pool root "proof/state"))
;;

let test_cancel_queued_writer_preserves_active_frame () = with_analysis_server (fun sw pool root _path ->
  let proc=Lsp_workspace_pool.ensure pool ~language:Lsp_process_manager.Python
      ~workspace_root:root |> pool_result in
  ignore (analysis_control pool root "proof/blockInput");
  let active=Eio.Fiber.fork_promise ~sw (fun () ->
    Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python ~workspace_root:root
      ~method_:"proof/payload" ~params:(`Assoc ["body",`String (String.make 1_048_576 'x')])) in
  Eio.Fiber.yield ();
  check bool "the active frame is still being written" false (Eio.Promise.is_resolved active);
  let cancellation,resolve=Eio.Promise.create () in
  let queued=Eio.Fiber.fork_promise ~sw (fun () -> Eio.Cancel.sub (fun context ->
    Eio.Promise.resolve resolve context;
    Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python ~workspace_root:root
      ~method_:"proof/state" ~params:(`Assoc []))) in
  let context=Eio.Promise.await cancellation in
  Eio.Fiber.yield ();
  Eio.Cancel.cancel context Exit;
  (match Eio.Promise.await queued with
   | Error (Eio.Cancel.Cancelled _) -> ()
   | Ok _ | Error _ -> fail "queued write cancellation must propagate");
  (match proc.Lsp_process_manager.session with
   | Lsp_process_manager.Host_process { proc = child; _ } ->
     Eio.Process.signal child Sys.sigusr1
   | Lsp_process_manager.Borrowed _ -> fail "the analysis server is spawned on this host");
  check bool "cancelling an unstarted writer cannot retire the active frame owner" true
    (match Eio.Promise.await active with Ok (Ok _) -> true | Ok (Error _) | Error _ -> false))
;;

(* A language server sends the client requests of its own, and their ids come
   from the server's counter, not the client's. A request carries [method] and
   an answer never does (JSON-RPC 2.0 §4, §5), so a server request that reuses
   a waiting client request's id is not that request's answer. *)
let test_a_server_request_is_not_an_answer () = with_analysis_server (fun _sw pool root _path ->
  match
    Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python ~workspace_root:root
      ~method_:"proof/collide" ~params:(`Assoc [])
  with
  | Ok answer ->
    check string "the client request gets the answer the server sent for it"
      {|"collide-answer"|} (Yojson.Safe.to_string answer)
  | Error error -> failf "the server's own request ended the client request: %a"
                     Lsp_workspace_pool.pp_error error)
;;

(* Every request gets a response (LSP 3.17 Request Message), so a server that
   waits for its settings before answering is not left waiting. Each line is
   [jsonrpc result] or [jsonrpc error <code>], in the order the server asked. *)
let test_server_requests_are_answered () = with_analysis_server (fun _sw pool root _path ->
  let replies =
    Lsp_workspace_pool.ask pool ~language:Lsp_process_manager.Python ~workspace_root:root
      ~method_:"proof/serverRequests" ~params:(`Assoc []) |> pool_result
  in
  let summary reply =
    let fields = Yojson.Safe.Util.to_assoc reply in
    let jsonrpc = match List.assoc_opt "jsonrpc" fields with
      | Some value -> Yojson.Safe.to_string value
      | None -> "no-jsonrpc" in
    match List.assoc_opt "result" fields, List.assoc_opt "error" fields with
    | Some result, None -> Printf.sprintf "%s result %s" jsonrpc (Yojson.Safe.to_string result)
    | None, Some error ->
      Printf.sprintf "%s error %s" jsonrpc
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "code" error))
    | Some _, Some _ -> jsonrpc ^ " both result and error"
    | None, None -> jsonrpc ^ " neither result nor error"
  in
  check (list string) "one spec answer per server request"
    [ {|"2.0" result [null,null]|} (* workspace/configuration: null per item it cannot provide *)
    ; {|"2.0" result null|} (* client/registerCapability *)
    ; {|"2.0" result null|} (* client/unregisterCapability *)
    ; {|"2.0" result null|} (* window/workDoneProgress/create *)
    ; {|"2.0" result null|} (* window/showMessageRequest: no action chosen *)
    ; {|"2.0" error -32601|} (* MethodNotFound *)
    ; {|"2.0" error -32602|} (* InvalidParams: configuration without items *)
    ]
    (List.map summary (Yojson.Safe.Util.to_list replies)))
;;

(* #36431: an answer whose last byte and the deadline land in the same
   scheduler pass. The mock clock queues the watcher's wake ahead of the
   work's on purpose -- set_time past the deadline, then resolve -- so an
   answer that had arrived must not be reported as a timeout. Exercises the
   await_answer deadline gate the pool's ensure/ask both call, without a live
   server. *)
let test_answer_that_arrived_as_window_closed_stands () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  Eio.Switch.run
  @@ fun sw ->
  let answer, arrive = Eio.Promise.create () in
  let work =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lsp_workspace_pool.For_testing.await_answer
        ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
        ~timeout:1.0
        ~what:"initialize"
        answer)
  in
  Eio_mock.Clock.set_time clock 1.0;
  Eio.Promise.resolve arrive (Ok "capabilities");
  match Eio.Promise.await_exn work with
  | Ok "capabilities" -> ()
  | Ok other -> failf "unexpected answer %S" other
  | Error _ ->
    fail "an answer that arrived as the window closed was dropped as a timeout"
;;

(* The ordinary expiry: nothing answers, and the deadline ends the wait. *)
let test_answer_that_never_arrives_is_a_timeout () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  Eio.Switch.run
  @@ fun sw ->
  let never : (string, Lsp_workspace_pool.failure) result Eio.Promise.t =
    fst (Eio.Promise.create ())
  in
  let work =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lsp_workspace_pool.For_testing.await_answer
        ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
        ~timeout:1.0
        ~what:"initialize"
        never)
  in
  Eio_mock.Clock.set_time clock 1.0;
  match Eio.Promise.await_exn work with
  | Error (Lsp_workspace_pool.Request_timed_out
      { stage = Lsp_workspace_pool.Awaiting_answer; what; after_sec = _ }) ->
    check string "the timeout names the wait it ended" "initialize" what
  | Error (Lsp_workspace_pool.Request_timed_out { stage = Lsp_workspace_pool.Writing; _ }
          | Lsp_workspace_pool.Server_not_started _ | Lsp_workspace_pool.Server_output_ended
          | Lsp_workspace_pool.Server_write_failed _
          | Lsp_workspace_pool.Server_disconnected _ | Lsp_workspace_pool.Server_answered_error _)
  | Ok _ -> fail "nothing answered, yet the wait did not end as an answer timeout"
;;

let () =
  run
    "lsp_workspace_pool"
    [ ( "project root"
      , [ test_case "the clone, not the sandbox" `Quick test_root_is_the_clone_not_the_sandbox
        ; test_case "the nearest marker" `Quick test_root_is_the_nearest_marker
        ; test_case "no marker is not the boundary" `Quick test_no_marker_is_not_the_boundary
        ; test_case
            "a marker above the boundary is out of reach"
            `Quick
            test_marker_above_the_boundary_is_not_reached
        ; test_case
            "a file outside the boundary says so"
            `Quick
            test_file_outside_the_boundary_says_so
        ; test_case "every language has both" `Quick test_markers_cover_every_language
        ; test_case
            "a language without a project file is rooted at its checkout"
            `Quick
            test_a_language_without_a_project_file_is_rooted_at_its_checkout
        ; test_case
            "a file outside every checkout has no root"
            `Quick
            test_a_file_outside_every_checkout_has_no_root
        ; test_case
            "python is rooted at its project or else its checkout"
            `Quick
            test_python_is_rooted_at_its_project_or_else_its_checkout
        ] )
    ; ( "no server"
      , [ test_case
            "a missing command is typed"
            `Quick
            test_missing_command_is_not_an_empty_answer
        ] )
    ; "live server", real_server_cases
    ; ( "document analysis"
      , [ test_case "exact version, cancellation and fresh retry" `Quick test_versioned_analysis_and_cancel
        ; test_case "process exit fails the waiting read" `Quick test_analysis_process_exit
        ; test_case "an error answer is not a disconnect" `Quick test_error_answer_is_not_a_disconnect
        ; test_case "an unanswered request ends with the server's output" `Quick test_unanswered_request_ends_with_the_output
        ; test_case "a borrowed session is returned unclosed" `Quick test_borrowed_session
        ; test_case "a borrowed server that dies ends later questions at once" `Quick test_borrowed_server_that_dies
        ; test_case "concurrent References retain their document owners" `Quick test_concurrent_reference_documents
        ; test_case "peer EOF preserves another process request" `Quick test_other_process_exit_preserves_request
        ; test_case "a blocked writer does not hold another process" `Quick test_blocked_writer_does_not_hold_other_process
        ; test_case "queued cancellation preserves the active frame" `Quick test_cancel_queued_writer_preserves_active_frame
        ] )
    ; ( "server requests"
      , [ test_case "a server request is not an answer" `Quick test_a_server_request_is_not_an_answer
        ; test_case "every server request is answered" `Quick test_server_requests_are_answered
        ] )
    ; ( "initialize deadline"
      , [ test_case
            "an answer that arrived as the window closed stands"
            `Quick
            test_answer_that_arrived_as_window_closed_stands
        ; test_case
            "an answer that never arrives is a timeout"
            `Quick
            test_answer_that_never_arrives_is_a_timeout
        ] )
    ]
;;
