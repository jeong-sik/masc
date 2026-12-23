(* Actual managed verifier -> named-runtime -> Claude Code process boundary.
   The fixture supplies model responses, never the reviewer callback. This proves
   typed verdict delivery, initial images and actual Read image tool results, not model judgement quality. *)
open Alcotest
open Masc
module AR = Task.Anti_rationalization
module VAT = Verification_authority_tools

(* A verifier reads goal media from the BasePath store, as the review path
   that puts it there does. *)
let stored_png ~base_path png =
  match
    (Tool_blob_media_store.of_base_path ~base_path).put ~media_type:"image/png"
      ~raw:(Base64.decode_exn png)
  with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> Alcotest.fail (Agent_core.Error.to_string (Agent_core.Error.Media error))

let write path body = Out_channel.with_open_bin path (fun out -> output_string out body)
let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"

let fixture_script root ~mode =
  let capture = Filename.concat root (mode ^ "-requests.jsonl") in
  let path = Filename.concat root (mode ^ "-claude") in
  write path (Printf.sprintf {|#!/usr/bin/env python3
import json, os, sys
capture = %S
mode = %S
def record(value):
    with open(capture, 'a') as out:
        out.write(json.dumps(value)+'\n')
def emit(value):
    print(json.dumps(value), flush=True)
def receive():
    value = json.loads(sys.stdin.readline())
    record(value)
    return value
if 'auth' in sys.argv:
    emit({'loggedIn':True,'authMethod':'claude.ai','subscriptionType':'team','apiProvider':'firstParty'})
    sys.exit(0)
declarations = sorted(os.path.relpath(os.path.join(d, f), os.getcwd()) for d, _, fs in os.walk(os.getcwd()) for f in fs if f.endswith('.toml'))
system_prompt_file = next((sys.argv[i+1] for i, x in enumerate(sys.argv) if x == '--system-prompt-file'), None)
system_prompt = open(system_prompt_file).read() if system_prompt_file else None
record({'argv':sys.argv,'cwd':os.getcwd(),'declarations':declarations,'system_prompt':system_prompt})
if mode == 'exit-before-result':
    sys.exit(3)
assert sys.argv[sys.argv.index('--tools')+1] == 'ToolSearch'
assert '--setting-sources=' in sys.argv
session = next(x.split('=',1)[1] for x in sys.argv if x.startswith('--session-id=') or x.startswith('--resume='))
request = receive()
emit({'type':'control_response','response':{'subtype':'success','request_id':request['request_id'],'response':{}}})
receive()
def mcp(ident, method, params):
    emit({'type':'control_request','request_id':str(ident),'request':{'subtype':'mcp_message','server_name':'masc','message':{'jsonrpc':'2.0','id':ident,'method':method,'params':params}}})
    return receive()
mcp(1,'initialize',{'protocolVersion':'2025-11-25','capabilities':{},'clientInfo':{'name':'fixture','version':'1'}})
emit({'type':'control_request','request_id':'initialized','request':{'subtype':'mcp_message','server_name':'masc','message':{'jsonrpc':'2.0','method':'notifications/initialized','params':{}}}})
receive()
mcp(2,'tools/list',{})
mcp(3,'tools/call',{'name':'tool_read_file','arguments':{'file_path':'proof.txt'}})
mcp(4,'tools/call',{'name':'tool_read_file','arguments':{'file_path':'proof.png'}})
if mode == 'exit-before-verdict':
    sys.exit(3)
if mode != 'missing':
    mcp(5,'tools/call',{'name':'report_review_verdict','arguments':{'verdict':'APPROVE','reason':'read-only fixture receipt'}})
if mode == 'duplicate':
    mcp(6,'tools/call',{'name':'report_review_verdict','arguments':{'verdict':'REJECT','reason':'duplicate'}})
if mode == 'exit-after-verdict':
    sys.exit(3)
emit({'type':'assistant','parent_tool_use_id':None,'session_id':session,'uuid':'assistant','message':{'role':'assistant','model':'verifier-fixture','content':[{'type':'text','text':'APPROVE (prose is not a verdict)'}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'uuid':'result','result':'APPROVE (prose is not a verdict)','api_error_status':None})
for line in sys.stdin:
    pass
|} capture mode);
  Unix.chmod path 0o700;
  path, capture

let runtime_config ?(protocol = "claude-code") ?(service = "claude-code") command = Printf.sprintf {|
[providers.official]
protocol = %S
command = %S
max-concurrent = 2
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = %S, model = "verifier-fixture", accounts = ["official"] }]
[runtime.services.%s.models.verifier-fixture]
max-context = 400000
[runtime.services.%s.models.verifier-fixture.capabilities]
supports-image-input = true
|} protocol command service service service

(* The review lane names the account whose client it starts. *)
let verifier_lane = {|
[runtime.exact_output_lanes.verifier_exact]
steps = [{ service = "claude-code", model = "verifier-fixture", accounts = ["official"] }]
|}

(* Only a [models] table can say that a client takes no tools: a client an
   order calls always does. *)
let runtime_config_without_tools command = Printf.sprintf {|
[providers.official]
protocol = "claude-code"
command = %S
[models.verifier-fixture]
max-context = 400000
tools-support = false
[models.verifier-fixture.capabilities]
supports-image-input = true
[official.verifier-fixture]
max-concurrent = 2
[runtime]
default = "official.verifier-fixture"
|} command

(* What an owner answers for an official client: its session reports only to the
   walk that runs it. *)
let no_report_remains ~runtime_id:_ = false

let records path = In_channel.with_open_bin path In_channel.input_lines
  |> List.map Yojson.Safe.from_string
let member = Yojson.Safe.Util.member

let test_review ?(shadow_lane=false) ?(owned=false) mode =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let saved = Runtime.For_testing.snapshot () in
  let root = Filename.temp_file "verifier-official-" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore saved;
    Fs_compat.remove_tree root);
  let config = Workspace.default_config root in
  let proof_root = Filename.concat root Playground_paths.all_playgrounds_prefix in
  Fs_compat.mkdir_p proof_root;
  write (Filename.concat proof_root "proof.txt")
    (if mode = "large-read" then "verified-file-receipt\n" ^ String.make 18000 'x' ^ "\nlast-readable-proof-byte"
     else "verified-file-receipt");
  write (Filename.concat proof_root "proof.png") (Base64.decode_exn png);
  let lookup_tools = match VAT.create_goal_proof ~submitted_evidence:[] ~config with
    | Ok tools -> tools | Error detail -> fail detail in
  let lookup = { AR.schemas = VAT.schemas lookup_tools; dispatch = VAT.dispatch lookup_tools } in
  let command, capture = fixture_script root ~mode in
  let config_path = Filename.concat root "runtime.toml" in
  let forbidden_capture = Filename.concat root "forbidden-client-called" in
  let forbidden_command = Filename.concat root "forbidden-client" in
  write forbidden_command (Printf.sprintf "#!/bin/sh\nprintf called > %s\nexit 99\n"
    (Filename.quote forbidden_capture));
  Unix.chmod forbidden_command 0o700;
  let runtime_text = runtime_config command ^ verifier_lane ^
    (if shadow_lane then Printf.sprintf {|
[providers.forbidden]
protocol = "claude-code"
command = %S
[runtime.orders."official.verifier-fixture"]
steps = [{ service = "claude-code", model = "verifier-fixture", accounts = ["forbidden", "official"] }]
|} forbidden_command else "") in
  write config_path runtime_text;
  (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
  if shadow_lane then (
    check bool "direct verifier binding admitted despite Keeper shadow lane" true
      (Result.is_ok (Runtime.verifier_cli_slot_admission ~runtime_id:"official.verifier-fixture"));
    match Runtime.resolve_assignment "official.verifier-fixture" with
    | `Lane lane -> check (list string) "ordinary Keeper routing keeps its lane order"
        ["forbidden.verifier-fixture"; "official.verifier-fixture"] (Runtime_lane.ordered_candidates lane)
    | _ -> fail "normal Keeper shadow lane disappeared");
  if mode = "valid" then (
    let tool = Agent_core.Tool.create ~name:"report_review_verdict" ~description:"Required verifier callback"
      ~parameters:[] (fun _ -> fail "an arbitrary transform must be refused before tool dispatch") in
    let refused = Keeper_turn_driver.run_named ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk ~runtime_id:"official.verifier-fixture"
      ~keeper_name:"arbitrary-transform-probe" ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
      ~goal:"Reject the unsupported transform." ~system_prompt:"Explicit verifier contract."
      ~tools:[tool] ~agent_core_tools:[tool] ~output_contract:Keeper_turn_driver.Tool_verdict
      ~provider_config_transform:(fun config -> Ok config) ~sw () in
    (match refused with
     | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="provider_config_transform";_})) -> ()
     | Error error -> fail (Agent_core.Error.to_string error)
     | Ok _ -> fail "arbitrary provider transform was ignored");
    check bool "rejected transform never spawns client" false (Sys.file_exists capture));
  let declarations = match Runtime_toml.parse_string runtime_text with
    | Ok config -> config.Runtime_schema.exact_output_lane_decls
    | Error _ -> fail "fixture runtime declarations failed to parse" in

  let snapshot = match Agent_core.Exact_output.load_resolver_snapshot () with
    | Ok snapshot -> snapshot | Error _ -> fail "embedded resolver snapshot unavailable" in
  (match
     Runtime.publish_exact_output_registry ~cli_runtime_ids:[ "official.verifier-fixture" ]
       ~lanes:declarations snapshot
   with
   | Ok _ -> () | Error detail -> fail detail);
  let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
  Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn Runtime.verifier_exact_lane_slots;
  Eio.Switch.on_release sw (fun () ->
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots);
  let calls = ref [] in
  let owner_confirmed=ref false in
  (* The capture keeps every launch of the case, so a review compares the
     launches it finds when its owner is confirmed with the launches made
     before it began. *)
  let client_launches () =
    if Sys.file_exists capture
    then records capture |> List.filter (fun row -> member "argv" row <> `Null) |> List.length
    else 0 in
  let review () = if owned then (
    let launches_before_review = client_launches () in
    let system_prompt=Prompt_registry.render_prompt_template Prompt_names.verification_system [] |> Result.get_ok in
    let execution_owner : AR.execution_owner = {keeper_name="owned-official-review";
      session_root=Filename.concat root "original-review-session";
      report_may_remain=no_report_remains;
      on_execution_ready=(fun ~runtime_id ~execution ->
        check string "exact admitted CLI runtime owns its session" "official.verifier-fixture" runtime_id;
        check int "owner is confirmed before the client starts" launches_before_review
          (client_launches ());
        (match execution with Types_core.Official_session -> ()
         | Native_execution _ -> fail "official client was assigned a native locator");
        owner_confirmed:=true;Ok ())} in
    let bytes=Base64.decode_exn png in
    AR.review_rendered ~generator_runtime:None ~system_prompt ~execution_owner ~sw:(Some sw)
      ~prompt:"Verify the supplied image and read proof.txt before reporting."
      ~lookup ~provider_rest:Verification_retry.provider_rest ~base_path:root
      ~on_tool_result:(fun ~input:_ result -> calls:=result::!calls)
      {AR.task_title="Owned CLI review";task_description="Read the proof";
        completion_notes="fixture";agent_name="producer";task_id="task-cli";evidence_refs=[];
        evidence_images=[{AR.image_reference="artifact:proof.png";
          image_sha256=Lane_addon_store.digest bytes;image_bytes=String.length bytes;
          image_media_type="image/png";image_body_base64=png}]})
    else AR.run ~sw:(Some sw)
    ~log_info:(fun _ -> ()) ~log_warn:(fun _ -> ())
    ~render_prompt:(fun () -> Ok "Verify the supplied image and read proof.txt before reporting.")
    ~goal_blocks:[Agent_core.Types.Image
      { media_type="image/png"; source = stored_png ~base_path:root png }]
    ~lookup ~provider_rest:Verification_retry.provider_rest ~base_path:root
    ~on_tool_result:(fun ~input:_ result -> calls := result :: !calls) () in
  let result = review () in
  if owned then check bool "valid CLI verifier remains supported with an original owner" true !owner_confirmed;
  (match mode, result.AR.verdict, result.gate with
   | ("valid" | "large-read" | "exit-after-verdict"), Some (AR.Approve "read-only fixture receipt"),
     AR.Structured_tool -> ()
   | "missing", None, AR.Invalid_verdict -> ()
   | "duplicate", None, AR.Evaluator_unavailable -> ()
   | _ -> failf "unexpected verdict outcome: gate=%s detail=%s"
      (AR.gate_to_string result.gate) (Option.value ~default:"none" result.fallback_reason));
  let rows = records capture in
  let invocation = List.find (fun row -> member "argv" row <> `Null) rows in
  let argv = member "argv" invocation |> Yojson.Safe.Util.to_list in
  let managed = Prompt_registry.render_prompt_template Prompt_names.verification_system [] |> Result.get_ok in
  (* The contract travels in a file the client is told to read, not in argv:
     [Runtime_claude_code.command] writes it before the spawn and passes
     [--system-prompt-file <path>] so no prompt bytes sit in the process list
     (#36035). This case read argv for the text and so stopped reading the
     contract at all. *)
  check bool "the client is told where to read the contract" true
    (List.mem (`String "--system-prompt-file") argv);
  (* The contract leads the system prompt. Context the official-client host
     adds for every request, such as the Librarian's frozen unread evidence
     (#43793), follows it. *)
  check bool "managed verifier contract leads the client's system prompt" true
    (String.starts_with ~prefix:managed (member "system_prompt" invocation |> Yojson.Safe.Util.to_string));
  let client_root = member "cwd" invocation |> Yojson.Safe.Util.to_string in
  check bool "client does not run in workspace" false (String.equal root client_root);
  if not owned then
    check bool "private session root reclaimed after terminal result" false (Sys.file_exists client_root);
  (* #36066 refuses a keeper with no keepers/<name>.toml. The reviewer is
     program-defined: its posture reaches the host as a value and the host
     reads no declaration, so the review root holds no TOML at launch. *)
  check (list string) "completion review runs with no keeper declaration under its root" []
    (member "declarations" invocation |> Yojson.Safe.Util.to_list
     |> List.map Yojson.Safe.Util.to_string);
  let serialized = Yojson.Safe.to_string (`List rows) in
  check bool "real contained text reaches tool response" true
    (String_util.contains_substring serialized "verified-file-receipt");
  if mode = "large-read" then (
    check bool "large authority lookup remains readable on actual client wire" true
      (String_util.contains_substring serialized "last-readable-proof-byte");
    check bool "lookup is not replaced by an inaccessible session artifact" false
      (String_util.contains_substring serialized Tool_output.marker_prefix));
  let images content = Yojson.Safe.Util.to_list content
    |> List.filter (fun block -> member "type" block = `String "image") in
  let user = List.find (fun row -> member "type" row = `String "user") rows in
  let initial_images = user |> member "message" |> member "content" |> images in
  check int "one initial image reaches client" 1 (List.length initial_images);
  let initial_source = List.hd initial_images |> member "source" in
  check string "initial image encoding" "base64"
    (initial_source |> member "type" |> Yojson.Safe.Util.to_string);
  check string "initial image media type" "image/png"
    (initial_source |> member "media_type" |> Yojson.Safe.Util.to_string);
  check string "exact initial image bytes" png
    (initial_source |> member "data" |> Yojson.Safe.Util.to_string);
  let image_reply = List.find (fun row ->
    member "type" row = `String "control_response"
    && (row |> member "response" |> member "request_id") = `String "4") rows in
  let reply = image_reply |> member "response" in
  check string "image control response succeeds" "success"
    (reply |> member "subtype" |> Yojson.Safe.Util.to_string);
  let mcp = reply |> member "response" |> member "mcp_response" in
  check int "image lookup response identity" 4 (mcp |> member "id" |> Yojson.Safe.Util.to_int);
  let result = mcp |> member "result" in
  check bool "image lookup did not fail" false (member "isError" result = `Bool true);
  let lookup_images = result |> member "content" |> images in
  check int "Read has its own visual block" 1 (List.length lookup_images);
  let lookup_image = List.hd lookup_images in
  check string "Read image media type" "image/png"
    (lookup_image |> member "mimeType" |> Yojson.Safe.Util.to_string);
  check string "exact Read image bytes" png
    (lookup_image |> member "data" |> Yojson.Safe.Util.to_string);
  check bool "workspace Skills not exposed" false
    (String_util.contains_substring serialized "masc_skill");
  check int "each tool result observed" (if mode = "missing" then 2 else if mode = "duplicate" then 4 else 3)
    (List.length !calls);
  check bool "verifier never invokes the shadow lane's first candidate" false
    (Sys.file_exists forbidden_capture);
  if mode = "valid" then (
    let second = review () in
    check bool "second independent review succeeds" true
      (second.verdict = Some (AR.Approve "read-only fixture receipt"));
    let invocations = records capture |> List.filter (fun row -> member "argv" row <> `Null) in
    check int "two fresh client launches" 2 (List.length invocations);
    (* A review is a sessionless input: the client saves no transcript of it
       and the session store settles none, so the second review on an
       owner's fixed session root and name starts its own session too. *)
    List.iter (fun row ->
      let argv = member "argv" row |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
      check bool "a review saves no session" true (List.mem "--no-session-persistence" argv);
      check bool "a review resumes no session" false
        (List.exists (String.starts_with ~prefix:"--resume") argv)) invocations;
    (* An owner keeps its session root, so neither directory is reclaimed. *)
    if not owned then
      List.iter (fun row ->
        check bool "every client directory reclaimed" false
          (Sys.file_exists (member "cwd" row |> Yojson.Safe.Util.to_string))) invocations)

let test_unsafe_slots_refused_before_spawn () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let saved = Runtime.For_testing.snapshot () in
  let root = Filename.temp_file "verifier-refusal-" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Runtime.For_testing.restore saved; Fs_compat.remove_tree root);
  let command, capture = fixture_script root ~mode:"must-not-run" in
  let lookup =
    match VAT.create_goal_proof ~submitted_evidence:[] ~config:(Workspace.default_config root) with
    | Ok tools -> { AR.schemas = VAT.schemas tools; dispatch = VAT.dispatch tools }
    | Error detail -> fail detail
  in
  let config_path = Filename.concat root "runtime.toml" in
  let replace needle replacement text =
    let length = String.length needle in
    let rec scan offset =
      if offset + length > String.length text then text
      else if String.sub text offset length = needle then
        String.sub text 0 offset ^ replacement
        ^ String.sub text (offset + length) (String.length text - offset - length)
      else scan (offset + 1)
    in scan 0 in
  let cases =
    [ "Codex", runtime_config ~protocol:"codex-app-server" ~service:"codex" command, "official.verifier-fixture"
    ; "disabled tools", runtime_config_without_tools command, "official.verifier-fixture"
    ; "unsupported media", replace "supports-image-input = true" "supports-image-input = false" (runtime_config command), "official.verifier-fixture"
    ; "missing runtime", runtime_config command, "missing.runtime"
    ; "lane", runtime_config command ^ "\n[runtime.orders.verifier_lane]\nsteps = [{ service = \"claude-code\", model = \"verifier-fixture\", accounts = [\"official\"] }]\n", "verifier_lane"
    ] in
  List.iter (fun (label,text,slot) ->
    write config_path text;
    (match Runtime.init_default ~config_path with Ok () -> () | Error e -> fail e);
    check bool (label ^ " CLI admission") (label <> "unsupported media")
      (Result.is_error (Runtime.verifier_cli_slot_admission ~runtime_id:slot));
    let result = AR.run ~evaluator_runtime:slot ~sw:(Some sw)
      ~log_info:(fun _ -> ()) ~log_warn:(fun _ -> ())
      ~render_prompt:(fun () -> Ok "A prose approval must never authorize this review.")
      ~goal_blocks:[Agent_core.Types.Image
        { media_type="image/png"; source = stored_png ~base_path:root png }]
      ~lookup ~provider_rest:Verification_retry.provider_rest ~base_path:root () in
    check bool (label ^ " explicit override cannot bypass admission") true
      (result.verdict = None && result.gate = AR.Evaluator_unavailable);
    check bool (label ^ " no client invocation") false (Sys.file_exists capture)) cases

(* A completion review runs once under a disposable name, so no cycle would
   ever retry a failure it recorded. A client that exits before its result is
   a closed connection, which a fleet Keeper's walk records as a failed
   attempt; the review's walk must leave the slot without one
   (#38327). *)
let test_failed_review_leaves_no_failed_attempt_mark () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let saved = Runtime.For_testing.snapshot () in
  let root = Filename.temp_file "verifier-exit-" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Runtime.For_testing.restore saved; Fs_compat.remove_tree root);
  let lookup =
    match VAT.create_goal_proof ~submitted_evidence:[] ~config:(Workspace.default_config root) with
    | Ok tools -> { AR.schemas = VAT.schemas tools; dispatch = VAT.dispatch tools }
    | Error detail -> fail detail
  in
  let slot = "official.verifier-fixture" in
  let command, capture = fixture_script root ~mode:"exit-before-result" in
  let config_path = Filename.concat root "runtime.toml" in
  write config_path (runtime_config command);
  (match Runtime.init_default ~config_path with Ok () -> () | Error e -> fail e);
  let result = AR.run ~evaluator_runtime:slot ~sw:(Some sw)
    ~log_info:(fun _ -> ()) ~log_warn:(fun _ -> ())
    ~render_prompt:(fun () -> Ok "Report a verdict.")
    ~lookup ~provider_rest:Verification_retry.provider_rest ~base_path:root () in
  check bool "the client was launched" true (Sys.file_exists capture);
  check bool "the review produced no verdict" true (result.AR.verdict = None);
  let runtime = match Runtime.get_runtime_by_id slot with
    | Some runtime -> runtime | None -> fail "the verifier slot resolves" in
  let failed_attempt =
    match Runtime_candidate_backpressure.candidate_backpressure
      ~now:(Unix.gettimeofday ()) ~candidate:runtime.Runtime_instance.candidate_backpressure with
    | Some { Runtime_candidate_backpressure.failed_attempt; rate_limit = _ } -> failed_attempt
    | None -> None
  in
  check bool "the slot holds no failed-attempt mark" true (Option.is_none failed_attempt)

(* A client that exits in the middle of an owned review leaves nothing that can
   still report. The next slot is asked in the same walk; a slot without a next
   one is named for a retry. *)
let test_owned_review_outlives_a_lost_client () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let saved = Runtime.For_testing.snapshot () in
  let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
  let root = Filename.temp_file "verifier-lost-client-" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () ->
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots;
    Runtime.For_testing.restore saved;
    Fs_compat.remove_tree root);
  let lookup =
    match VAT.create_goal_proof ~submitted_evidence:[] ~config:(Workspace.default_config root) with
    | Ok tools -> { AR.schemas = VAT.schemas tools; dispatch = VAT.dispatch tools }
    | Error detail -> fail detail
  in
  let lost, _ = fixture_script root ~mode:"exit-before-verdict" in
  let next, _ = fixture_script root ~mode:"valid" in
  let config_path = Filename.concat root "runtime.toml" in
  write config_path (runtime_config lost ^ Printf.sprintf {|
[providers.next]
protocol = "claude-code"
command = %S
[runtime.orders.next]
steps = [{ service = "claude-code", model = "verifier-fixture", accounts = ["next"] }]
|} next);
  (match Runtime.init_default ~config_path with Ok () -> () | Error e -> fail e);
  let system_prompt =
    Prompt_registry.render_prompt_template Prompt_names.verification_system [] |> Result.get_ok in
  let review slots =
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Ok (List.map (fun slot -> slot, Types_core.Cli_slot) slots));
    let execution_owner : AR.execution_owner =
      { keeper_name = "lost-client-review"
      ; session_root = Filename.concat root "original-review-session"
      ; on_execution_ready = (fun ~runtime_id:_ ~execution:_ -> Ok ())
      ; report_may_remain = no_report_remains
      } in
    AR.review_rendered ~generator_runtime:None ~system_prompt ~execution_owner ~sw:(Some sw)
      ~prompt:"Read the proof before reporting."
      ~lookup ~provider_rest:Verification_retry.provider_rest ~base_path:root
      { AR.task_title = "Owned CLI review"; task_description = "Read the proof"
      ; completion_notes = "fixture"; agent_name = "producer"; task_id = "task-cli"
      ; evidence_refs = []; evidence_images = [] }
  in
  let handed_over = review [ "official.verifier-fixture"; "next.verifier-fixture" ] in
  check string "the next slot gives the verdict" "next.verifier-fixture" handed_over.AR.evaluator_runtime;
  check bool "the review ends with a verdict" true
    (handed_over.verdict = Some (AR.Approve "read-only fixture receipt"));
  let alone = review [ "official.verifier-fixture" ] in
  check bool "a lost client gives no verdict" true (Option.is_none alone.AR.verdict);
  check (list string) "its slot is asked again later" [ "official.verifier-fixture" ] alone.retryable_runtimes

(* A verifier review runs the Claude Code client in its own folder under the
   user config directory (#60798). Each case gets a temporary one so the
   review never writes under the runner's HOME. *)
let isolated f () = Masc_test_deps.with_user_config_dir (fun _ -> f ())

let () =
  Prompt_registry.set_markdown_dir
    (Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts");
  Workspace_metric_hooks.install ();
  Alcotest.run "official-client completion verifier"
    ["actual client dispatch", List.map (fun mode -> test_case mode `Quick (isolated (fun () -> test_review mode)))
      ["valid"; "missing"; "duplicate"; "large-read"; "exit-after-verdict"];
     "shadow lane", [test_case "verifier uses direct binding while Keeper routing retains its lane" `Quick
       (isolated (fun () -> test_review ~shadow_lane:true "valid"))];
     "original ownership", [test_case "owned CLI remains supported and binds before dispatch" `Quick
       (isolated (fun () -> test_review ~owned:true "valid"))];
     "admission", [test_case "unsafe direct clients and lanes never spawn" `Quick
       (isolated test_unsafe_slots_refused_before_spawn)];
     "failure evidence", [test_case "a failed review leaves no failed-attempt mark" `Quick
       (isolated test_failed_review_leaves_no_failed_attempt_mark);
       test_case "an owned review outlives a lost client" `Quick
       (isolated test_owned_review_outlives_a_lost_client)]]
