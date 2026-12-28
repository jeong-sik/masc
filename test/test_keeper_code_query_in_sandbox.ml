(** [keeper_code_query] on a Keeper sandbox: the file read on the endpoint's
    side, the Gate, one session through the real shim and the answer named
    from the Keeper root (RFC keeper-lsp-runs-inside-the-sandbox, A3). The
    carrier is local and the language server a fake; no SSH network, no VM.

    The endpoint holds one session at a time, so a question whose read held
    the endpoint lease while its session waited for it would never end. *)
open Alcotest
open Masc
module Remote = Keeper_sandbox_remote
module Code_query = Keeper_tool_code_query

let self = ref ""
let shim = ref ""

let save path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let load path = In_channel.with_open_bin path In_channel.input_all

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

let keeper_name = "code-query-fixture"

type fixture =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; root : string  (** The Keeper root on the endpoint. *)
  ; host_root : string  (** The same tree as the Keeper's host path names it. *)
  ; endpoint : Remote.t
  }

let payload_pid fixture = Filename.concat fixture.root "payload.pid"

let meta () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
  with
  | Ok meta -> { meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
  | Error detail -> fail ("meta_of_json failed: " ^ detail)

let with_fixture f =
  let dir = Unix.realpath (Filename.temp_dir "code-query-sandbox-" "") in
  let base_path = Filename.concat dir "host" and remote_root = Filename.concat dir "remote" in
  Unix.mkdir base_path 0o700; Unix.mkdir remote_root 0o700;
  let config = Filename.concat dir "shim.conf" in
  save config (Printf.sprintf "remote_root=%s\nscratch_root=%s\n" remote_root remote_root);
  Unix.chmod config 0o644;
  let endpoint = Remote.of_container_exec ~base_path ~keeper_name
      ~remote_root ~gh_config_dir:(Filename.concat remote_root "gh") ~injected_env:[]
      ~env_allowlist:[] ~connect_timeout_sec:1 ~max_concurrent_sessions:1
      { prefix = [!self; "--carrier"; dir]; probe_prefix = None;
        container_name = Filename.basename dir; shim_path = !shim } in
  let root = Remote.workspace_root endpoint in
  Unix.mkdir root 0o700;
  let fixture =
    { config = Workspace.default_config base_path; meta = meta (); root; endpoint
    ; host_root = Filename.concat base_path (Playground_paths.bundle_root keeper_name) } in
  Fun.protect ~finally:(fun () ->
    (* A server the shim failed to stop must not outlive the test. *)
    let pid_file = payload_pid fixture in
    if Sys.file_exists pid_file then (
      let pid = int_of_string (load pid_file) in
      try Unix.kill (-pid) Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
    Fs_compat.remove_tree dir) (fun () -> f fixture)

let with_runtime f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:Posix_spawn_process_mgr.mgr ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 60.0 (fun () -> f (Eio.Stdenv.clock env)))

(* The fake server of test_keeper_lsp_sandbox_session, cut to what a
   definition needs. [answer] names the opened document; given a second
   argument it names that path instead. [exit] exits 3 on [initialize]. *)
let server = {|import json, os, sys
open("payload.pid", "w").write(str(os.getpid()))
mode = sys.argv[1]
target = sys.argv[2] if len(sys.argv) > 2 else None
buf = b""
def receive():
    global buf
    while True:
        sep = buf.find(b"\r\n\r\n")
        if sep >= 0:
            length = 0
            for line in buf[:sep].split(b"\r\n"):
                name, _, value = line.partition(b":")
                if name.strip().lower() == b"content-length":
                    length = int(value)
            end = sep + 4 + length
            if len(buf) >= end:
                body = buf[sep + 4:end]
                buf = buf[end:]
                return json.loads(body)
        chunk = os.read(0, 65536)
        if not chunk:
            sys.exit(0)
        buf += chunk
def send(msg):
    msg["jsonrpc"] = "2.0"
    body = json.dumps(msg).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    sys.stdout.buffer.flush()
while True:
    msg = receive()
    method = msg.get("method")
    if method is None:
        continue
    if method == "initialize":
        if mode == "exit":
            sys.exit(3)
        send(dict(id=msg["id"], result=dict(capabilities={})))
    elif method == "textDocument/didOpen":
        doc = msg["params"]["textDocument"]
        send(dict(method="textDocument/publishDiagnostics",
                  params=dict(uri=doc["uri"], version=doc["version"], diagnostics=[])))
    elif method == "textDocument/definition":
        if mode == "check-position" and msg["params"]["position"] != dict(line=2, character=4):
            sys.exit(4)
        uri = "file://" + target if target else msg["params"]["textDocument"]["uri"]
        send(dict(id=msg["id"], result=dict(uri=uri, range=dict(
            start=dict(line=2, character=4), end=dict(line=2, character=7)))))
    elif method == "textDocument/documentSymbol":
        send(dict(id=msg["id"], result=[dict(
            name="run", kind=12, detail="() -> str",
            range=dict(start=dict(line=2, character=0), end=dict(line=3, character=22)),
            selectionRange=dict(start=dict(line=2, character=4), end=dict(line=2, character=7)),
            children=[])]))
    elif "id" in msg:
        send(dict(id=msg["id"], result=None))
|}

let servers ?target mode _language =
  "python3", [ "python3"; "-c"; server; mode ] @ Option.to_list target

let source = "import os\n\ndef run():\n    return os.getcwd()\n\nrun()\n"

let python_project fixture =
  save (Filename.concat fixture.root "pyproject.toml") "[project]\nname = \"fixture\"\n";
  save (Filename.concat fixture.root "a.py") source

let call ?(question = "definition") ?(line = 3) ?(symbol = "run") ?occurrence ?cwd path =
  `Assoc
    ([ "question", `String question; "path", `String path; "line", `Int line
     ; "symbol", `String symbol ]
     @ Option.fold ~none:[] ~some:(fun n -> [ "occurrence", `Int n ]) occurrence
     @ Option.fold ~none:[] ~some:(fun dir -> [ "cwd", `String dir ]) cwd)

(* The Gate as a recorder: every input it is shown, and whether it lets the
   session run. *)
let gate ~allow =
  let shown = ref [] in
  let authorize ~input ~call_summary:_ continue =
    shown := input :: !shown;
    if allow
    then continue ()
    else
      Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect "the fixture Gate refuses"
  in
  shown, authorize

let ask ?(servers = servers "answer") fixture clock ~authorize args =
  Code_query.handle_with_endpoint ~endpoint:fixture.endpoint ~clock ~servers
    ~config:fixture.config ~meta:fixture.meta ~authorize ~args

let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

let failure_class (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Failed class_ -> Some class_
  | Tool_result.Completed () | Tool_result.Deferred () -> None

let answer_of (execution : Keeper_tool_execution.t) =
  match execution.disposition, execution.data with
  | Tool_result.Completed (), Some data -> data
  | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
    failf "expected an answer, got: %s" execution.raw_output

let member = Yojson.Safe.Util.member

let location ~path ~inside =
  `Assoc [ "path", `String path; "in_workspace", `Bool inside; "line", `Int 3; "character", `Int 5 ]

let check_locations what expected answer =
  check string what (Yojson.Safe.to_string (`List expected))
    (Yojson.Safe.to_string (member "locations" answer))

let assert_server_gone what fixture =
  let pid = int_of_string (load (payload_pid fixture)) in
  check bool (what ^ ": no server process is left once the question returns") false (running pid)

(* --- one file, however the Keeper names it ------------------------------ *)

let test_three_spellings_reach_one_file () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let a_py = Filename.concat fixture.root "a.py" in
  List.iter (fun (spelling, path) ->
    let shown, authorize = gate ~allow:true in
    let args = call path in
    let answer = answer_of (ask fixture clock ~authorize args) in
    check_locations (spelling ^ ": the definition, named from the Keeper root")
      [ location ~path:"a.py" ~inside:true ] answer;
    check bool (spelling ^ ": the Gate and the session are timed apart") true
      (match member "gate" (member "elapsed_ms" answer), member "session" (member "elapsed_ms" answer) with
       | `Float _, `Float _ -> true
       | _ -> false);
    (match !shown with
     | [ input ] ->
       check string (spelling ^ ": the Gate is shown the server's argv")
         (Yojson.Safe.to_string (`List (List.map (fun a -> `String a) (snd (servers "answer" ())))))
         (Yojson.Safe.to_string (member "argv" (member "server" input)));
       check string (spelling ^ ": and its root") (Yojson.Safe.to_string (`String fixture.root))
         (Yojson.Safe.to_string (member "root" (member "server" input)));
       check string (spelling ^ ": and the document") (Yojson.Safe.to_string (`String a_py))
         (Yojson.Safe.to_string (member "document" input));
       check bool (spelling ^ ": the stored call reads back for the replay") true
         (Code_query.call_of_gate_input input = Ok args)
     | inputs -> failf "%s: the Gate was asked %d times" spelling (List.length inputs));
    assert_server_gone spelling fixture)
    [ "relative", "a.py"; "endpoint", a_py; "host", Filename.concat fixture.host_root "a.py" ]

let test_search_directory_selects_the_document () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let dir = Filename.concat fixture.root "src" in
  Unix.mkdir dir 0o700;
  let target = Filename.concat dir "a.py" in
  save target source;
  let args = call ~cwd:" src " " a.py " in
  let shown, authorize = gate ~allow:true in
  let answer = answer_of (ask fixture clock ~authorize args) in
  check_locations "the nested file wins over the root's namesake"
    [ location ~path:"src/a.py" ~inside:true ] answer;
  (match !shown with
   | [ input ] ->
     check string "authorized file" target (Yojson.Safe.Util.to_string (member "document" input));
     check bool "replay keeps the caller's directory" true
       (Code_query.call_of_gate_input input = Ok args)
   | inputs -> failf "the Gate was asked %d times" (List.length inputs));
  let root_file = Filename.concat fixture.root "a.py" in
  check_locations "an absolute path is not prefixed again"
    [ location ~path:"a.py" ~inside:true ]
    (answer_of (ask fixture clock ~authorize (call ~cwd:"src" root_file)));
  assert_server_gone "search directory" fixture

(* The outline is asked with the path alone: no line or name to place, the
   Gate shown the call as given, and the answer's lines counted from 1 as
   the other answers count them. *)
let test_the_outline_is_asked_with_the_path_alone () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let shown, authorize = gate ~allow:true in
  let args = `Assoc [ "question", `String "symbols"; "path", `String "a.py" ] in
  let answer = answer_of (ask fixture clock ~authorize args) in
  check string "the question is named" "\"symbols\"" (Yojson.Safe.to_string (member "question" answer));
  check string "the server's outline, lines from 1"
    (Yojson.Safe.to_string
       (`List
         [ `Assoc
             [ "name", `String "run"; "kind", `String "function"; "kind_code", `Int 12
             ; "detail", `String "() -> str"; "line", `Int 3; "character", `Int 5
             ; "end_line", `Int 4; "children", `List [] ] ]))
    (Yojson.Safe.to_string (member "symbols" answer));
  (match !shown with
   | [ input ] ->
     check bool "the stored call reads back for the replay" true
       (Code_query.call_of_gate_input input = Ok args)
   | inputs -> failf "the Gate was asked %d times" (List.length inputs));
  assert_server_gone "outline" fixture;
  let _, authorize = gate ~allow:true in
  let execution =
    ask fixture clock ~authorize
      (`Assoc [ "question", `String "definition"; "path", `String "a.py" ])
  in
  check bool "a question at a position still needs its line" true
    (failure_class execution <> None && contains ~sub:"line is required" execution.raw_output)

(* A server may name a file through a link. The endpoint resolves every
   name once, after the session, and the file it leads to decides the side,
   as it decides what Read opens. *)
let test_an_answer_is_placed_inside_or_outside () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let remote_root = Filename.dirname fixture.root in
  let alias = Filename.concat remote_root "alias" in
  Unix.symlink fixture.root alias;
  let outside = Filename.concat remote_root "outside.py" in
  save outside source;
  let out_link = Filename.concat fixture.root "out-link.py" in
  Unix.symlink outside out_link;
  List.iter (fun (what, target, expected) ->
    let _, authorize = gate ~allow:true in
    let answer =
      answer_of (ask ~servers:(servers ~target "answer") fixture clock ~authorize (call "a.py")) in
    check_locations what [ expected ] answer)
    [ ( "through a link into the tree", Filename.concat alias "a.py"
      , location ~path:"a.py" ~inside:true )
    ; "outside the tree", outside, location ~path:outside ~inside:false
    ; "through a link in the tree that leads out", out_link, location ~path:outside ~inside:false ]

(* --- the Gate ------------------------------------------------------------ *)

(* The real Gate, Manual: the question is parked as keeper_code_query with
   the call the host replays, and no server has run. Once approved, the grant
   admits only the input approved, and it runs once. Asked with another server
   the question is parked again. The approval of the question that did not run
   is spent with it, so no later wake asks that one as well. *)
let test_the_gate_parks_and_admits_only_what_was_approved () =
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect ~finally:(fun () ->
    Keeper_approval_queue.For_testing.reset_runtime_state ();
    Keeper_approval.Audit.For_testing.reset_store ()) @@ fun () ->
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let base_path = fixture.config.base_path in
  let ok show = function Ok value -> value | Error error -> fail (show error) in
  ok Fun.id (Keeper_meta_store.replace_snapshot fixture.config fixture.meta);
  ignore (ok Fun.id (Keeper_gate_mode.set fixture.config ~actor:"test" Keeper_gate_mode.Manual));
  ignore (ok Keeper_approval_queue_result.install_error_to_string
            (Keeper_approval_queue.install_persistence ~base_path));
  let args = call "a.py" in
  let asked ?gate_grant servers =
    let authorize =
      Keeper_tool_in_process_runtime.code_query_authorize ?gate_grant
        ~config:fixture.config ~meta:fixture.meta ()
    in
    ask ~servers fixture clock ~authorize args
  in
  let parked what (execution : Keeper_tool_execution.t) =
    (match execution.disposition with
     | Tool_result.Deferred () -> ()
     | Tool_result.Completed () -> failf "%s: the question ran" what
     | Tool_result.Failed _ -> failf "%s: failed instead of parking: %s" what execution.raw_output);
    check bool (what ^ ": no server ran") false (Sys.file_exists (payload_pid fixture))
  in
  let pending () =
    ok Keeper_approval_queue_result.storage_error_to_string
      (Keeper_approval_queue.list_pending_entries_for_workspace ~base_path)
  in
  parked "Manual" (asked (servers "answer"));
  let approve () =
    match pending () with
    | [ (entry : Keeper_approval_queue_rules_types.pending_approval) ] ->
      check string "parked as the tool's own operation" "keeper_code_query" entry.tool_name;
      check bool "the stored call reads back for the replay" true
        (Code_query.call_of_gate_input entry.input = Ok args);
      check string "the stored root is the one the server would get"
        (Yojson.Safe.to_string (`String fixture.root))
        (Yojson.Safe.to_string (member "root" (member "server" entry.input)));
      ignore
        (ok Keeper_approval_queue.resolve_error_to_string
           (Keeper_approval_queue.resolve_with_policy ~base_path ~id:entry.id
              ~decision:Keeper_approval_queue_rules_types.Decision.Approve
              ~source:Keeper_approval_queue_rules_types.Human_operator ()));
      entry.id
    | entries -> failf "expected one parked question, found %d" (List.length entries)
  in
  let grant approval_id =
    let queue = ok Fun.id (Keeper_registry_event_queue.snapshot_result ~base_path keeper_name) in
    let resolution =
      Keeper_event_queue.to_list queue
      |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
        match stimulus.payload with
        | Keeper_event_queue.Hitl_resolved value when String.equal value.approval_id approval_id ->
          Some value
        | _ -> None)
    in
    match Option.bind resolution Keeper_gate.cycle_grant_of_resolution with
    | Some grant -> grant
    | None -> fail "the approval left no grant"
  in
  let approved = approve () in
  check_locations "the approved question runs under its grant" [ location ~path:"a.py" ~inside:true ]
    (answer_of (asked ~gate_grant:(grant approved) (servers "answer")));
  assert_server_gone "approved" fixture;
  Sys.remove (payload_pid fixture);
  parked "the approval ran its question already" (asked ~gate_grant:(grant approved) (servers "answer"));
  let replaced = approve () in
  let gate_grant = grant replaced in
  parked "another server under the grant" (asked ~gate_grant (servers ~target:"/elsewhere.py" "answer"));
  check bool "the approval of the replaced question is spent" true
    (ok Keeper_approval_queue_result.grant_error_to_string
       (Keeper_approval_queue.approved_resolution_request ~base_path ~id:replaced)
     = None);
  parked "the replaced question does not run either" (asked ~gate_grant (servers "answer"))

(* --- the reference index, looked for on the endpoint --------------------- *)

let test_references_wait_on_the_index () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  save (Filename.concat fixture.root "dune-project") "(lang dune 3.22)\n";
  save (Filename.concat fixture.root "a.ml") "let value = 1\n";
  let build = Filename.concat fixture.root "_build" in
  let references = call ~question:"references" ~line:1 ~symbol:"value" "a.ml" in
  let asked what args =
    let shown, authorize = gate ~allow:false in
    let execution = ask fixture clock ~authorize args in
    what, List.length !shown, execution
  in
  let refused (what, gate_asks, (execution : Keeper_tool_execution.t)) =
    check int (what ^ ": the Gate is not asked") 0 gate_asks;
    check bool (what ^ ": the refusal names the command -- got: " ^ execution.raw_output) true
      (contains ~sub:"dune build @ocaml-index" execution.raw_output);
    check bool (what ^ ": and where it looked") true (contains ~sub:build execution.raw_output)
  in
  let reaches_the_gate (what, gate_asks, (_ : Keeper_tool_execution.t)) =
    check int (what ^ ": the question reaches the Gate") 1 gate_asks
  in
  refused (asked "no _build" references);
  reaches_the_gate (asked "hover needs no index" (call ~question:"hover" ~line:1 ~symbol:"value" "a.ml"));
  (* As on a host, a linked build directory is not one: following it could
     walk an ancestor forever. *)
  let elsewhere = Filename.concat (Filename.dirname fixture.root) "elsewhere-build" in
  Unix.mkdir elsewhere 0o700;
  save (Filename.concat elsewhere "x.ocaml-index") "";
  Unix.symlink elsewhere build;
  refused (asked "a linked _build" references);
  Unix.unlink build;
  Unix.mkdir build 0o700;
  Unix.mkdir (Filename.concat build "default") 0o700;
  save (Filename.concat build "default/cctx.ocaml-index") "";
  reaches_the_gate (asked "an index under _build" references)

(* --- refusals name the next move, before the Gate ------------------------ *)

(* Every path that leaves the tree names a file that is there, so a refusal
   for a missing file cannot stand in for the one each case is about. *)
let test_refusals_come_before_the_gate () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  save (Filename.concat fixture.root "notes.txt") "run\n";
  save (Filename.concat fixture.root "twice.py") "run = run\n";
  Unix.mkdir (Filename.concat fixture.root "pkg.py") 0o700;
  let loose = Filename.concat (Filename.dirname fixture.root) "loose" in
  Unix.mkdir loose 0o700;
  save (Filename.concat loose "a.py") source;
  Unix.symlink (Filename.concat loose "a.py") (Filename.concat fixture.root "escape.py");
  Unix.symlink loose (Filename.concat fixture.root "linked");
  let caller = Tool_result.Workflow_rejection and policy = Tool_result.Policy_rejection in
  List.iter (fun (what, args, class_, needle) ->
    let shown, authorize = gate ~allow:true in
    let execution = ask fixture clock ~authorize args in
    check bool (what ^ ": refused with the class Read gives") true
      (failure_class execution = Some class_);
    check bool (what ^ ": before any effect") true
      (execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check bool (Printf.sprintf "%s: names %S -- got: %s" what needle execution.raw_output) true
      (contains ~sub:needle execution.raw_output);
    check int (what ^ ": the Gate is not asked") 0 (List.length !shown))
    [ "line 0", call ~line:0 "a.py", caller, "counted from 1"
    ; "a symbol not on the line", call ~line:1 "a.py", caller, "line 1"
    ; "a line past the end", call ~line:9 "a.py", caller, "line 9"
    ; "an occurrence past the count", call ~line:1 ~symbol:"run" ~occurrence:5 "twice.py", caller
    , "2 time(s)"
    ; "an unmapped extension", call "notes.txt", caller, ".txt"
    ; "a missing file", call "missing.py", policy, "path_not_found"
    ; "a directory", call "pkg.py", policy, "path_is_not_a_file"
    ; "a link in the tree to a file outside it", call "escape.py", policy
    , "path_resolves_outside_sandbox"
    ; "a relative path that climbs out", call "../loose/a.py", caller, "path_jail_violation"
    ; "cwd cannot climb out", call ~cwd:"../loose" "a.py", caller, "path_jail_violation"
    ; "a symlinked cwd cannot cross the boundary", call ~cwd:"linked" "a.py", policy
    , "path_resolves_outside_sandbox"
    ; "an absolute cwd", call ~cwd:loose "a.py", caller, "cwd"
    ; "a path outside the Keeper", call (Filename.concat loose "a.py"), caller
    , "path_jail_violation" ]

let test_no_project_root_is_refused () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  save (Filename.concat fixture.root "a.py") source;
  let shown, authorize = gate ~allow:true in
  let execution = ask fixture clock ~authorize (call "a.py") in
  check bool ("the refusal names the markers -- got: " ^ execution.raw_output) true
    (contains ~sub:"pyproject.toml" execution.raw_output);
  check int "the Gate is not asked" 0 (List.length !shown)

(* --- a session that fails says how --------------------------------------- *)

let test_a_server_that_exits_is_named () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let _, authorize = gate ~allow:true in
  let execution = ask ~servers:(servers "exit") fixture clock ~authorize (call "a.py") in
  check bool "a dependency failure" true
    (failure_class execution = Some Tool_result.Dependency_unavailable);
  check bool "the server may have run" true
    (execution.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
  check string "sorted as server_exited" "\"server_exited\""
    (Yojson.Safe.to_string
       (member "failure" (Option.value execution.data ~default:`Null)));
  assert_server_gone "exit" fixture

(* --- a server the sandbox does not have ---------------------------------- *)

(* An executable file in the Keeper tree, named by the server argv's first
   word as a configured server path would be. *)
let script fixture name text =
  let path = Filename.concat fixture.root name in
  save path text;
  Unix.chmod path 0o755;
  path

let program_only program _language = program, [ program ]

let failure_data (execution : Keeper_tool_execution.t) =
  Option.value execution.data ~default:`Null

let test_a_stale_position_requires_a_new_question () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let file = Filename.concat fixture.root "a.py" in
  let shown, authorize = gate ~allow:true in
  let ask_at args = ask ~servers:(servers "check-position") fixture clock ~authorize args in
  let refused args =
    let execution = ask_at args in
    check bool "a caller can correct the question" true
      (failure_class execution = Some Tool_result.Workflow_rejection);
    check bool "no effect" true
      (execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check int "no permission requested" 0 (List.length !shown);
    check bool "server never started" false (Sys.file_exists (payload_pid fixture));
    check bool "the line stays in the file" false
      (contains ~sub:"private_source_line" execution.raw_output);
    member "literal_candidate" (failure_data execution)
  in
  let stale = call ~line:1 "a.py" in
  save file "private_source_line\n\ndef runner():\n    pass\n";
  check bool "a fragment of a longer name is not a suggested position" true
    (refused stale = `Null);
  save file "private_source_line\n\ndef run():\n    pass\n";
  let candidate = refused stale in
  let line = Yojson.Safe.Util.to_int (member "line" candidate) in
  let occurrence = Yojson.Safe.Util.to_int (member "occurrence" candidate) in
  check int "the hint gives the current line" 3 line;
  check int "one occurrence" 1 occurrence;
  let corrected = call ~line ~occurrence "a.py" in
  save file "private_source_line\n\ndef moved():\n    pass\n";
  check bool "a change after the hint invalidates it" true (refused corrected = `Null);
  save file source;
  check bool "two matches do not pick a line" true (refused stale = `Null);
  let answer = answer_of (ask_at corrected) in
  check_locations "the explicit new position reaches the server"
    [ location ~path:"a.py" ~inside:true ] answer;
  (match !shown with
   | [ input ] ->
     check bool "the Gate saw only the explicit new question" true
       (Code_query.call_of_gate_input input = Ok corrected)
   | inputs -> failf "the Gate was asked %d times" (List.length inputs));
  assert_server_gone "corrected position" fixture

let test_an_invalid_occurrence_cannot_ask_about_the_first_match () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let shown, authorize = gate ~allow:true in
  let fields = Yojson.Safe.Util.to_assoc (call "a.py") in
  List.iter (fun bad ->
    let args = `Assoc (("occurrence", bad) :: fields) in
    let execution = ask fixture clock ~authorize args in
    check bool "bad occurrence is refused" true
      (failure_class execution = Some Tool_result.Workflow_rejection);
    check int "the Gate never saw an invented occurrence" 0 (List.length !shown))
    [ `Null; `String "1"; `Float 1.5; `Int 0 ]

(* Inside the session a missing program and a missing interpreter both end
   with 127, as a server that died does. They are known before it opens: the
   Gate is not asked, nothing runs, and the failure names what is missing. *)
let test_a_missing_server_is_refused_before_the_gate () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let named = script fixture "named-interpreter" "#!/nonexistent/masc-interpreter\n" in
  let looked_up =
    script fixture "env-interpreter" "#!/usr/bin/env masc-no-such-interpreter\n" in
  List.iter (fun (what, program, missing, name) ->
    let shown, authorize = gate ~allow:true in
    let execution =
      ask ~servers:(program_only program) fixture clock ~authorize (call "a.py") in
    check bool (what ^ ": a dependency the sandbox lacks") true
      (failure_class execution = Some Tool_result.Dependency_unavailable);
    check bool (what ^ ": proven before any effect") true
      (execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check int (what ^ ": the Gate is not asked") 0 (List.length !shown);
    check bool (what ^ ": no server ran") false (Sys.file_exists (payload_pid fixture));
    let data = failure_data execution in
    check string (what ^ ": sorted as server_unavailable") "\"server_unavailable\""
      (Yojson.Safe.to_string (member "failure" data));
    check string (what ^ ": the language") "\"python\""
      (Yojson.Safe.to_string (member "language" data));
    check string (what ^ ": what is missing") (Yojson.Safe.to_string missing)
      (Yojson.Safe.to_string (member "missing" data));
    check bool (what ^ ": the message names it -- got: " ^ execution.raw_output) true
      (contains ~sub:name execution.raw_output))
    [ ( "a program not on the PATH", "masc-no-such-language-server"
      , `Assoc [ "program", `String "masc-no-such-language-server" ]
      , "masc-no-such-language-server" )
    ; ( "an interpreter named by its path", named
      , `Assoc [ "executable", `String named
               ; "interpreter", `String "/nonexistent/masc-interpreter" ]
      , "/nonexistent/masc-interpreter" )
    ; ( "an interpreter env looks up", looked_up
      , `Assoc [ "executable", `String looked_up
               ; "interpreter", `String "masc-no-such-interpreter" ]
      , "masc-no-such-interpreter" ) ]

(* The servers installed with npm start with [#!/usr/bin/env node]: an
   interpreter on the PATH is found and the question is asked. A line the
   check does not read is not refused either; the result says it was not
   checked. The check reads a bounded prefix of the file, so a first line
   that does not end inside it is one it does not read. Linux reads that line
   from its own shorter buffer and trims the trailing blanks, so the server
   still runs. *)
let test_a_server_behind_env_is_asked () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  List.iter (fun (what, first_line, unchecked) ->
    let program = script fixture "server" (first_line ^ "\n" ^ server) in
    let _, authorize = gate ~allow:true in
    let answer =
      answer_of
        (ask ~servers:(fun _ -> program, [ program; "answer" ]) fixture clock ~authorize
           (call "a.py")) in
    check_locations (what ^ ": answered") [ location ~path:"a.py" ~inside:true ] answer;
    check string (what ^ ": whether the interpreter went unchecked")
      (Yojson.Safe.to_string unchecked)
      (Yojson.Safe.to_string (member "interpreter_unchecked" answer)))
    [ "looked up by env", "#!/usr/bin/env python3", `Null
    ; "an env option", "#!/usr/bin/env -S python3", `String "#!/usr/bin/env -S python3"
    ; ( "a first line past the bounded read"
      , "#!/usr/bin/env python3" ^ String.make 5000 ' '
      , `String "The preflight could not read a complete interpreter line." ) ]

(* The session runs in the project root, so a relative server path is read
   from there and not from the Keeper root: here the project is a
   subdirectory, where the two differ. *)
let test_a_relative_server_is_read_from_the_project_root () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  let web = Filename.concat fixture.root "web" in
  Unix.mkdir web 0o700;
  Unix.mkdir (Filename.concat web "bin") 0o700;
  save (Filename.concat web "pyproject.toml") "[project]\nname = \"web\"\n";
  save (Filename.concat web "a.py") source;
  ignore (script fixture "web/bin/server" ("#!/usr/bin/env python3\n" ^ server));
  let _, authorize = gate ~allow:true in
  let answer =
    answer_of
      (ask ~servers:(fun _ -> "bin/server", [ "bin/server"; "answer" ]) fixture clock ~authorize
         (call "web/a.py")) in
  check_locations "found from the project root" [ location ~path:"web/a.py" ~inside:true ] answer;
  let shown, authorize = gate ~allow:true in
  let execution =
    ask ~servers:(program_only "bin/absent") fixture clock ~authorize (call "web/a.py") in
  check int "a relative path that is not there: the Gate is not asked" 0 (List.length !shown);
  check string "and it names the path as configured"
    (Yojson.Safe.to_string (`Assoc [ "program", `String "bin/absent" ]))
    (Yojson.Safe.to_string (member "missing" (failure_data execution)))

(* What is refused first when two things are wrong. A file in no project is
   not asked about whatever the server: the session would run in a root
   there is none of. A missing server comes before a missing reference
   index, which a Keeper could build and still not be answered. *)
let test_what_is_refused_first () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  let missing = program_only "masc-no-such-language-server" in
  save (Filename.concat fixture.root "a.py") source;
  let _, authorize = gate ~allow:true in
  let execution = ask ~servers:missing fixture clock ~authorize (call "a.py") in
  check bool ("no project: the project is named -- got: " ^ execution.raw_output) true
    (contains ~sub:"pyproject.toml" execution.raw_output);
  check string "no project: not sorted as server_unavailable" "null"
    (Yojson.Safe.to_string (member "failure" (failure_data execution)));
  let misplaced =
    ask ~servers:missing fixture clock ~authorize (call ~line:1 ~symbol:"getcwd" "a.py")
  in
  check bool "fix the missing project before giving a location" true
    (contains ~sub:"pyproject.toml" misplaced.raw_output
     && member "literal_candidate" (failure_data misplaced) = `Null);
  save (Filename.concat fixture.root "dune-project") "(lang dune 3.22)\n";
  save (Filename.concat fixture.root "a.ml") "let value = 1\n";
  let execution =
    ask ~servers:missing fixture clock ~authorize
      (call ~question:"references" ~line:1 ~symbol:"value" "a.ml") in
  check string "no index and no server: the server" "\"server_unavailable\""
    (Yojson.Safe.to_string (member "failure" (failure_data execution)))


(* The operator's route asks the same question on the same endpoint, without
   the Gate: the route's CanAdmin judged the operator (RFC
   keeper-lsp-runs-inside-the-sandbox B3, D5). Its query is text, so a word
   where a number belongs is the route's to refuse; a failed question answers
   with the status of the tool's failure class. *)
let test_the_operators_route_asks_in_the_sandbox () =
  with_fixture @@ fun fixture -> with_runtime @@ fun clock ->
  python_project fixture;
  let route ?(servers = servers "answer") query =
    Server_lsp_question.args_of
      (Uri.make ~path:"/api/v1/lsp/question"
         ~query:(List.map (fun (key, value) -> key, [ value ]) query) ())
    |> Result.map (fun args ->
      Server_lsp_question.answer ~endpoint:fixture.endpoint ~clock ~servers
        ~config:fixture.config ~meta:fixture.meta ~args)
  in
  let asked =
    [ "keeper", fixture.meta.name; "question", "definition"; "path", "a.py"; "line", "3"
    ; "symbol", "run" ]
  in
  (match route asked with
   | Ok execution ->
     check_locations "answered with no Gate asked" [ location ~path:"a.py" ~inside:true ]
       (answer_of execution)
   | Error message -> fail message);
  let dir = Filename.concat fixture.root "src" in
  Unix.mkdir dir 0o700;
  save (Filename.concat dir "a.py") source;
  (match route (asked @ [ "cwd", "src" ]) with
   | Ok execution ->
     check_locations "the operator reaches the same nested file"
       [ location ~path:"src/a.py" ~inside:true ] (answer_of execution)
   | Error message -> fail message);
  (match route (asked @ [ "occurrence", "first" ]) with
   | Error message ->
     check bool ("a word for a number is refused by the route -- got: " ^ message) true
       (contains ~sub:"occurrence must be a whole number" message)
   | Ok _ -> fail "occurrence=first was asked");
  match route ~servers:(program_only "masc-no-such-language-server") asked with
  | Error message -> fail message
  | Ok execution ->
    (match execution.disposition with
     | Tool_result.Failed class_ ->
       check int "a missing server answers 503" 503
         (Httpun.Status.to_code (Server_lsp_question.status_of_failure class_));
       check string "and says which" "\"server_unavailable\""
         (Yojson.Safe.to_string (member "failure" (failure_data execution)))
     | Tool_result.Completed () | Tool_result.Deferred () -> fail "a missing server answered")

(* #56931: the route reads its query before the Keeper's guest. A malformed
   [line] for a Keeper whose guest cannot be reached used to answer 503,
   because the guest lookup ran first. The handler is driven over HTTP: the
   fixture Keeper names no SSH endpoint, so its guest is unreachable. *)
let test_the_route_refuses_a_malformed_query_before_the_guest () =
  with_fixture @@ fun fixture ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  (match Keeper_meta_store.replace_snapshot fixture.config fixture.meta with
   | Ok () -> ()
   | Error error -> fail error);
  (* The route reads the Keeper through its declaration. A remote_ssh Keeper
     must name a [remote_endpoint]; this one is not declared in
     [exec.ssh.endpoints], so the SSH guest lookup fails and the guest is
     unreachable. *)
  let rec mkdir_p dir =
    if not (Sys.file_exists dir) then (mkdir_p (Filename.dirname dir); Unix.mkdir dir 0o700)
  in
  let keepers_dir = Filename.concat fixture.config.base_path ".masc/config/keepers" in
  mkdir_p keepers_dir;
  save (Filename.concat keepers_dir (keeper_name ^ ".toml"))
    {|[keeper]
sandbox_profile = "remote_ssh"
remote_endpoint = "code-query-undeclared"
instructions = "Answer the operator's language server questions."
|};
  let state = Mcp_server.For_testing.create_state ~base_path:fixture.config.base_path in
  let authority =
    match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "the loopback request authority did not build"
  in
  let status_of query =
    let target =
      Uri.to_string
        (Uri.make ~path:"/api/v1/lsp/question"
           ~query:(List.map (fun (key, value) -> key, [ value ]) query) ())
    in
    Server_request_authority.with_current authority @@ fun () ->
    let output = Buffer.create 512 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Server_lsp_question.handle state "operator" (Httpun.Reqd.request reqd)
          (Http_reqd.of_httpun reqd))
    in
    let raw = Printf.sprintf "GET %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n\r\n" target in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    ignore
      (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let text = Buffer.contents output in
    match String.split_on_char ' ' text with
    | _ :: code :: _ -> (int_of_string code, text)
    | [] | [ _ ] -> fail ("no HTTP status line: " ^ text)
  in
  let asked =
    [ "keeper", fixture.meta.name; "question", "definition"; "path", "a.py"; "line", "3"
    ; "symbol", "run" ]
  in
  let with_param key value =
    List.map (fun (k, v) -> if String.equal k key then (k, value) else (k, v)) asked
  in
  let code, text = status_of asked in
  check int ("a well-formed question for an unreachable guest answers 503 -- got: " ^ text) 503 code;
  check bool "and names the sandbox" true (contains ~sub:"sandbox is not reachable" text);
  List.iter (fun param ->
    let code, _ = status_of (asked @ [ param ]) in
    check int "bad location is refused before guest lookup" 400 code)
    [ "cwd", " "; "cwd", "/outside"; "endpoint", "other" ];
  let code, text = status_of (with_param "line" "three") in
  check int ("a malformed line is refused with 400 before the guest -- got: " ^ text) 400 code;
  check bool "and names the line" true (contains ~sub:"line must be a whole number" text);
  let code, text = status_of (asked @ [ "occurrence", "first" ]) in
  check int ("a malformed occurrence is refused with 400 before the guest -- got: " ^ text) 400
    code

(* --- where a language server gets rooted ------------------------------- *)

(* The walk in [Keeper_lsp_sandbox_document.read] finds a question's project
   root on the endpoint: from the opened file up to the Keeper root
   inclusive, nearest marker first. The carrier adds nothing to the walk, so
   these run its one [sh] here, on a local tree that stands for the
   endpoint's. *)
module Document = Keeper_lsp_sandbox_document

let local_runner : Masc_exec.Sandbox_target.runner =
 fun ~on_stdout_chunk ~on_stderr_chunk:_ ~stdin_content:_ ~argv ~env:_ ~cwd:_ ->
  let ic = Unix.open_process_args_in (List.hd argv) (Array.of_list argv) in
  let stdout = In_channel.input_all ic in
  let status = Unix.close_process_in ic in
  Option.iter (fun chunk -> chunk stdout) on_stdout_chunk;
  Masc_exec.Sandbox_target.Ran { status; stdout; stderr = ""; output_files = None }

(* The Keeper root must be spelled as it resolves, as on an endpoint. *)
let walk_dir prefix = Unix.realpath (Filename.temp_dir prefix "")

let rec mkdir_tree dir =
  if not (Sys.file_exists dir) then (mkdir_tree (Filename.dirname dir); Unix.mkdir dir 0o700)

let touch_file path =
  mkdir_tree (Filename.dirname path);
  save path ""

(* What the walk answered for [file] under the Keeper root [keeper_root]:
   [Some root], or [None] with the markers it looked for. *)
let walk ~language ~keeper_root file =
  touch_file file;
  match
    Document.read ~runner:local_runner ~keeper_root ~path:file ~language
      ~question:(Some Lsp_questions.Hover) ~program:"/bin/sh"
  with
  | Ok { Document.project = Document.Project { root; _ }; _ } -> Ok root
  | Ok { Document.project = Document.No_project { markers }; _ } -> Error markers
  | Error (Document.Refused refusal) ->
    failf "the open was refused: exit %d" (Keeper_sandbox_read_backend.confined_open_exit refusal)
  | Error (Document.Document_too_large _ | Document.Server_missing _ | Document.Read_failed _) ->
    fail "the walk did not answer"

let rooted ~language ~keeper_root file =
  match walk ~language ~keeper_root file with
  | Ok root -> Some root
  | Error _ -> None

let ocaml = Lsp_process_manager.Ocaml

let test_root_is_the_clone_not_the_keeper_root () =
  (* A Keeper keeps its clones under repos/<id>/. Rooting a language server
     at the Keeper root puts it one level above every project in it. *)
  let keeper_root = walk_dir "walk-keeper" in
  let clone = Filename.concat keeper_root "repos/some-repo" in
  touch_file (Filename.concat clone "dune-project");
  check (option string) "rooted at the clone" (Some clone)
    (rooted ~language:ocaml ~keeper_root (Filename.concat clone "lib/thing.ml"))

let test_root_is_the_nearest_marker () =
  let keeper_root = walk_dir "walk-keeper" in
  touch_file (Filename.concat keeper_root "dune-project");
  let inner = Filename.concat keeper_root "vendor/dep" in
  touch_file (Filename.concat inner "dune-project");
  check (option string) "nearest wins" (Some inner)
    (rooted ~language:ocaml ~keeper_root (Filename.concat inner "src/dep.ml"))

let test_no_marker_is_not_the_keeper_root () =
  (* Answering the Keeper root here would start a server that indexes a
     directory of unrelated clones and answers every question badly. *)
  let keeper_root = walk_dir "walk-keeper" in
  match walk ~language:ocaml ~keeper_root (Filename.concat keeper_root "loose/script.ml") with
  | Error markers -> check bool "names the markers it looked for" true (List.mem "dune-project" markers)
  | Ok root -> failf "rooted at %s with no marker anywhere" root

let test_a_marker_above_the_keeper_root_is_out_of_reach () =
  let outer = walk_dir "walk-outer" in
  touch_file (Filename.concat outer "dune-project");
  let keeper_root = Filename.concat outer "keeper" in
  mkdir_tree keeper_root;
  check (option string) "the walk stops at the Keeper root" None
    (rooted ~language:ocaml ~keeper_root (Filename.concat keeper_root "a.ml"))

let test_a_file_outside_the_keeper_root_is_refused () =
  let keeper_root = walk_dir "walk-keeper" in
  let file = Filename.concat (walk_dir "walk-elsewhere") "a.ml" in
  touch_file file;
  match
    Document.read ~runner:local_runner ~keeper_root ~path:file ~language:ocaml
      ~question:(Some Lsp_questions.Hover) ~program:"/bin/sh"
  with
  | Error (Document.Refused Keeper_sandbox_read_backend.Outside_root) -> ()
  | Error _ -> fail "refused for another reason"
  | Ok _ -> fail "answered for a file outside the Keeper root"

(* RFC keeper-lsp-runs-inside-the-sandbox D8: a language with no project file
   of its own is rooted at its checkout, not at the Keeper root above every
   clone. [.git] is a directory in a clone and a file in a git worktree. *)
let checkout_rooted_languages =
  Lsp_process_manager.[ Bash, "run.sh"; Json, "data.json"; Yaml, "config.yaml"; Csharp, "App.cs"; Markdown, "README.md" ]

let test_a_language_without_a_project_file_is_rooted_at_its_checkout () =
  let keeper_root = walk_dir "walk-keeper" in
  let clone = Filename.concat keeper_root "repos/clone" in
  mkdir_tree (Filename.concat clone ".git");
  let worktree = Filename.concat keeper_root "repos/clone-worktree" in
  touch_file (Filename.concat worktree ".git");
  List.iter
    (fun (language, name) ->
      let lang_id = Lsp_process_manager.lang_id_of_language language in
      List.iter
        (fun (kind, checkout) ->
          check (option string)
            (Printf.sprintf "%s in a %s is rooted at it" lang_id kind)
            (Some checkout)
            (rooted ~language ~keeper_root (Filename.concat checkout ("docs/deep/" ^ name))))
        [ "clone", clone; "git worktree", worktree ])
    checkout_rooted_languages

let test_a_file_outside_every_checkout_has_no_root () =
  (* Rooting it at the Keeper root would give its server every clone at
     once, so it is refused like a Python file with no project. *)
  let keeper_root = walk_dir "walk-keeper" in
  mkdir_tree (Filename.concat keeper_root "repos/clone/.git");
  List.iter
    (fun (language, name) ->
      match walk ~language ~keeper_root (Filename.concat keeper_root ("deploy/" ^ name)) with
      | Error markers -> check (list string) "names the checkout marker" [ ".git" ] markers
      | Ok root -> failf "rooted %s at %s with no checkout above it" name root)
    checkout_rooted_languages

let test_python_is_rooted_at_its_project_or_else_its_checkout () =
  let keeper_root = walk_dir "walk-keeper" in
  let clone = Filename.concat keeper_root "repos/clone" in
  mkdir_tree (Filename.concat clone ".git");
  let language = Lsp_process_manager.Python in
  check (option string) "a checkout with no Python project file is the root" (Some clone)
    (rooted ~language ~keeper_root (Filename.concat clone "scripts/tool.py"));
  let package = Filename.concat clone "packages/svc" in
  touch_file (Filename.concat package "pyproject.toml");
  check (option string) "a nearer pyproject.toml wins over the checkout" (Some package)
    (rooted ~language ~keeper_root (Filename.concat package "svc/main.py"));
  check (option string) "a Python file with neither is refused" None
    (rooted ~language ~keeper_root (Filename.concat keeper_root "loose/tool.py"))

let () =
  match Array.to_list Sys.argv with
  | _ :: "--carrier" :: dir :: binary :: args -> carrier dir binary args
  | [ program; shim_path ] ->
    self := Unix.realpath program; shim := Unix.realpath shim_path;
    Alcotest.run ~argv:[| program |] "keeper code query in sandbox"
      [ "path", [ test_case "relative, endpoint and host spellings reach one file" `Quick
                    test_three_spellings_reach_one_file
                ; test_case "search directory selects the document" `Quick
                    test_search_directory_selects_the_document
                ; test_case "the outline is asked with the path alone" `Quick
                    test_the_outline_is_asked_with_the_path_alone
                ; test_case "an answer is placed inside or outside the tree" `Quick
                    test_an_answer_is_placed_inside_or_outside ]
      ; "gate", [ test_case "a Manual Gate parks, and its grant admits only what was approved" `Quick
                    test_the_gate_parks_and_admits_only_what_was_approved ]
      ; "reference index", [ test_case "references wait on the index" `Quick
                               test_references_wait_on_the_index ]
      ; "refusals", [ test_case "refusals come before the Gate" `Quick
                        test_refusals_come_before_the_gate
                    ; test_case "a stale position needs an explicit new question" `Quick
                        test_a_stale_position_requires_a_new_question
                    ; test_case "a malformed occurrence does not select the first match" `Quick
                        test_an_invalid_occurrence_cannot_ask_about_the_first_match
                    ; test_case "a file with no project root is refused" `Quick
                        test_no_project_root_is_refused ]
      ; "session", [ test_case "a server that exits is named" `Quick
                       test_a_server_that_exits_is_named ]
      ; "server", [ test_case "a missing server is refused before the Gate" `Quick
                      test_a_missing_server_is_refused_before_the_gate
                  ; test_case "a server behind env is asked" `Quick
                      test_a_server_behind_env_is_asked
                  ; test_case "a relative server is read from the project root" `Quick
                      test_a_relative_server_is_read_from_the_project_root
                  ; test_case "what is refused first" `Quick test_what_is_refused_first ]
      ; "project root", [ test_case "the clone, not the Keeper root" `Quick
                            test_root_is_the_clone_not_the_keeper_root
                        ; test_case "the nearest marker" `Quick test_root_is_the_nearest_marker
                        ; test_case "no marker is not the Keeper root" `Quick
                            test_no_marker_is_not_the_keeper_root
                        ; test_case "a marker above the Keeper root is out of reach" `Quick
                            test_a_marker_above_the_keeper_root_is_out_of_reach
                        ; test_case "a file outside the Keeper root is refused" `Quick
                            test_a_file_outside_the_keeper_root_is_refused
                        ; test_case "a language without a project file is rooted at its checkout"
                            `Quick test_a_language_without_a_project_file_is_rooted_at_its_checkout
                        ; test_case "a file outside every checkout has no root" `Quick
                            test_a_file_outside_every_checkout_has_no_root
                        ; test_case "python is rooted at its project or else its checkout" `Quick
                            test_python_is_rooted_at_its_project_or_else_its_checkout ]
      ; "operator route", [ test_case "the operator's route asks in the sandbox" `Quick
                              test_the_operators_route_asks_in_the_sandbox
                          ; test_case "the route refuses a malformed query before the guest"
                              `Quick test_the_route_refuses_a_malformed_query_before_the_guest ] ]
  | _ -> failwith "expected real masc_exec_shim binary path"
