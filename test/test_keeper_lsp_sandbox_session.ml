(** One LSP question through the real shim, reached by a local carrier through
    the real host stdio port (RFC keeper-lsp-runs-inside-the-sandbox, A2). The
    language server is a fake written for each case; no SSH network, no VM. *)
open Alcotest
open Masc
module Remote = Keeper_sandbox_remote
module Session = Keeper_lsp_sandbox_session

let self = ref ""
let shim = ref ""

let save path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let load path = In_channel.with_open_bin path In_channel.input_all

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let running pid =
  match Unix.openfile (Printf.sprintf "/proc/%d/stat" pid) [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 with
  | fd ->
    let input = Unix.in_channel_of_descr fd in
    let text = Fun.protect ~finally:(fun () -> close_in input) (fun () -> In_channel.input_all input) in
    text.[String.rindex text ')' + 2] <> 'Z'
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false

let carrier dir binary args =
  Unix.putenv Exec_ssh_protocol.shim_config_env_var (Filename.concat dir "shim.conf");
  Unix.execv binary (Array.of_list (binary :: args))

type fixture = { root : string; endpoint : Remote.t }

let payload_pid fixture = Filename.concat fixture.root "payload.pid"

let with_fixture ?(shim_config = "") f =
  let dir = Unix.realpath (Filename.temp_dir "lsp-sandbox-session-" "") in
  let base_path = Filename.concat dir "host" and remote_root = Filename.concat dir "remote" in
  Unix.mkdir base_path 0o700; Unix.mkdir remote_root 0o700;
  let config = Filename.concat dir "shim.conf" in
  save config (Printf.sprintf "remote_root=%s\nscratch_root=%s\nenv_allowlist=CAPTURED\n%s"
    remote_root remote_root shim_config);
  Unix.chmod config 0o644;
  let endpoint = Remote.of_container_exec ~base_path ~keeper_name:"lsp-fixture"
      ~remote_root ~gh_config_dir:(Filename.concat remote_root "gh") ~injected_env:[]
      ~env_allowlist:["CAPTURED"] ~connect_timeout_sec:1 ~max_concurrent_sessions:1
      { prefix = [!self; "--carrier"; dir]; probe_prefix = None;
        container_name = Filename.basename dir; shim_path = !shim } in
  let root = Remote.workspace_root endpoint in
  Unix.mkdir root 0o700;
  let fixture = { root; endpoint } in
  Fun.protect ~finally:(fun () ->
    (* A server the shim failed to stop must not outlive the test. *)
    let pid_file = payload_pid fixture in
    if Sys.file_exists pid_file then (
      let pid = int_of_string (load pid_file) in
      try Unix.kill (-pid) Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
    remove_tree dir) (fun () -> f fixture)

let with_runtime f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:Posix_spawn_process_mgr.mgr ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 25.0 (fun () -> f (Eio.Stdenv.clock env)))

(* Modes: [answer] answers, [silent] never answers, [exit] exits 3 on
   [initialize], [exit-later] exits 4 on [initialized]. In [answer] it asks the client [workspace/configuration]
   after [initialized] and answers a question only once that reply came. It
   sends [publishDiagnostics] for the opened version after a quiet window,
   and refuses [references] if a request arrived inside the window: a client
   that did not wait for those diagnostics gets an error, not locations.
   Replies arriving in the window, such as the configuration one, do not
   count. *)
let server = {|import json, os, select, signal, sys, time
open("payload.pid", "w").write(str(os.getpid()))
signal.signal(signal.SIGTERM, signal.SIG_DFL)
mode = sys.argv[1]
buf = b""
pending = []
def parse():
    global buf
    sep = buf.find(b"\r\n\r\n")
    if sep < 0:
        return None
    length = 0
    for line in buf[:sep].split(b"\r\n"):
        name, _, value = line.partition(b":")
        if name.strip().lower() == b"content-length":
            length = int(value)
    end = sep + 4 + length
    if len(buf) < end:
        return None
    body = buf[sep + 4:end]
    buf = buf[end:]
    return json.loads(body)
def receive():
    global buf
    while True:
        msg = parse()
        if msg is not None:
            return msg
        chunk = os.read(0, 65536)
        if not chunk:
            sys.exit(0)
        buf += chunk
def sort(msg):
    if msg.get("method") is None:
        note_reply(msg)
    else:
        pending.append(msg)
def take():
    return pending.pop(0) if pending else receive()
def request_within(seconds):
    global buf
    deadline = time.monotonic() + seconds
    while True:
        msg = parse()
        while msg is not None:
            sort(msg)
            msg = parse()
        if pending:
            return True
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([0], [], [], left)[0]:
            return False
        chunk = os.read(0, 65536)
        if not chunk:
            sys.exit(0)
        buf += chunk
def send(msg):
    msg["jsonrpc"] = "2.0"
    body = json.dumps(msg).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    sys.stdout.buffer.flush()
configured = False
early = False
def note_reply(msg):
    global configured
    if msg.get("id") == "cfg" and msg.get("result") == [None]:
        configured = True
while True:
    msg = take()
    method = msg.get("method")
    if method is None:
        note_reply(msg)
        continue
    if mode == "silent":
        continue
    if method == "initialize":
        if mode == "exit":
            sys.exit(3)
        if "processId" not in msg["params"] or msg["params"]["processId"] is not None:
            send(dict(id=msg["id"], error=dict(code=-32600, message="processId is not null")))
        else:
            send(dict(id=msg["id"], result=dict(capabilities={})))
    elif method == "initialized":
        if mode == "exit-later":
            sys.exit(4)
        send(dict(id="cfg", method="workspace/configuration",
                  params=dict(items=[dict(section="python")])))
    elif method == "textDocument/didOpen":
        doc = msg["params"]["textDocument"]
        early = request_within(0.5)
        send(dict(method="textDocument/publishDiagnostics",
                  params=dict(uri=doc["uri"], version=doc["version"], diagnostics=[])))
    elif method in ("textDocument/definition", "textDocument/references"):
        while not configured:
            sort(receive())
        uri = msg["params"]["textDocument"]["uri"]
        def at(line):
            return dict(uri=uri, range=dict(start=dict(line=line, character=4),
                                             end=dict(line=line, character=7)))
        if method == "textDocument/definition":
            send(dict(id=msg["id"], result=at(2)))
        elif early:
            send(dict(id=msg["id"], error=dict(code=-32801, message="asked before diagnostics")))
        else:
            send(dict(id=msg["id"], result=[at(2), at(5)]))
    elif "id" in msg:
        send(dict(id=msg["id"], result=None))
|}

(* The caller reads the document on the endpoint's side; here the endpoint
   is a local directory, so the file is saved where the server would find it
   and the same bytes are handed over. *)
let source_document fixture =
  let path = Filename.concat fixture.root "a.py" in
  let text = "import os\n\ndef run():\n    return os.getcwd()\n\nrun()\n" in
  save path text;
  { Lsp_questions.path; text }

let describe = function
  | Session.Not_prepared _ -> "the endpoint refused the session"
  | Session.Session_failed _ -> "the session or its carrier failed"
  | Session.Session_budget_expired -> "the session budget expired"
  | Session.Server_exited { exit; signal } ->
    Printf.sprintf "the server exited (exit %s, signal %s)"
      (Option.fold ~none:"none" ~some:string_of_int exit)
      (Option.fold ~none:"none" ~some:string_of_int signal)
  | Session.Shim_failed { shim_error } -> "the shim failed: " ^ shim_error
  | Session.Question_failed error -> Fmt.str "%a" Lsp_questions.pp_error error

let ask ?(timeout_sec = 15.0) fixture clock ~mode ~question =
  let document = source_document fixture in
  Session.ask ~endpoint:fixture.endpoint ~timeout_sec ~clock
    ~servers:(fun _language -> "python3", ["python3"; "-c"; server; mode])
    ~language:Lsp_process_manager.Python ~workspace_root:fixture.root ~document
    ~request:(Lsp_questions.At { question; line = 2; character = 4 }) ~on_dispatch:(fun () -> Ok ())

let assert_server_gone fixture =
  let pid = int_of_string (load (payload_pid fixture)) in
  check bool "no server process is left once the question returns" false (running pid)

let at fixture line = { Lsp_questions.path = Filename.concat fixture.root "a.py"; line; character = 4 }

(* Two questions on an endpoint that holds one session at a time: the second
   one dispatches only if the first released the endpoint. *)
let test_definition_through_the_shim () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  List.iter (fun attempt ->
    (match ask fixture clock ~mode:"answer" ~question:Lsp_questions.Definition with
     | Ok answer ->
       check bool (attempt ^ ": the definition answer arrives after configuration was answered")
         true (answer = Lsp_questions.Locations [at fixture 2])
     | Error failure -> failf "%s: %s" attempt (describe failure));
    assert_server_gone fixture)
    ["first question"; "second question on the released endpoint"]

let test_python_references_wait_for_versioned_diagnostics () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  (match ask fixture clock ~mode:"answer" ~question:Lsp_questions.References with
   | Ok answer ->
     check bool "references are asked after the opened version's diagnostics" true
       (answer = Lsp_questions.Locations [at fixture 2; at fixture 5])
   | Error failure -> fail (describe failure));
  assert_server_gone fixture

let test_silent_server_ends_at_the_budget () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  (match ask ~timeout_sec:2.0 fixture clock ~mode:"silent" ~question:Lsp_questions.Definition with
   | Error Session.Session_budget_expired -> ()
   | Error (( Session.Not_prepared _ | Session.Session_failed _ | Session.Server_exited _
            | Session.Shim_failed _ | Session.Question_failed _ ) as failure) ->
     failf "a server that never answers ended otherwise: %s" (describe failure)
   | Ok _ -> fail "a server that never answers produced an answer");
  assert_server_gone fixture

(* [exit] dies while [initialize] waits for its answer. [exit-later] dies
   after answering it, while masc writes [initialized] and the question: the
   write may fail, or a request may be written after the reader saw the end.
   Either way the session's record names the exit, at once. *)
let assert_exited fixture clock ~mode ~status =
  (match ask fixture clock ~mode ~question:Lsp_questions.Definition with
   | Error (Session.Server_exited { exit; signal }) ->
     check (option int) (mode ^ ": the exit status is the server's") (Some status) exit;
     check (option int) (mode ^ ": no signal stopped it") None signal
   | Error (( Session.Not_prepared _ | Session.Session_failed _ | Session.Session_budget_expired
            | Session.Shim_failed _ | Session.Question_failed _ ) as failure) ->
     failf "%s: a server that exits first ended otherwise: %s" mode (describe failure)
   | Ok _ -> failf "%s: a server that exited produced an answer" mode);
  assert_server_gone fixture

let test_server_that_exits_first () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  assert_exited fixture clock ~mode:"exit" ~status:3;
  assert_exited fixture clock ~mode:"exit-later" ~status:4

let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

(* The production failure of #56621: the Effect box cannot grant a read root,
   so the shim refuses before the server starts. masc sees the server's side
   end -- its output, or a write -- and the session's record says the shim
   refused, not that a server exited with no status. *)
let test_shim_refusal_is_not_a_server_exit () =
  with_fixture ~shim_config:"read_roots=/nonexistent-masc-lsp-fixture-root\n" @@ fun fixture ->
  with_runtime @@ fun clock ->
  (match ask fixture clock ~mode:"answer" ~question:Lsp_questions.Definition with
   | Error (Session.Shim_failed { shim_error }) ->
     check bool "the shim names the read root it could not grant" true
       (contains ~sub:"read_roots" shim_error)
   | Error (( Session.Not_prepared _ | Session.Session_failed _ | Session.Session_budget_expired
            | Session.Server_exited _ | Session.Question_failed _ ) as failure) ->
     failf "a refused box ended otherwise: %s" (describe failure)
   | Ok _ -> fail "a refused box produced an answer");
  check bool "the server never started" false (Sys.file_exists (payload_pid fixture))

let () =
  match Array.to_list Sys.argv with
  | _ :: "--carrier" :: dir :: binary :: args -> carrier dir binary args
  | [program; shim_path] ->
    self := Unix.realpath program; shim := Unix.realpath shim_path;
    Alcotest.run ~argv:[|program|] "keeper lsp sandbox session"
      ["session",
       [test_case "definition through the real shim, twice on one endpoint" `Quick
          test_definition_through_the_shim;
        test_case "python references wait for versioned diagnostics" `Quick
          test_python_references_wait_for_versioned_diagnostics;
        test_case "a silent server ends at the session budget" `Quick
          test_silent_server_ends_at_the_budget;
        test_case "a server that exits first is Server_exited" `Quick
          test_server_that_exits_first;
        test_case "a shim that refuses the box is Shim_failed" `Quick
          test_shim_refusal_is_not_a_server_exit]]
  | _ -> failwith "expected real masc_exec_shim binary path"
