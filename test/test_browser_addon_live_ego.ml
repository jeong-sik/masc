open Alcotest
module Ego = Masc.Browser_addon_live_ego
module Peer = Masc.Browser_ego_peer
module Owner = Masc.Browser_addon_owner
module W = Masc.Browser_addon_wire
module Broker = Masc.Browser_addon_downloads
module B = Browser_lane
let ok = function Ok value -> value | Error detail -> fail detail
let write path text = Out_channel.with_open_bin path (fun channel -> output_string channel text)
let read path = In_channel.with_open_bin path In_channel.input_all
let lines path = if Sys.file_exists path then List.filter ((<>) "") (String.split_on_char '\n' (read path)) else []

let configuration text = Browser_configuration.parse (Otoml.Parser.from_string text)
let profiled name profile_id = Browser_configuration.Profiled_space {name; profile_id}
let test_the_table_declares_a_space () =
  let table space = "[browser.live.ego]\ncommand = \"/opt/ego-browser\"\n" ^ space in
  List.iter (fun (name, text, declared) ->
    match configuration (table text) with
    | Ok {Browser_configuration.live_ego = Some {command; space}; _} ->
      check string (name ^ ": command") "/opt/ego-browser" command;
      check bool name true (space=declared)
    | Ok _ -> fail "the ego table was not read"
    | Error detail -> fail detail)
    [ "name and profile", "\n[browser.live.ego.space]\nname = \"masc\"\nprofile = \"p0\"\n", Some (profiled "masc" "p0");
      "an agent Space by number", "\n[browser.live.ego.space]\nagent_space_id = 9\n", Some (Browser_configuration.Agent_space 9);
      "the operator's Space, inline", "space = { operator_space_id = 0 }\n", Some (Browser_configuration.Claim_operator_space 0);
      "a table without a Space declares none", "", None ];
  (match configuration "[browser.live]\n" with
   | Ok {Browser_configuration.live_ego = None; _} -> ()
   | Ok _ -> fail "no table configured an ego connection"
   | Error detail -> fail detail);
  let forms = "name with profile, or agent_space_id, or operator_space_id" in
  List.iter (fun (name, text, refusal) ->
    check (result reject string) name (Error refusal) (Result.map ignore (configuration text)))
    [ "no command", "[browser.live.ego]\n[browser.live.ego.space]\nagent_space_id = 9\n",
      "browser.live.ego.command is required when the table is configured";
      "a relative command", "[browser.live.ego]\ncommand = \"ego-browser\"\n",
      "browser.live.ego.command must be a non-empty absolute path";
      "a name alone, the way a Space was once named", table "space = \"masc\"\n",
      "browser.live.ego.space must be a table that declares " ^ forms;
      "several Spaces in one table", table "[[browser.live.ego.space]]\nagent_space_id = 9\n",
      "browser.live.ego.space must be a table that declares " ^ forms;
      "a name without its Profile", table "[browser.live.ego.space]\nname = \"masc\"\n",
      "browser.live.ego.space must declare " ^ forms ^ ", and nothing else";
      "a mix of forms", table "[browser.live.ego.space]\nname = \"masc\"\nprofile = \"p0\"\nagent_space_id = 9\n",
      "browser.live.ego.space must declare " ^ forms ^ ", and nothing else";
      "a blank Profile", table "[browser.live.ego.space]\nname = \"masc\"\nprofile = \" \"\n",
      "browser.live.ego.space must name a non-empty task space and a non-empty Profile id";
      "a number that is text", table "[browser.live.ego.space]\nagent_space_id = \"9\"\n",
      "browser.live.ego.space agent_space_id must be an integer";
      "a negative Space", table "[browser.live.ego.space]\noperator_space_id = -1\n",
      "browser.live.ego.space must be a nonnegative JavaScript-safe Space ID";
      "a Space beyond the JavaScript-safe range", table "[browser.live.ego.space]\nagent_space_id = 9007199254740992\n",
      "browser.live.ego.space must be a nonnegative JavaScript-safe Space ID" ];
  check (list string) "the worker's arguments carry the declaration as one JSON object"
    ["--live-ego-command";"/opt/ego-browser";"--live-ego-space";{|{"name":"masc","profile":"p0"}|}]
    (Ego.arguments {Browser_configuration.executable="/opt/ego-browser";admission=profiled "masc" "p0"});
  List.iter (fun admission -> check bool "the worker reads back what the supervisor passes" true
    (Browser_configuration.admission_of_json (Browser_configuration.admission_to_json admission)=Ok admission))
    [profiled "masc" "p0"; Browser_configuration.Agent_space 9; Claim_operator_space 0];
  List.iter (fun text -> check bool ("a repeated key is refused: " ^ text) true
    (Result.is_error (Browser_configuration.admission_of_json (Yojson.Safe.from_string text))))
    [{|{"name":"masc","name":"other"}|};{|{"agent_space_id":1,"agent_space_id":1}|};
     {|{"operator_space_id":0,"operator_space_id":0}|}]

let test_an_installation_declares_its_own_space () =
  let module I=Masc.Browser_ego_installation in
  let default={Browser_configuration.command="/opt/ego-browser";space=Some (profiled "workspace" "p0")} in
  let served admission=Ok {Browser_configuration.executable="/opt/ego-browser";admission} in
  let resolve ?(default=default) fields=Result.bind (I.target (`Assoc fields)) (I.resolve ~backend:B.Backend.Ego ~default) in
  check bool "omission alone serves the workspace Space" true (resolve []=served (profiled "workspace" "p0"));
  check bool "an installation's Space replaces the workspace one" true
    (resolve ["space",`Assoc ["name",`String "first Goal";"profile",`String "p1"]]=served (profiled "first Goal" "p1"));
  check bool "an installation's Space needs no workspace one" true
    (resolve ~default:{default with space=None} ["space",`Assoc ["agent_space_id",`Int 52]]
     =served (Browser_configuration.Agent_space 52));
  check bool "with no Space declared in either place no worker starts" true
    (Result.is_error (resolve ~default:{default with space=None} []));
  List.iter (fun value -> check bool "an invalid explicit Space never resolves to the workspace one" true
    (Result.is_error (resolve ["space",value])))
    [`Null;`String "masc";`Int 52;`Assoc [];`List [`Assoc ["agent_space_id",`Int 52]];`Assoc ["name",`String "masc"];
     `Assoc ["agent_space_id",`Float 52.];`Assoc ["agent_space_id",`Int (-1)];
     `Assoc ["agent_space_id",`Int 1;"operator_space_id",`Int 1]];
  check bool "a duplicate space field is refused" true
    (Result.is_error (resolve ["space",`Assoc ["agent_space_id",`Int 1];"space",`Assoc ["agent_space_id",`Int 2]]))

let failure_name = function
  | Peer.Exited {code; _} -> Printf.sprintf "exited %d" code
  | Peer.Signaled signal -> "signaled " ^ Process_exit_text.signal_name signal
  | Peer.Timed_out -> "timed out" | Peer.Output_exceeded -> "output exceeded"
  | Peer.Unobserved _ -> "unobserved" | Peer.Unstarted _ -> "unstarted"

let test_a_run_answers_both_streams_or_why_not () =
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    let run ?(timeout_s=5.) ?(stdin="") script =
      Ego.run_command ~env ~timeout_s ~stdin ~command:"/bin/sh" ["-c"; script] in
    (match run ~stdin:"script body" "cat; printf ' to stdout'; printf ' to stderr' >&2" with
     | Ok output ->
       check bool "stdin reached the run" true (String.starts_with ~prefix:"script body" output);
       check bool "stdout and stderr are one output" true
         (String_util.contains_substring output "to stdout" && String_util.contains_substring output "to stderr")
     | Error failure -> fail (failure_name failure));
    let failed name expected result = match result with
      | Ok _ -> failf "%s answered" name
      | Error failure -> check string name expected (failure_name failure) in
    failed "a non-zero exit" "exited 3" (run "printf partial; exit 3");
    (match run "printf partial; exit 3" with
     | Error (Peer.Exited {output; _}) -> check string "its output" "partial" output
     | Ok _ | Error _ -> fail "expected the exit");
    failed "a signal" "signaled SIGTERM" (run "kill -TERM $$");
    failed "output past the limit" "output exceeded"
      (run (Printf.sprintf "head -c %d /dev/zero" (Peer.output_limit_bytes + 1)));
    (* Its script still unwritten, because it reads none of it. A feed and
       drain paired again would end this run at its window, as timed out. *)
    failed "output past the limit from a run that does not read" "output exceeded"
      (run ~stdin:(String.make 1_000_000 'x')
         (Printf.sprintf "head -c %d /dev/zero; sleep 30" (Peer.output_limit_bytes + 1)));
    let started = Eio.Time.now clock in
    failed "a run past its window" "timed out" (run ~timeout_s:0.3 "sleep 30");
    (* The window and the stop grace (2 s), not the run's own 30 s. *)
    check bool "stopped within its window and the stop grace" true (Eio.Time.now clock -. started < 3.);
    (match Ego.run_command ~env ~timeout_s:5. ~stdin:"" ~command:"/nonexistent/ego-browser" [] with
     | Error (Peer.Unstarted _) -> ()
     | Ok _ | Error _ -> fail "a missing command started"))

let test_a_stopped_run_answers_within_the_peers_window () =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command "#!/bin/sh\nexec sleep 30\n"; Unix.chmod command 0o700;
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock env in
      let session = Ego.session ~sw ~env ~command ~directory:root in
      let window_s = 2.5 in
      let started = Eio.Time.now clock in
      check string "the run" "timed out" (match Ego.runner session ~window_s "" with
        | Ok _ -> "answered" | Error failure -> failure_name failure);
      (* Stopping it spends the stop grace inside the window, not after it. *)
      check bool "within the window" true (Eio.Time.now clock -. started < window_s +. 0.5);
      let started = Eio.Time.now clock in
      check string "a window no longer than the stop" "unstarted" (match Ego.runner session ~window_s:1.5 "" with
        | Ok _ -> "answered" | Error failure -> failure_name failure);
      check bool "is refused before the run starts" true (Eio.Time.now clock -. started < 0.5))))

(* A stand-in for the session process: it connects to the loop's socket and
   answers each script with its pid and how many it has run, sleeps past
   the window on "sleep", answers past the output limit on "big <n>", and
   leaves on "exit". *)
let session_stand_in = {|#!/usr/bin/env python3
import json,os,re,socket,sys,time
assert sys.argv[1:3]==['nodejs','-e'],sys.argv
path=json.loads(re.search(r'net\.createConnection\((".*?")\);',sys.argv[3]).group(1))
connection=socket.socket(socket.AF_UNIX);connection.connect(path)
stream=connection.makefile('rw')
count=0
for raw in stream:
    command=json.loads(raw);script=command['script'];count+=1
    if script=='left':
        stream.write(json.dumps({'id':command['id'],'lines':[json.dumps(command['leftMs'])]})+'\n');stream.flush();continue
    if script=='sleep':time.sleep(30)
    if script=='exit':print('leaving');sys.stdout.flush();sys.exit(4)
    lines=['x'*int(script[4:])] if script.startswith('big ') else ['%d %d'%(os.getpid(),count)]
    stream.write(json.dumps({'id':command['id'],'lines':lines})+'\n');stream.flush()
    if script=='answer and leave':sys.exit(0)
|}

(* A stand-in that writes its pid next to itself and never connects, so a
   start is still waiting for it when the start is cancelled. *)
let unconnected_stand_in = {|#!/usr/bin/env python3
import os,pathlib,time
here=pathlib.Path(__file__).resolve().parent
(here/'pid.part').write_text(str(os.getpid()));(here/'pid.part').rename(here/'pid')
time.sleep(30)
|}

let running pid = match Unix.kill pid 0 with
  | () -> true
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false

(* A start cancelled before its process connected stops that process, so
   nothing of the session keeps the connection's switch from ending, and
   the next command starts again. *)
let test_a_cancelled_start_stops_its_process () =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command unconnected_stand_in; Unix.chmod command 0o700;
    let pid_file = Filename.concat root "pid" in
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      (* The cancel waits for the process to run, not for a fixed time,
         because an interpreter behind a version shim starts slowly. *)
      let rec until_running () =
        if not (Sys.file_exists pid_file) then (Eio.Time.sleep clock 0.05; until_running ()) in
      let ended = Eio.Time.with_timeout clock 6. (fun () ->
        Ok (Eio.Switch.run (fun sw ->
          let session = Ego.session ~sw ~env ~command ~directory:root in
          match Eio.Fiber.first
                  (fun () -> `Answered (Ego.runner session ~window_s:10. "count"))
                  (fun () -> until_running (); `Cancelled) with
          | `Answered _ -> Error "the start answered before it was cancelled"
          | `Cancelled ->
            let pid = int_of_string (String.trim (read pid_file)) in
            check bool "the process that would have connected was stopped" false (running pid);
            check bool "its socket was removed" false (Sys.file_exists (Filename.concat root "s"));
            write command session_stand_in;
            let restarted = Ego.runner session ~window_s:5. "count" in
            Ego.end_session session;
            Result.map_error failure_name restarted |> Result.map ignore))) in
      match ended with
      | Ok (Ok ()) -> ()
      | Ok (Error detail) -> failf "the next command after the cancelled start: %s" detail
      | Error `Timeout -> fail "the connection's switch did not end after its start was cancelled"))

(* A fork on a cancelled switch runs nothing, so a start there is refused
   before a process exists instead of waiting for one that never ends. *)
let test_a_start_on_a_cancelled_connection_starts_nothing () =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command unconnected_stand_in; Unix.chmod command 0o700;
    let refused = ref false in
    Eio_main.run (fun env ->
      match Eio.Switch.run (fun sw ->
        let session = Ego.session ~sw ~env ~command ~directory:root in
        Eio.Switch.fail sw Exit;
        match Ego.runner session ~window_s:5. "count" with
        | Ok _ | Error _ -> ()
        | exception Eio.Cancel.Cancelled _ -> refused := true) with
      | () -> fail "the failed connection's switch returned"
      | exception Exit -> ());
    check bool "the start raised the connection's cancellation" true !refused;
    check bool "no process was started" false (Sys.file_exists (Filename.concat root "pid")))

let test_one_process_runs_the_connections_commands () =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command session_stand_in; Unix.chmod command 0o700;
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock env in
      let session = Ego.session ~sw ~env ~command ~directory:root in
      let run ?(window_s=5.) script = Ego.runner session ~window_s script in
      let kind ?window_s script = match run ?window_s script with Ok _ -> "answered" | Error failure -> failure_name failure in
      let held script = match run script with
        | Ok output -> (match String.split_on_char ' ' (String.trim output) with
          | [pid; count] -> pid, int_of_string count
          | _ -> failf "%s answered %S" script output)
        | Error failure -> failf "%s: %s" script (failure_name failure) in
      let started_at () = Ego.sdk_process_started_at session in
      check bool "no process has started before the first script" true (Option.is_none (started_at ()));
      let first, one = held "count" in
      let first_started = started_at () in
      let again, two = held "count" in
      check string "one process runs both scripts" first again;
      check bool "and both answer with its start time" true (Option.is_some first_started && started_at () = first_started);
      check (pair int int) "and keeps what it holds between them" (1, 2) (one, two);
      (match run ~window_s:5. "left" with
       | Ok output ->
         let left = int_of_string (String.trim output) in
         check bool "a script learns the time left before its run is stopped" true (left > 0 && left < 5000)
       | Error failure -> failf "left: %s" (failure_name failure));
      check (result string string) "a run without a window has no stop time" (Ok "null")
        (Result.map String.trim (Ego.native_runner session "left") |> Result.map_error failure_name);
      check bool "the socket is gone once the process connected" false (Sys.file_exists (Filename.concat root "s"));
      let started = Eio.Time.now clock in
      check string "a script past its window" "timed out" (kind ~window_s:3. "sleep");
      check bool "is stopped within its window" true (Eio.Time.now clock -. started < 3.5);
      check bool "and no process runs after it" true (Option.is_none (started_at ()));
      let next, count = held "count" in
      check bool "the next script starts another process" true (next <> first);
      check bool "which has another start time" true (Option.is_some (started_at ()) && started_at () <> first_started);
      check int "which holds nothing yet" 1 count;
      check string "an answer past the output limit" "output exceeded" (kind (Printf.sprintf "big %d" (Peer.output_limit_bytes + 1)));
      (match run "exit" with
       | Error (Peer.Exited {code; output}) ->
         check int "a process that left" 4 code;
         check bool "says what it wrote" true (String_util.contains_substring output "leaving")
       | Ok _ | Error _ -> fail "expected the process to have left");
      let leaving, _ = held "answer and leave" in
      (match Eio.Time.with_timeout clock 5. (fun () ->
         while Option.is_some (started_at ()) do Eio.Time.sleep clock 0.01 done; Ok ()) with
       | Ok () -> ()
       | Error `Timeout -> fail "a process that left between two scripts is still told of as running");
      let after, count = held "count" in
      check bool "a script after the process left runs in another" true (after <> leaving);
      check int "which starts with it" 1 count;
      let started = Eio.Time.now clock in
      Ego.end_session session;
      check bool "a process that leaves its loop is not waited out" true (Eio.Time.now clock -. started < 1.))))

(* ego-browser as the worker runs it: [--version], and [nodejs -e] with
   the session loop, which this stand-in plays: it connects to the loop's
   socket and answers each script by the step its first line names. *)
let ego = {|#!/usr/bin/env python3
import json,os,pathlib,re,socket,sys,time
root=pathlib.Path(__file__).resolve().parent
mode=(root/'mode').read_text()
if sys.argv[1:]==['--version']:
    if mode=='no-version':
        print('ego-browser: not signed in');sys.exit(3)
    print('ego-browser 0.6.0.16\n  chromium 154.0.8037.44\n  node v24.21.0');sys.exit(0)
assert sys.argv[1:3]==['nodejs','-e'],sys.argv
with open(root/'processes','a') as log:log.write(str(os.getpid())+'\n')
path=json.loads(re.search(r'net\.createConnection\((".*?")\);',sys.argv[3]).group(1))
connection=socket.socket(socket.AF_UNIX);connection.connect(path)
stream=connection.makefile('rw')
own_folder=pathlib.Path(path).parent
state=json.dumps({'url':'https://fixture.test/','title':'Fixture','viewport':{'width':800,'height':600}})
def run(script,answer):
    lines=script.split('\n')
    step=lines[0].removeprefix('// masc-ego: ')
    args=json.loads(json.loads(next(l for l in lines if l.startswith('const args = JSON.parse(')).removeprefix('const args = JSON.parse(').removesuffix(');')))
    with open(root/'steps','a') as log:log.write(step+'\n')
    # missing: ego no longer lists the bound Space, so taskSpace throws for
    # every step bound to it; reopening by name makes Space 52.
    # A step bound by number answers that number: the claimed Space is 36.
    bound=re.search(r'taskSpace\((\d+)',script)
    space_id=int(bound.group(1)) if bound else (52 if (root/'reopened').exists() else 51)
    if (root/'gone').exists() and step not in ['space.inspect','space.numbering','space.named','space.open','space.status','space.claim']:
        answer(error='task space not found: 51',unopened=True);return
    # ego ends the process without a word when a step opens a Space whose task
    # the operator ended; a finish may lose its answer the same way.
    if (mode,step) in [('operator-ended','tabs.list'),('lost-finish','space.finish')]:sys.exit(0)
    if step=='space.inspect':
        if mode in ['inspect-fails-by-name','inspect-fails-by-number','inspect-fails-operator']:answer(error='listing unavailable')
        # A claim makes the operator's Space the agent's, until its task ends.
        elif mode in ['user-owned','operator-claim','operator-claim-again','operator-claim-unanswered','operator-claim-folder-stays']:
            answer([{'id':36,'createdBy':'user','ownership':'agent' if (root/'claimed').exists() else 'user'}])
        else:answer([])
    elif step=='space.numbering':
        # The process that counts the Spaces: ego lite is the parent of the SDK
        # process, which here is the worker unless a case runs one for it.
        ego=root/'ego'
        answer(int(ego.read_text()) if ego.exists() else os.getppid())
    elif step=='space.claim':
        # The process ends during the claim: once before ego made it, then after.
        if mode=='operator-claim-unanswered' and not (root/'lost').exists():(root/'lost').write_text('');sys.exit(0)
        (root/'claimed').write_text('')
        if mode=='operator-claim-unanswered':sys.exit(0)
        # The worker removes screenshots only, so this keeps the session's folder there.
        if mode=='operator-claim-folder-stays':(own_folder/'kept').mkdir()
        answer({'spaceId':args['spaceId'],'name':'masc','ownership':'agent'})
    elif step=='space.named':
        # The Profile of each Space ego lists under the declared name, before it is opened.
        # The same listing as space.inspect reads: unreadable there, unreadable here.
        if mode=='inspect-fails-by-name':answer(error='listing unavailable')
        else:answer({'exists':[{'id':51,'profileId':'p0','ownership':'agent'}],
            'exists-elsewhere':[{'id':51,'profileId':'other','ownership':'agent'}]}.get(mode,[]))
    elif step=='space.open':
        # What taskSpace was asked for: a name or a number, and the Profile.
        asked=re.search(r'taskSpace\((\d+|"[^"]*")(?:, \{profileId: ("[^"]*")\})?\)',script)
        with open(root/'opened','a') as log:log.write(asked.group(1)+'|'+str(asked.group(2))+'\n')
        if mode=='in-use':answer(error='EGO_TASK_SPACE_NAME_IN_USE: masc')
        # ego refuses a Profile for a Space that exists (ego 0.6.4.31).
        elif mode=='exists' and asked.group(2):answer(error='taskSpace profileId only applies when creating a new task space; "masc" already exists')
        else:answer({'spaceId':int(asked.group(1)) if asked.group(1).isdigit() else space_id,'name':'masc','ownership':'agent'})
    elif step=='space.profile':
        answer(['other'] if mode=='wrong-profile' else ['p0'])
    elif step=='tabs.list':
        answer([{'label':'p1','targetId':'T1','openedBy':'agent','title':'Fixture','url':'https://fixture.test/','active':True,'dialog':None,'dialogUnread':None}])
    elif step=='page.capture':
        path=pathlib.Path(args['path'])
        path.write_bytes(b'\x89PNG\r\n\x1a\nfixture')
        (root/'captures').write_text(str(path.parent))
        # What a capture stopped part way leaves behind.
        (path.parent/'ego-capture-51-99.png').write_bytes(b'left')
        answer({'label':'p1','path':str(path),'before':{'answer':state},'after':{'answer':state}})
    elif step=='page.read':
        # late: done after the caller stopped waiting; retire: still running when the worker retires.
        time.sleep({'late':2.5,'retire':30}.get(mode,0))
        answer({'label':'p1','answer':{'answer':json.dumps({'url':'https://fixture.test/','title':'Fixture','text':'hi','chars':2,'truncated':False})}})
    elif step=='page.open':
        answer({'label':'p2','error':None,'tab':{'url':args['url'],'title':'Opened','active':True},'downloads':[]})
    elif step=='page.goto':
        answer({'error':None,'tab':{'url':args['url'],'title':'Moved'},'downloads':[]})
    elif step=='page.target':
        answer({'answer':json.dumps({'url':'https://fixture.test/','point':{'x':0.25,'y':0.5},
            'viewport':{'documentId':'d1','width':800,'height':600,'scrollX':0,'scrollY':0}})})
    elif step=='page.target_input':
        (root/'clicked').write_text(json.dumps([args['target'],args['cursor']]))
        answer({'urlBefore':'https://fixture.test/','receipt':{},'error':None,
            'tab':{'url':'https://fixture.test/','title':'Fixture'}})
    elif step=='page.native_workflow':
        if mode=='recovery':
            assert args['label']=='p1' and args['tabId']==1
            selector=args['steps'][0]['selector']
            with open(root/'recovery-inputs','a') as log:log.write(selector+'\n')
            completed=[{'index':0,'method':'click','receipt':{}}]
            if selector=='#dialog':
                dialog={'type':'alert','message':'check'}
                completed[0]['receipt']={'dialog':dialog}
                answer({'completed':completed,'effectStarted':True,'completedEffect':True,'inputReleased':False,
                    'failure':{'index':0,'method':'click','message':'answer dialog','dialog':dialog}})
            else:
                assert selector=='#continue'
                answer({'completed':completed,'effectStarted':True,'completedEffect':True,'inputReleased':True,'failure':None,
                    'urlBefore':'https://fixture.test/','url':'https://fixture.test/','title':'Fixture',
                    'snapshot':'root','truncated':False,'chars':4})
            return
        time.sleep(0.03)
        answer({'completed':[],'effectStarted':False,'completedEffect':False,'inputReleased':True,'failure':None,
            'urlBefore':'https://fixture.test/','url':'https://fixture.test/','title':'Fixture','snapshot':'root','truncated':False,'chars':4})
    elif step=='page.dialog':answer({'dialog':{'type':'alert','message':'check'}})
    elif step=='page.activate':
        answer({'spaceId':51,'label':'p1','targetId':'T1','urlBefore':'https://fixture.test/',
            'url':'https://fixture.test/','title':'Fixture','active':True,
            'window':{'windowId':7,'stateBefore':'normal','stateAfter':'normal','restored':False}})
    elif step=='page.pointer':
        page={'answer':json.dumps({'url':'https://fixture.test/','title':'Fixture','scrollX':0,'scrollY':0})}
        (root/'clicked').write_text(json.dumps([args['x'],args['y'],args['button'],args['cursor']]))
        answer({'guard':page,'receipt':page,'error':None,'sdkAnswer':{}})
    elif step=='page.touch':
        # A tap the ego connection serves (since #49295) reaches the space as
        # this step, carrying start and moves in viewport pixels. The test
        # reads the marker back to prove the touch left the worker.
        page={'answer':json.dumps({'url':'https://fixture.test/','title':'Fixture','scrollX':0,'scrollY':0})}
        (root/'touched').write_text(step)
        answer({'guard':page,'receipt':page,'error':None,'sdkAnswer':{}})
    elif step=='page.downloads':
        # What the page's download wait saved: <downloads>/<id>, in folders
        # no one else may write, as ego's saveAs makes them.
        folder=pathlib.Path(args['downloads'])
        for level in (folder.parent,folder):level.mkdir(mode=0o700,exist_ok=True)
        ident='1b000000-0000-4000-8000-0000000000d1';saved=folder/ident
        saved.write_text('report');(root/'downloaded').write_text(str(saved))
        answer({'since':'2026-10-23T09:00:00.000Z','rows':[{'id':ident,'label':'p1','source':'native_download','url':'https://fixture.test/report.txt',
            'suggestedFilename':'report.txt','state':'completed','path':str(saved),'reason':None}]})
    elif step=='page.upload':
        # Ego receives the worker's copies; the peer records staged metadata.
        paths=[pathlib.Path(path) for path in args['paths']]
        (root/'uploaded').write_text(json.dumps([str(path) for path in paths]))
        answer({'error':None,'dialog':None,'tab':{'url':'https://fixture.test/','title':'Fixture'}})
    elif step=='space.status':
        if (root/'gone').exists():answer([{'spaceId':9,'name':'other','ownership':'agent'}])
        else:answer([{'spaceId':51,'name':'Renamed native Space','ownership':'user' if mode=='operator-ended' else 'agent'}])
    elif step=='space.finish':
        kept=args['keep']
        # ego ended the task, which gives the Space back to the operator, and the answer is lost.
        if mode=='operator-claim-again' and not (root/'lost').exists():
            (root/'claimed').unlink();(root/'lost').write_text('');answer(error='the answer was lost');return
        answer({'spaceId':space_id,'closedSpace':not kept,'keptManagedLabels':kept,
            'closedManagedLabels':[label for label in ['p1','p2'] if label not in kept],'preservedUnmanagedCount':0})
    else:answer(error='unexpected step '+step)
for raw in stream:
    command=json.loads(raw);out=[]
    def answer(value=None,error=None,unopened=False):
        frame={'ok':True,'value':value} if error is None else {'ok':False,'error':error}
        if unopened:frame['spaceOpen']='failed'
        out.append('masc-ego-result '+json.dumps(frame))
    run(command['script'],answer)
    stream.write(json.dumps({'id':command['id'],'lines':out})+'\n');stream.flush()
|}

let answered = function
  | W.Issue_result (Ok (B.Answered json)) -> json
  | W.Issue_result (Ok (B.Lane_absent | Timed_out | Refused _ | Rejected_before_effect _)) | W.Issue_result (Error _)
  | Snapshot_result _ | Download_reply _ | Poll_result _ | Receipt | Service_refusal _ ->
    fail "the ego connection did not answer"

(* The declaration the worker is started with: the operator's own Space
   (number 36, claimed back through take_over) in some scenarios, a named
   Space in a declared Profile in the others. *)
let declared_space = function
  | "operator-claim" | "operator-claim-again" | "operator-claim-unanswered" | "operator-claim-folder-stays" ->
    Browser_configuration.Claim_operator_space 36
  | "inspect-fails-by-number" -> Browser_configuration.Agent_space 36
  | "inspect-fails-operator" -> Browser_configuration.Claim_operator_space 36
  | _ -> Browser_configuration.Profiled_space {name="masc"; profile_id="p0"}

(* The ways a connection ends: its task is finished and closed, finished with
   Pages kept, finished without an answer, or ended by the operator, and ego
   dropped the Space, which shows when the worker is asked about it. *)
let ends_of_a_connection = ["finished";"kept";"lost-finish";"operator-ended";"dropped"]

(* The ways a claim of the operator's Space goes: ego answers it, answers a
   second one after a finish without an answer, leaves twice without a word, or
   answers it and the session's folder cannot be removed. *)
let claims_of_a_space =
  ["operator-claim";"operator-claim-again";"operator-claim-unanswered";"operator-claim-folder-stays"]

let scenario mode =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  (* The connection's screenshot directory is made below here, so what is left
     of it after the run can be seen. It is not under [root], whose real path
     would make the session socket's path longer than a socket's. *)
  let temporary = Filename.temp_dir ~temp_dir:"/tmp" ~perms:0o700 "ego-tmp-" "" in
  (* The rest of that folder of this process is the repository that ends a
     client's walk up. *)
  let screenshot_directories () =
    Sys.readdir (Runtime_process_folder.temp_dir ()) |> Array.to_list
    |> List.filter (fun name -> not (String.equal name ".git")) in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root; Fs_compat.remove_tree temporary) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command ego; Unix.chmod command 0o700;
    write (Filename.concat root "mode") mode;
    Filename.set_temp_dir_name temporary;
    let entered = ref false in
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      let owner = ok (Owner.create ~incarnation:"0b000000-0000-4000-8000-000000000071") in
      ok (Owner.attach_downloads owner (ok (Broker.create ~directory:root)));
      ok (Owner.attach_uploads owner (ok (Masc.Browser_addon_uploads.create ~directory:root)));
      let dispatch command = Owner.dispatch owner {W.incarnation=Owner.incarnation owner;command} in
      let work () =
        entered := true;
        let clock = Eio.Stdenv.clock env in
        let published () = ok (Masc.Browser_addon_observation.decode_snapshot (Owner.snapshot owner)) in
        let take_over () = dispatch (W.Issue {route=B.Live_route None;
          verb=B.Page_act (B.Action.Control B.Action.Take_over);actor=None;timeout_sec=30.;only_if_idle=false}) in
        let reopening = `Assoc ["ok",`Bool true;"data",`Assoc ["action",`String "take_over";"spaceName",`String "masc";"reopening",`Bool true]] in
        let ego_plays mode = write (Filename.concat root "mode") mode in
        let reopened () =
          let rec connected deadline = match B.connected_clients () with
            | [client] -> client
            | [] ->
                if Eio.Time.now clock > deadline then fail "the reopened Space did not connect"
                else (Eio.Time.sleep clock 0.05; connected deadline)
            | _ -> fail "the reopened Space connected more than one client" in
          connected (Eio.Time.now clock +. 10.) in
        if List.mem mode ends_of_a_connection then (
          let issue ?(only_if_idle=false) (client:B.client_info) verb = dispatch (W.Issue {route=B.Live_route (Some client.client_id);verb;
            actor=Some "keeper/live-fixture";timeout_sec=B.default_timeout_sec;only_if_idle}) in
          let finish keep = B.Page_act (B.Action.Control (B.Action.Finish_space (B.Action.Keep_labels keep))) in
          let client = match B.connected_clients () with [client] -> client | _ -> fail "expected one ego client" in
          let gone = Filename.concat root "gone" in
          if mode = "dropped" then write gone "";
          let answer = answered (match mode with
            | "operator-ended" -> issue client B.Tabs_list
            | "dropped" -> issue ~only_if_idle:true client (B.Page_act (B.Action.Control B.Action.Space_status))
            | "kept" -> issue client (finish ["p1"])
            | _ -> issue client (finish [])) in
          if mode = "dropped" then Sys.remove gone;
          check bool "the command says whether it went through" (mode = "finished" || mode = "kept")
            (Yojson.Safe.Util.member "ok" answer = `Bool true);
          check bool "whoever has its answer is offered no connection" true (B.connected_clients () = []);
          check bool "and finds the reason" true
            (match mode, (published ()).unavailable with
             | ("finished" | "dropped"), [Masc.Browser_addon_observation.Ego_space_missing {space="masc";space_id=51;_}]
             | ("kept" | "operator-ended"), [Ego_user_owned_name {space="masc";ids=[51];_}]
             | "lost-finish", [Ego_end_unconfirmed {space="masc";space_id=51;_}] -> true
             | _ -> false);
          check bool "the worker keeps serving" false (Owner.is_retired owner);
          (match mode with
           | "kept" | "operator-ended" | "lost-finish" ->
             (* The operator still holds the Space when it is asked for. *)
             ego_plays "user-owned";
             check bool "a Space the operator holds is not taken by a worker that only names it" true
               (match take_over () with
                | W.Service_refusal {disposition=W.Not_started;_} -> true
                | W.Service_refusal {disposition=W.Outcome_unknown;_}
                | W.Receipt|W.Issue_result _|Snapshot_result _|Download_reply _|Poll_result _ -> false);
             check bool "and nothing is offered in its place" true (B.connected_clients () = [])
           | "finished" ->
             (* The name is taken between the look and the opening. *)
             ego_plays "in-use";
             let reason = (published ()).unavailable in
             check bool "the name was free when it was asked for" true (answered (take_over ()) = reopening);
             let rec told_again deadline =
               if (published ()).unavailable <> reason then
                 if Eio.Time.now clock > deadline then fail "a Space that did not open again was not reported"
                 else (Eio.Time.sleep clock 0.05; told_again deadline) in
             told_again (Eio.Time.now clock +. 10.)
           | _ -> ());
          check bool "the worker still waits for the next take_over" false (Owner.is_retired owner);
          ego_plays "normal";
          write (Filename.concat root "reopened") "";
          check bool "take_over without a clientId opens a free name again" true (answered (take_over ()) = reopening);
          let again = reopened () in
          check bool "it is another connection, to the Space ego has for that name now" true
            (again.client_id <> client.client_id && again.space = Some {B.id=52;name="masc"});
          check bool "and it can be worked in" true
            (Yojson.Safe.Util.member "ok" (answered (issue again B.Tabs_list)) = `Bool true);
          ignore (answered (issue again (finish [])));
          check bool "only tasks that were all closed retire without a doubt" (mode = "finished") (dispatch W.Retire = W.Receipt))
        else if mode = "missing" then (
          let client = match B.connected_clients () with [client] -> client | _ -> fail "expected one ego client" in
          let issue verb = dispatch (W.Issue {route=B.Live_route (Some client.client_id);verb;
            actor=Some "keeper/live-fixture";timeout_sec=B.default_timeout_sec;only_if_idle=false}) in
          ignore (answered (issue B.Tabs_list));
          (* The Space is closed inside ego, outside masc. *)
          write (Filename.concat root "gone") "";
          let refused = answered (issue B.Tabs_list) in
          check bool "the step did nothing" true
            (Yojson.Safe.Util.member "effectPhase" refused=`String "not_started");
          check bool "the step names the Space as missing and opens no replacement" true
            (String_util.contains_substring (Yojson.Safe.Util.(member "error" refused |> to_string)) "no replacement was opened");
          let rec ended deadline = match B.connected_clients (), (published ()).unavailable with
            | [], [Masc.Browser_addon_observation.Ego_space_missing {space="masc";space_id=51;observed_at}]
              when observed_at > 0. -> ()
            | _ ->
                if Eio.Time.now clock > deadline then fail "the connection to a missing Space did not end with its record"
                else (Eio.Time.sleep clock 0.05; ended deadline) in
          ended (Eio.Time.now clock +. 10.);
          check bool "the worker keeps serving" false (Owner.is_retired owner);
          check bool "nothing opened a Space on its own" false
            (List.length (List.filter (String.equal "space.open") (lines (Filename.concat root "steps"))) > 1);
          Sys.remove (Filename.concat root "gone");
          write (Filename.concat root "reopened") "";
          check bool "take_over without a clientId reopens the configured name" true (answered (take_over ())=reopening);
          let client = reopened () in
          check bool "the new connection serves the Space ego made for the configured name" true
            (client.space=Some {B.id=52;name="masc"});
          check bool "the missing record is gone" true ((published ()).unavailable=[]);
          ignore (answered (dispatch (W.Issue {route=B.Live_route (Some client.client_id);
            verb=B.Page_act (B.Action.Control (B.Action.Finish_space (B.Action.Keep_labels [])));
            actor=None;timeout_sec=B.default_timeout_sec;only_if_idle=false})));
          (* The reopened Space was completed; the lost one never was, so
             retirement keeps the files and says which Space it could not settle. *)
          check bool "retirement still settles the connection whose Space ego lost" true
            (match dispatch W.Retire with
             | W.Service_refusal {disposition=W.Outcome_unknown;message} ->
                 String_util.contains_substring message "ego task space 51 was gone from ego before its connection ended"
             | W.Service_refusal {disposition=W.Not_started;_}
             | W.Receipt|W.Issue_result _|Snapshot_result _|Download_reply _|Poll_result _ -> false))
        else if List.mem mode claims_of_a_space then (
          let label = "id 36" in
          check bool "the worker keeps serving" false (Owner.is_retired owner);
          check bool "the exact unavailability is published" true
            (match (ok (Masc.Browser_addon_observation.decode_snapshot (Owner.snapshot owner))).unavailable with
             | [Masc.Browser_addon_observation.Ego_user_owned_name {space;ids=[36];observed_at}] -> space = label && observed_at > 0.
             | [] | _::_ -> false);
          check bool "the SDK child has exited before serving" true
            (List.for_all (fun text -> not (running (int_of_string text))) (lines (Filename.concat root "processes")));
          check (list string) "its temporary directory is gone before serving" [] (screenshot_directories ());
          (* The operator returns the Space; the lane reclaims it through
             take_over without a clientId and reconnects on its own. Each cycle
             starts an SDK process, so the wait is on the clock, not on
             scheduler passes. *)
          let served () =
            let client = reopened () in
            check bool "the reclaimed client serves the declared Space" true (client.space=Some {B.id=36;name="masc"});
            check bool "the published refusal is gone" true ((published ()).unavailable=[]);
            client in
          let reclaimed () =
            check bool "the reclaim receipt names the Space it took back" true
              (answered (take_over ())=`Assoc ["ok",`Bool true;"data",`Assoc ["action",`String "take_over";"spaceId",`Int 36;
                "spaceName",`String "masc";"reclaimed",`Bool true]]);
            served () in
          let unanswered () =
            check bool "a claim without an answer is not told as refused" true
              (match take_over () with
               | W.Service_refusal {disposition=W.Outcome_unknown;_} -> true
               | W.Service_refusal {disposition=W.Not_started;_}
               | W.Receipt|W.Issue_result _|Snapshot_result _|Download_reply _|Poll_result _ -> false) in
          let found_by_the_worker () =
            let reason = (published ()).unavailable in
            unanswered ();
            check bool "the reason from before the claim does not stand" true ((published ()).unavailable <> reason);
            (* ego had not made that claim, so its list shows the operator again. *)
            let rec told_again deadline = match (published ()).unavailable with
              | [Masc.Browser_addon_observation.Ego_user_owned_name {ids=[36];_}] -> ()
              | [] | _ :: _ ->
                  if Eio.Time.now clock > deadline then fail "the Space the operator still holds was not reported"
                  else (Eio.Time.sleep clock 0.05; told_again deadline) in
            told_again (Eio.Time.now clock +. 10.);
            (* ego made this one. Nobody asks again, and the Space opens. *)
            unanswered ();
            served () in
          let finish (client:B.client_info) = answered (dispatch (W.Issue {route=B.Live_route (Some client.client_id);
            verb=B.Page_act (B.Action.Control (B.Action.Finish_space (B.Action.Keep_labels [])));
            actor=None;timeout_sec=B.default_timeout_sec;only_if_idle=false})) in
          let client = if mode = "operator-claim-unanswered" then found_by_the_worker () else reclaimed () in
          let client = if mode <> "operator-claim-again" then client else (
            check bool "nobody knows whether the finish went through" true
              (Yojson.Safe.Util.member "ok" (finish client) = `Bool false
               && match (published ()).unavailable with
                  | [Masc.Browser_addon_observation.Ego_end_unconfirmed {space="masc";space_id=36;_}] -> true
                  | [] | _ :: _ -> false);
            (* It did, and the Space is the operator's again, so it is claimed again. *)
            reclaimed ()) in
          (* A reclaimed connection retires the way any connected run does:
             the Space is completed first, so its settlement is not an
             error at retirement. *)
          ignore (finish client);
          check bool "only an end that nobody confirmed leaves a doubt at retirement" (mode <> "operator-claim-again")
            (dispatch W.Retire = W.Receipt))
        else (
        let client = match B.connected_clients () with [client] -> client | _ -> fail "expected one ego client" in
        check string "browser" "ego_lite" (B.browser_name client.browser);
        check string "transport" "ego_task_space" (B.live_transport_to_string client.transport);
        check bool "the exact configured name reaches the owned live client" true
          (client.space=Some {B.id=51;name="masc"});
        check string "ego lite's version" "0.6.0.16" client.version;
        check string "Chromium's version" "154.0.8037.44" client.engine_version;
        let issue ?(timeout_sec=B.default_timeout_sec) verb = dispatch (W.Issue {route=B.Live_route (Some client.client_id);verb;
          actor=Some "keeper/live-fixture";timeout_sec;only_if_idle=false}) in
        let tab_list = answered (issue B.Tabs_list) in
        let tab=match Yojson.Safe.Util.(tab_list |> member "data" |> to_list) with
          | [tab] -> tab | _ -> fail "expected one observed tab" in
        check int "observed tab" 1 Yojson.Safe.Util.(tab |> member "id" |> to_int);
        check bool "native Page context reaches the owned live client" true
          (Yojson.Safe.Util.member "egoPage" tab = `Assoc ["label",`String "p1";
            "targetId",`String "T1";"openedBy",`String "agent"]);
        let published_space_observation () =
          let value=match dispatch W.Snapshot with
            | W.Snapshot_result value -> value
            | W.Receipt|W.Issue_result _|Download_reply _|Poll_result _|Service_refusal _ ->
                fail "expected worker observation" in
          let published=ok (Masc.Browser_addon_observation.decode_snapshot value) in
          match published.client_rows with
          | [row] -> Yojson.Safe.Util.member "spaceObservation" row
          | _ -> fail "expected original live client" in
        check string "attachment SDK ownership is in the ordinary worker snapshot" "agent"
          Yojson.Safe.Util.(published_space_observation () |> member "ownership" |> to_string);
        let finished () = List.mem "space.finish" (lines (Filename.concat root "steps")) in
        let retirement_unconfirmed () = match dispatch W.Retire with
          | W.Service_refusal {disposition=W.Outcome_unknown;_} -> true
          | W.Service_refusal {disposition=W.Not_started;_}
          | W.Receipt|W.Issue_result _|Snapshot_result _|Download_reply _|Poll_result _ -> false in
        let clock = Eio.Stdenv.clock env in
        if mode = "late" then (
          check bool "the caller stops waiting for a slow read" true
            (match issue ~timeout_sec:1. (B.Page_read {tab_id=Some 1;max_chars=None;links=false}) with
             | W.Issue_result (Ok B.Timed_out) -> true
             | W.Issue_result (Ok (B.Answered _ | Lane_absent | Refused _ | Rejected_before_effect _) | Error _)
             | Snapshot_result _ | Download_reply _ | Poll_result _ | Receipt | Service_refusal _ -> false);
          check string "its late result does not end the connection" (Yojson.Safe.to_string tab_list)
            (Yojson.Safe.to_string (answered (issue B.Tabs_list)));
          check bool "retirement reports retained backend" true (retirement_unconfirmed ());
          check bool "retirement preserves the task" false (finished ()))
        else if mode = "exists" then (
          (* Once it is open nothing differs from a Space ego just made; it is left as it was found. *)
          check bool "retirement reports retained backend" true (retirement_unconfirmed ());
          check bool "retirement preserves the task" false (finished ()))
        else if mode = "retire" then Eio.Switch.run (fun sw ->
          let reading = Eio.Fiber.fork_promise ~sw (fun () ->
            issue ~timeout_sec:5. (B.Page_read {tab_id=Some 1;max_chars=None;links=false})) in
          Eio.Time.sleep clock 0.5;
          let started = Eio.Time.now clock in
          check bool "retirement stops a running read and retains backend" true (retirement_unconfirmed ());
          check bool "within the SDK stop grace" true (Eio.Time.now clock -. started < 10.);
          check bool "retirement preserves the task" false (finished ());
          ignore (Eio.Promise.await_exn reading))
        else if mode = "recovery" then (
          let field=Yojson.Safe.Util.member in
          let workflow selector=B.Page_native_workflow (ok (B.Native_workflow.of_json (`Assoc [
            "tabId",`Int 1;"expectedUrl",`String "https://fixture.test/";"maxChars",`Int 1000;
            "steps",`List [`Assoc ["method",`String "click";"selector",`String selector]]]))) in
          let first=answered (issue (workflow "#dialog")) in
          check bool "original dialog input retains its partial outcome" true
            (field "ok" first=`Bool false && field "effectPhase" first=`String "partial");
          ignore(answered (issue (B.Page_act (B.Action.On_tab {tab_id=1;interaction=B.Action.Accept_dialog None}))));
          check string "the interrupted input is reported unconfirmed" "release_uncertain"
            (Yojson.Safe.Util.to_string (field "inputReadiness" (field "data" first)));
          let continued=answered (issue (workflow "#continue")) in
          let data=field "data" continued in
          check bool "the next real input runs without any confirmation" true
            (field "ok" continued=`Bool true && field "tabId" data=`Int 1
              && field "inputReleased" data=`Bool true && field "completedEffect" data=`Bool true);
          check string "and settles the input readiness" "command_settled"
            (Yojson.Safe.Util.to_string (field "inputReadiness" data));
          check (list string) "original input was never replayed" ["#dialog";"#continue"]
            (lines (Filename.concat root "recovery-inputs"));
          ignore(answered (issue (B.Page_act (B.Action.Control (B.Action.Finish_space (B.Action.Keep_labels []))))));
          check bool "completed recovery fixture retires cleanly" true (dispatch W.Retire=W.Receipt))
        else (
        let shot = answered (issue (B.Page_capture {tab_id=1;options=None})) in
        check string "the screenshot" (Base64.encode_string "\137PNG\r\n\026\nfixture")
          Yojson.Safe.Util.(shot |> member "data" |> member "data" |> to_string);
        (* The start time of the SDK process that ran a command changes from run
           to run, so it is taken out before the rest is compared. *)
        let process_and_rest label = function
          | `Assoc ["ok",ok;"data",`Assoc (readiness :: ("sdkProcessStartedAt",`Float started) :: rest)] ->
            started, Yojson.Safe.to_string (`Assoc ["ok",ok;"data",`Assoc (readiness :: rest)])
          | payload -> failf "%s has no SDK process start time: %s" label (Yojson.Safe.to_string payload) in
        let opened_at, opened = process_and_rest "a new tab"
            (answered (issue (B.Page_act (B.Action.Open_tab {url="https://fixture.test/channel";reach=B.Action.Anywhere})))) in
        check string "a new tab" {|{"ok":true,"data":{"inputReadiness":"command_settled","tabId":2,"action":"open_tab","created":true,"url":"https://fixture.test/channel","title":"Opened","active":true}}|}
          opened;
        let moved_at, moved = process_and_rest "a move on it"
            (answered (issue (B.Page_goto {url="https://fixture.test/next";tab_id=Some 2}))) in
        check string "a move on it" {|{"ok":true,"data":{"inputReadiness":"command_settled","tabId":2,"action":"goto","url":"https://fixture.test/next","title":"Moved"}}|}
          moved;
        let clicked_at, clicked = process_and_rest "a click"
            (answered (issue (B.Page_interact {tab_id=1;expected_url=Some "https://fixture.test/";action=B.Click "#send"}))) in
        check string "a click" {|{"ok":true,"data":{"inputReadiness":"command_settled","tabId":1,"action":"click","selector":"#send","urlBefore":"https://fixture.test/","url":"https://fixture.test/","title":"Fixture"}}|}
          clicked;
        check bool "one SDK process ran the three commands, and every answer says when it started" true
          (opened_at = moved_at && moved_at = clicked_at);
        check string "where ego clicked, and the label beside its cursor names the actor"
          {|["#send", "MASC \u00b7 keeper/live-fixture \u00b7 click"]|} (read (Filename.concat root "clicked"));
        let workflow=ok (B.Native_workflow.of_json (`Assoc ["tabId",`Int 1;
          "expectedUrl",`String "https://fixture.test/";"steps",`List [];"maxChars",`Int 1000])) in
        let receipt=answered (issue ~timeout_sec:0.001 (B.Page_native_workflow workflow)) in
        check string "SDK-owned wait outlives the transport reply window" "root"
          Yojson.Safe.Util.(receipt |> member "data" |> member "snapshot" |> to_string);
        check string "composition action contract" "workflow"
          Yojson.Safe.Util.(receipt |> member "data" |> member "action" |> to_string);
        check string "composition starting URL contract" "https://fixture.test/"
          Yojson.Safe.Util.(receipt |> member "data" |> member "urlBefore" |> to_string);
        (* A download the page saved reaches the caller as a grant of this
           connection's route, never as a path, and is published from it. *)
        let actor = "keeper/live-fixture" and route = B.Live_route (Some client.client_id)
        and verb = B.Page_downloads {tab_id=1} in
        let row = match Yojson.Safe.Util.(answered (issue verb) |> member "data" |> member "downloads" |> to_list) with
          | [row] -> row | rows -> failf "%d downloads were listed" (List.length rows) in
        check bool "the worker keeps the file's path" true (Yojson.Safe.Util.member "path" row = `Null);
        let id = Yojson.Safe.Util.(row |> member "artifact" |> member "downloadGrant" |> to_string) in
        (match dispatch (W.Download_claim {id;actor;route;verb}) with
         | W.Download_reply (Broker.Snapshot descriptor) ->
           let snapshot = ok (Broker.snapshot_path ~directory:root ~snapshot_id:descriptor.snapshot_id) in
           check string "the snapshot holds what the page saved" "report" (read snapshot);
           let receipt = ok (Masc.Browser_download_artifact.publish ~base_path:root snapshot) in
           check bool "the publication is committed" true (dispatch (W.Download_commit {id;actor;route;verb;receipt}) = W.Receipt);
           check bool "and the grant released" true (dispatch (W.Download_release {id;actor;route;verb}) = W.Receipt)
         | W.Download_reply (Broker.Published _) | W.Issue_result _ | Snapshot_result _
         | Poll_result _ | Receipt | Service_refusal _ -> fail "the grant was not claimed for this connection");
        (* An upload staged for this connection's route reaches ego as the
           worker's own copies, and they stay until the space has ended. *)
        let source = Filename.concat root "note.txt" in
        write source "hello"; Unix.chmod source 0o600;
        let upload = B.Page_act (B.Action.On_tab {tab_id=1;interaction=B.Action.Upload {target=B.Action.File_input "#file";paths=[source]}}) in
        let grant = "0b000000-0000-4000-8000-000000000072" in
        check bool "the upload is staged for this connection" true
          (dispatch (W.Upload_stage {id=grant;actor;route;verb=upload}) = W.Receipt);
        (match Owner.dispatch_upload owner ~id:grant ~actor ~route ~verb:upload with
         | W.Issue_result (Ok (B.Answered json)) ->
           check string "the staged files handed to the SDK" {|[{"name":"note.txt","size":5}]|}
             (Yojson.Safe.to_string Yojson.Safe.Util.(json |> member "data" |> member "chosen"))
         | W.Issue_result (Ok (B.Lane_absent | Timed_out | Refused _ | Rejected_before_effect _)) | W.Issue_result (Error _)
         | Snapshot_result _ | Download_reply _ | Poll_result _ | Receipt | Service_refusal _ ->
           fail "the staged upload did not reach ego");
        let copies = List.map Yojson.Safe.Util.to_string
            (Yojson.Safe.Util.to_list (Yojson.Safe.from_string (read (Filename.concat root "uploaded")))) in
        check bool "ego was given the worker's copies" true
          (copies <> [source] && List.for_all Sys.file_exists copies);
        let activated=answered (issue (B.Page_interact {tab_id=1;expected_url=Some "https://fixture.test/";action=B.Activate_tab})) in
        let activation_data=Yojson.Safe.Util.member "data" activated in
        check bool "native activation crosses the worker boundary with its observed window" true
          Yojson.Safe.Util.(member "active" activation_data = `Bool true
            && member "stateAfter" (member "window" activation_data) = `String "normal");
        let tapped = answered (issue (B.Page_interact {tab_id=1;expected_url=Some "https://fixture.test/";action=B.Tap_at {point={x=0.5;y=0.5};viewport={document_id="d1";width=800.;height=600.;scroll_x=0.;scroll_y=0.}}})) in
        check string "a tap reaches ego as its touch step" "page.touch"
          (read (Filename.concat root "touched"));
        (* The peer adds refsInvalidated to the touch receipt
           (lib/browser_ego_peer.ml:2200-2202), and the receipt becomes the
           answer's data, so it is read there and not at the top level. *)
        check bool "the tap answer reports snapshot refs invalidated" true
          Yojson.Safe.Util.(tapped |> member "data" |> member "refsInvalidated" = `Bool true);
        ignore (answered (issue (B.Page_act (B.Action.Control B.Action.Space_status))));
        check string "explicit refresh reaches ordinary connection observations" "Renamed native Space"
          Yojson.Safe.Util.(published_space_observation () |> member "spaceName" |> to_string);
        if mode="retained" then (
          check bool "retirement reports unconfirmed file cleanup" true (retirement_unconfirmed ());
          check bool "transport retirement never finishes the task" false (finished ()))
        else (
          let completed=answered (issue (B.Page_act (B.Action.Control (B.Action.Finish_space (B.Action.Keep_labels []))))) in
          check bool "explicit completion observes native Space closure" true
            Yojson.Safe.Util.(completed |> member "data" |> member "nativeReceipt" |> member "closedSpace" |> to_bool);
          check bool "explicit completion ran" true (finished ());
          check bool "retirement cleans a confirmed closed Space" true (dispatch W.Retire = W.Receipt));
        check bool "no client is left" true (B.connected_clients () = []))) in
      let failure = try Ego.run ~backend:Browser_lane.Backend.Ego ~env ~owner ~downloads:(Broker.downloads_directory ~directory:root) {Browser_configuration.executable=command; admission=declared_space mode} work; None with
        | Invalid_argument detail | Sys_error detail -> Some detail in
      (match mode, failure with
       | ("normal" | "retained" | "late" | "retire" | "recovery" | "operator-claim" | "operator-claim-again"
         | "operator-claim-unanswered" | "operator-claim-folder-stays" | "missing" | "exists"
         | "finished" | "kept" | "lost-finish" | "operator-ended" | "dropped"), None -> ()
       | ("normal" | "retained" | "late" | "retire" | "recovery" | "operator-claim" | "operator-claim-again"
         | "operator-claim-unanswered" | "operator-claim-folder-stays" | "missing" | "exists"
         | "finished" | "kept" | "lost-finish" | "operator-ended" | "dropped"), Some detail -> failf "the connection failed: %s" detail
       | ("no-version" | "in-use" | "inspect-fails-by-name" | "wrong-profile" | "exists-elsewhere" | "user-owned" | "inspect-fails-by-number" | "inspect-fails-operator"), Some detail ->
         let why = match mode with
           | "no-version" -> "not signed in"
           | "wrong-profile" | "exists-elsewhere" -> "declared Profile"
           | "user-owned" -> "operator_space_id"
           | "inspect-fails-by-name" | "inspect-fails-by-number" | "inspect-fails-operator" -> "listing could not be read"
           | _ -> "EGO_TASK_SPACE_NAME_IN_USE" in
         (* The refusal is printed: a start that ended for another reason,
            such as a version probe that timed out, reads differently. *)
         if not (String_util.contains_substring detail why) then
           failf "%s was refused without saying %S: %s" mode why detail
       | _, None -> failf "%s started" mode
       | _, Some detail -> failf "%s: %s" mode detail);
      check bool "owner input is fenced at the end" true (Owner.is_retired owner));
    let steps = lines (Filename.concat root "steps") in
    let processes = List.length (lines (Filename.concat root "processes")) in
    (match mode, screenshot_directories () with
     | "operator-claim-folder-stays", left -> check int "the folder of the claim is still there" 1 (List.length left)
     | _, left -> check (list string) "nothing is left of the screenshot directory" [] left);
    match mode with
    | "recovery" ->
      check bool "recovery caller work ran" true !entered;
      check int "same session process handles recovery and resumed input" 1 processes;
      check int "only original and new input reached the SDK workflow" 2
        (List.length (List.filter (String.equal "page.native_workflow") steps));
      check int "dialog was answered once" 1 (List.length (List.filter (String.equal "page.dialog") steps))
    | "normal"|"retained" ->
      check bool "caller work ran" true !entered;
      let dispatched name = List.length (List.filter (String.equal name) steps) in
      check int "the native selector input is dispatched once" 1 (dispatched "page.target_input");
      check int "the native workflow is dispatched once" 1 (dispatched "page.native_workflow");
      check int "selector input has no extra DOM target resolution" 0 (dispatched "page.target");
      check int "selector input has no MASC coordinate replay" 0 (dispatched "page.pointer");
      check int "one ego process ran them all" 1 processes;
      check bool "only confirmed closure removes the published download" (mode="retained")
        (Sys.file_exists (read (Filename.concat root "downloaded")));
      check bool "upload copies require confirmed closure" (mode="retained")
        (List.exists (fun copy -> Sys.file_exists (Yojson.Safe.Util.to_string copy))
           (Yojson.Safe.Util.to_list (Yojson.Safe.from_string (read (Filename.concat root "uploaded")))));
      let captures = read (Filename.concat root "captures") in
      check string "ego writes a screenshot where no Keeper's command enters"
        (Runtime_process_folder.temp_dir ()) (Filename.dirname captures);
      check bool "the screenshot directory is removed, with what a stopped capture left" false
        (Sys.file_exists captures);
      check (list string) "taskSpace got the declared name and Profile" ["\"masc\"|\"p0\""] (lines (Filename.concat root "opened"))
    | "late" ->
      check bool "caller work ran" true !entered;
      check (list string) "steps" ["space.inspect"; "space.numbering"; "space.named"; "space.open"; "space.profile"; "tabs.list"; "page.read"; "tabs.list"] steps;
      check int "a late answer keeps the process" 1 processes
    | "retire" ->
      check bool "caller work ran" true !entered;
      check (list string) "steps" ["space.inspect"; "space.numbering"; "space.named"; "space.open"; "space.profile"; "tabs.list"; "page.read"] steps;
      check int "no process restarts merely to finish" 1 processes
    | "no-version" ->
      check bool "caller work never ran" false !entered;
      check (list string) "no script ran" [] steps;
      check int "no session process started" 0 processes
    | "user-owned" | "inspect-fails-by-number" | "inspect-fails-operator" ->
      check bool "caller work never ran" false !entered;
      check (list string) "the listing is the only step: the Space is neither opened nor claimed" ["space.inspect"] steps
    | "operator-claim" | "operator-claim-again" | "operator-claim-unanswered" | "operator-claim-folder-stays" ->
      check bool "caller work ran" true !entered;
      (* Every take_over looks before it claims, and the worker looks after it. *)
      let claimed = ["space.inspect";"space.claim";"space.inspect"] and served = ["space.numbering";"space.open";"space.finish"] in
      let asked = match mode with
        | "operator-claim-again" -> claimed @ served @ claimed @ served
        | "operator-claim-unanswered" -> claimed @ claimed @ served
        | _ -> claimed @ served in
      let count step = List.length (List.filter (String.equal step) asked) in
      check (list string) "a Space declared by its number is inspected by it, claimed, opened by it and not Profile-checked"
        ("space.inspect" :: asked) steps;
      check (list string) "taskSpace was asked for the number, with no Profile"
        (List.init (count "space.open") (fun (_ : int) -> "36|None")) (lines (Filename.concat root "opened"));
      check int "each SDK session ran its own process" (1 + 2 * count "space.claim") processes
    | "wrong-profile" ->
      check bool "caller work never ran" false !entered;
      check (list string) "ego listed no Space of the name and made one; its Profile, read back, is another"
        ["space.inspect";"space.numbering";"space.named";"space.open";"space.profile"] steps;
      check (list string) "the declared Profile went to taskSpace" ["\"masc\"|\"p0\""] (lines (Filename.concat root "opened"))
    | "exists" ->
      check bool "caller work ran" true !entered;
      check (list string) "a Space that is already there is looked up, opened and read back"
        ["space.inspect"; "space.numbering"; "space.named"; "space.open"; "space.profile"; "tabs.list"] steps;
      check (list string) "taskSpace got the listed number and no Profile, because ego refuses a Profile for a Space that exists"
        ["51|None"] (lines (Filename.concat root "opened"))
    | "exists-elsewhere" ->
      check bool "caller work never ran" false !entered;
      check (list string) "a Space that lives in another Profile is not opened" ["space.inspect";"space.numbering";"space.named"] steps
    | "inspect-fails-by-name" ->
      check bool "caller work never ran" false !entered;
      check (list string) "without the listing taskSpace is not called: it could make the Space in another Profile"
        ["space.inspect";"space.numbering";"space.named"] steps
    | "missing" ->
      check bool "caller work ran" true !entered;
      check (list string) "the failed step's lookup ends the connection; only take_over opens again"
        ["space.inspect";"space.numbering";"space.named";"space.open";"space.profile";"tabs.list";"tabs.list";"space.status";
         "space.inspect";"space.inspect";"space.numbering";"space.named";"space.open";"space.profile";"space.finish"] steps;
      check int "the look of take_over and the reopened connection run their own processes" 3 processes
    | "finished" | "kept" | "lost-finish" | "operator-ended" | "dropped" ->
      check bool "caller work ran" true !entered;
      let opened = ["space.inspect";"space.numbering";"space.named";"space.open";"space.profile"] in
      (* Each take_over looks before anything else, and only one that finds
         the name free opens it. *)
      let asked = "space.inspect" in
      check (list string) "the end is sent once, and only take_over opens again"
        (opened @ (match mode with
         | "finished" -> ["space.finish";asked;"space.inspect";"space.numbering";"space.named";"space.open"]
         | "kept" -> ["space.finish";asked]
         | "lost-finish" -> ["space.finish";"space.status";asked]
         | "dropped" -> ["space.status"]
         | _ -> ["tabs.list";"space.status";asked])
         @ (asked :: opened) @ ["tabs.list";"space.finish"]) steps
    | _ ->
      check bool "caller work never ran" false !entered;
      check (list string) "a stale listing preserves the open refusal" ["space.inspect";"space.numbering";"space.named";"space.open"] steps)

(* An earlier case's process manager leaves a SIGCHLD handler that interrupts this wait. *)
let rec reaped pid = match Unix.waitpid [] pid with
  | _, status -> status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> reaped pid

(* The worker starts again over the same ego, and then over one that started
   anew and counts its Spaces from 1 again. A process has one owner for its whole
   life, so each worker is a process of its own, as a real restart makes it.
   What the first one saw goes to the others in a file. The stand-in names a
   process of this case as the ego it belongs to. *)
type worker = First | Again | Over_a_new_ego

let worker_name = function First -> "first" | Again -> "again" | Over_a_new_ego -> "over-a-new-ego"

let worker_of_name name = match List.find_opt (fun worker -> worker_name worker = name) [First; Again; Over_a_new_ego] with
  | Some worker -> worker
  | None -> failf "no worker is called %S" name

let restarted_worker worker ~root ~temporary =
  Filename.set_temp_dir_name temporary;
  let seen = Filename.concat root "seen" in
  let first_worker () = match lines seen with
    | [client; tab] -> ok (B.client_id_of_string client), B.Page_read {tab_id=Some (int_of_string tab);max_chars=None;links=false}
    | _ -> fail "the first worker left no numbers" in
  let work client issue = match worker with
    | First ->
      (match Yojson.Safe.Util.(answered (issue client B.Tabs_list) |> member "data" |> to_list) with
       | [tab] -> write seen (Printf.sprintf "%s\n%d\n" (B.client_id_to_string client) Yojson.Safe.Util.(tab |> member "id" |> to_int))
       | _ -> fail "expected one tab")
    | Again ->
      let earlier, read = first_worker () in
      check string "the worker that started again has the Space under the same number"
        (B.client_id_to_string earlier) (B.client_id_to_string client);
      check string "and the tab under its own, without a listing" "hi"
        Yojson.Safe.Util.(answered (issue earlier read) |> member "data" |> member "text" |> to_string)
    | Over_a_new_ego ->
      let earlier, read = first_worker () in
      check bool "a Space of the same number and name in an ego that started anew is another one" false
        (String.equal (B.client_id_to_string earlier) (B.client_id_to_string client));
      check bool "and the old number reaches nothing" true (match issue earlier read with
        | W.Issue_result (Ok (B.Answered _)) -> false
        | W.Issue_result (Ok (B.Lane_absent | Timed_out | Refused _ | Rejected_before_effect _)) | W.Issue_result (Error _)
        | Snapshot_result _ | Download_reply _ | Poll_result _ | Receipt | Service_refusal _ -> true) in
  let directory = Filename.concat root (worker_name worker) in
  Unix.mkdir directory 0o700;
  let worked = ref false in
  Eio_main.run (fun env ->
    Time_compat.set_clock (Eio.Stdenv.clock env);
    let owner = ok (Owner.create ~incarnation:"0b000000-0000-4000-8000-000000000073") in
    ok (Owner.attach_downloads owner (ok (Broker.create ~directory)));
    let dispatch command = Owner.dispatch owner {W.incarnation=Owner.incarnation owner;command} in
    Eio.Switch.run (fun sw ->
      let asked, settle = Eio.Promise.create () in
      (* A Keeper that has the numbers can ask the moment the Space is listed. *)
      Eio.Fiber.fork_daemon ~sw (fun () ->
        let rec listed () = match B.connected_clients () with
          | [client] -> client.client_id
          | [] -> Eio.Fiber.yield (); listed ()
          | _ :: _ -> fail "expected one ego client" in
        work (listed ()) (fun client_id verb -> dispatch (W.Issue {route=B.Live_route (Some client_id);verb;
          actor=Some "keeper/live-fixture";timeout_sec=B.default_timeout_sec;only_if_idle=false}));
        Eio.Promise.resolve settle ();
        `Stop_daemon);
      Ego.run ~backend:Browser_lane.Backend.Ego ~env ~owner ~downloads:(Broker.downloads_directory ~directory)
        {Browser_configuration.executable=Filename.concat root "ego-browser"; admission=declared_space "restarted"} (fun () ->
          Eio.Promise.await asked;
          worked := true;
          ignore (dispatch W.Retire))));
  check bool "the worker did its work" true !worked

let restarted () =
  let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "owned-live-ego-" "") in
  let temporary = Filename.temp_dir ~temp_dir:"/tmp" ~perms:0o700 "ego-tmp-" "" in
  let ego_process = ref None in
  let stop_ego () = Option.iter (fun pid -> Unix.kill pid Sys.sigkill; ignore (reaped pid)) !ego_process; ego_process := None in
  let start_ego () =
    let pid = Unix.create_process "sleep" [|"sleep";"300"|] Unix.stdin Unix.stdout Unix.stderr in
    ego_process := Some pid;
    write (Filename.concat root "ego") (string_of_int pid) in
  Fun.protect ~finally:(fun () -> stop_ego (); Fs_compat.remove_tree root; Fs_compat.remove_tree temporary) (fun () ->
    let command = Filename.concat root "ego-browser" in
    write command ego; Unix.chmod command 0o700;
    write (Filename.concat root "mode") "restarted";
    let run worker =
      let name = worker_name worker in
      let pid = Unix.create_process Sys.executable_name [|Sys.executable_name;"--worker";name;root;temporary|]
        Unix.stdin Unix.stdout Unix.stderr in
      check bool ("worker " ^ name) true (reaped pid = Unix.WEXITED 0) in
    start_ego ();
    run First;
    run Again;
    stop_ego (); start_ego ();
    run Over_a_new_ego)

let child mode () =
  let pid = Unix.create_process Sys.executable_name [|Sys.executable_name;"--case";mode|] Unix.stdin Unix.stdout Unix.stderr in
  check bool ("isolated ego case " ^ mode) true (reaped pid = Unix.WEXITED 0)

let () =
  match Sys.argv with
  | [|_; "--case"; "restarted"|] -> restarted ()
  | [|_; "--case"; mode|] -> scenario mode
  | [|_; "--worker"; name; root; temporary|] -> restarted_worker (worker_of_name name) ~root ~temporary
  | _ -> run "browser_addon_live_ego" [
    "ego", [
      test_case "the table declares a Space" `Quick test_the_table_declares_a_space;
      test_case "an installation's Space replaces the workspace one" `Quick test_an_installation_declares_its_own_space;
      test_case "a run answers both streams, or why not" `Quick test_a_run_answers_both_streams_or_why_not;
      test_case "a stopped run answers within the peer's window" `Quick test_a_stopped_run_answers_within_the_peers_window;
      test_case "one process runs the connection's commands" `Quick test_one_process_runs_the_connections_commands;
      test_case "a cancelled start stops its process" `Quick test_a_cancelled_start_stops_its_process;
      test_case "a start on a cancelled connection starts nothing" `Quick test_a_start_on_a_cancelled_connection_starts_nothing;
      test_case "explicit completion permits worker file cleanup" `Quick (child "normal");
      test_case "retirement preserves Space and browser-backed files" `Quick (child "retained");
      test_case "an unconfirmed input does not stop the next real input, which is not a replay" `Quick (child "recovery");
      test_case "a result delivered after the caller stopped waiting does not end the connection" `Quick (child "late");
      test_case "retirement stops a running command and preserves the Space" `Quick (child "retire");
      test_case "an ego that names no version fails the start" `Quick (child "no-version");
      test_case "a named Space the operator owns is refused and never claimed" `Quick (child "user-owned");
      test_case "an operator Space declared by number is claimed by take_over and opened by number" `Quick (child "operator-claim");
      test_case "it is claimed again when nobody knows whether its finish went through" `Quick (child "operator-claim-again");
      test_case "a claim without an answer is told as not known, and ego's list decides what follows" `Quick (child "operator-claim-unanswered");
      test_case "a claim that worked says so when the session's folder stays behind" `Quick (child "operator-claim-folder-stays");
      test_case "a Space in another Profile than declared fails the start" `Quick (child "wrong-profile");
      test_case "a declared Space that is already there is opened by the number it is listed with" `Quick (child "exists");
      test_case "a declared Space that is there in another Profile is not opened" `Quick (child "exists-elsewhere");
      test_case "a missing Space ends its connection until take_over reopens the name" `Quick (child "missing");
      test_case "a worker that starts again has the same numbers while ego runs, and others once ego started anew" `Quick (child "restarted");
      test_case "a finished Space ends its connection with the answer, and its name opens again" `Quick (child "finished");
      test_case "a Space finished with Pages kept is the operator's until its name is free" `Quick (child "kept");
      test_case "a finish that lost its answer ends the connection and is not sent again" `Quick (child "lost-finish");
      test_case "a Space whose task the operator ended ends its connection" `Quick (child "operator-ended");
      test_case "a Space that ego dropped ends its connection when the worker is asked about it" `Quick (child "dropped");
      test_case "a stale listing preserves the SDK refusal" `Quick (child "in-use");
      test_case "a named Space is not opened when the listing is unreadable" `Quick (child "inspect-fails-by-name");
      test_case "a Space declared by number is not opened when the listing is unreadable" `Quick (child "inspect-fails-by-number");
      test_case "an operator Space is not opened when the listing is unreadable" `Quick (child "inspect-fails-operator") ] ]
