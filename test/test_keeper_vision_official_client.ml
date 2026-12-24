(* Standalone image analysis across the real Codex process protocol. The model
   is a fixture: this proves exact image delivery and typed output handling,
   not the quality of an image interpretation. *)
open Alcotest
open Masc
module V = Keeper_vision_tool

let write path body = Out_channel.with_open_bin path (fun out -> output_string out body)
let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
let member = Yojson.Safe.Util.member
let query = "Describe the visible pixel."

let fixture root ~mode =
  let capture = Filename.concat root (mode ^ "-requests.jsonl") in
  let command = Filename.concat root (mode ^ "-codex") in
  write command (Printf.sprintf {|#!/usr/bin/env python3
import json, sys
if '--masc-warmup' in sys.argv:
    sys.exit(0)
capture = %S
mode = %S

def emit(value):
    print(json.dumps(value), flush=True)

for line in sys.stdin:
    request = json.loads(line)
    with open(capture, 'a') as out:
        out.write(json.dumps(request)+'\n')
    method, ident = request.get('method'), request.get('id')
    if method == 'initialize':
        emit({'id':ident,'result':{'userAgent':'fixture/0.147.0','codexHome':'/tmp/codex','platformFamily':'unix','platformOs':'linux'}})
    elif method == 'account/read':
        account = None if mode == 'no-account' else {'type':'chatgpt','email':'fixture@example.test','planType':'pro'}
        emit({'id':ident,'result':{'account':account,'requiresOpenaiAuth':True}})
    elif method == 'thread/start':
        if mode == 'exit-before-turn':
            sys.exit(9)
        emit({'id':ident,'result':{'thread':{'id':'vision-thread'},'model':'vision-response-model'}})
    elif method == 'model/list':
        assert request['params']['includeHidden'] is True
        efforts = [] if mode == 'effort-empty' else ['future-depth'] if mode == 'effort-unknown' else ['high']
        emit({'id':ident,'result':{'data':[{'id':'vision-request-model','model':'vision-response-model',
            'displayName':'Vision fixture','isDefault':True,'defaultReasoningEffort':'high',
            'supportedReasoningEfforts':[{'reasoningEffort':effort,'description':effort} for effort in efforts]}],
            'nextCursor':None}})
    elif method == 'turn/start':
        emit({'id':ident,'result':{'turn':{'id':'vision-turn'}}})
        if mode == 'interrupted':
            emit({'method':'turn/completed','params':{'threadId':'vision-thread','turn':{'id':'vision-turn','items':[],'status':'interrupted'}}})
            continue
        text = {'valid':'{"text":"  A red pixel.  "}', 'malformed':'{"text":', 'empty':'{"text":"  "}', 'wrong-type':'{"text":42}'}[mode]
        item = {'type':'agentMessage','id':'final','text':text,'phase':'final_answer'}
        emit({'method':'item/completed','params':{'threadId':'vision-thread','turnId':'vision-turn','completedAtMs':1,'item':item}})
        emit({'method':'turn/completed','params':{'threadId':'vision-thread','turn':{'id':'vision-turn','items':[item],'status':'completed'}}})
|} capture mode);
  Unix.chmod command 0o700;
  command, capture

(* The model half of a runtime id: the step's effort is part of it. *)
let vision_model ?effort () =
  match effort with
  | None -> "vision-request-model"
  | Some effort -> "vision-request-model-" ^ effort

(* [vision_reader] is the account that reads the images. *)
let runtime_config ?effort ~command ~fallback ?(include_fallback = true)
    ?(vision_input = true) ?vision_reader () =
  let step account =
    Printf.sprintf
      {|{ service = "codex", model = "vision-request-model", accounts = [%S]%s }|}
      account
      (match effort with
       | None -> ""
       | Some effort -> Printf.sprintf ", effort = %S" effort)
  in
  let media_section =
    match vision_reader with
    | None -> ""
    | Some account -> Printf.sprintf "[runtime.media]\nvision_reader = %s\n" (step account)
  in
  let fallback_section =
    if include_fallback then
      Printf.sprintf
        "[providers.fallback]\nprotocol = \"codex-app-server\"\ncommand = %S\nmax-concurrent = 2\n[runtime.orders.fallback]\nsteps = [%s]\n"
        fallback (step "fallback")
    else ""
  in
  Printf.sprintf {|
[providers.official]
protocol = "codex-app-server"
command = %S
max-concurrent = 2
[runtime]
default = "main"
[runtime.orders.main]
steps = [%s]
%s
[runtime.services.codex.models.vision-request-model]
max-context = 400000
[runtime.services.codex.models.vision-request-model.capabilities]
supports-image-input = %b
%s|} command (step "official") fallback_section vision_input media_section

let with_fixture mode test =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let previous_pool = Domain_pool_ref.get () in
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Eio.Switch.on_release sw (fun () ->
    match previous_pool with
    | Some pool -> Domain_pool_ref.set pool
    | None -> Domain_pool_ref.clear_for_tests ());
  let saved = Runtime.For_testing.snapshot () in
  let root = Filename.temp_file "vision-official-" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore saved;
    Fs_compat.remove_tree root);
  Masc_test_deps.with_workspace root @@ fun () ->
  let command, capture = fixture root ~mode in
  let fallback, fallback_capture = fixture root ~mode:"valid" in
  let load ?effort ?(include_fallback = true) ?(vision_input = true)
      ?vision_reader () =
    let config_path = Filename.concat root "runtime.toml" in
    write config_path
      (runtime_config ?effort ~command ~fallback ~include_fallback
         ~vision_input ?vision_reader ());
    match Runtime.init_default ~config_path with
    | Ok () -> () | Error detail -> fail detail in
  let run ?runtime_id () = V.run_vision ~base_path:root ?runtime_id
    ~sw ~net:env#net ~clock:env#clock ~query
    ~media_type:"image/png" ~bytes:(Base64.decode_exn png) () in
  let execute () =
    let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "vision-fixture"]) with
      | Ok meta -> meta | Error detail -> fail detail in
    let artifact = match V.store_kept ~keeper_name:meta.name
        (Base64.decode_exn png) with
      | Ok stored -> Multimodal.Vision_artifact_store.to_string stored.V.handle
      | Error detail -> fail detail in
    V.handle_with_outcome ~base_path:root ~sw ~clock:env#clock ~net:env#net
      ~meta ~args:(`Assoc ["artifact", `String artifact; "query", `String query]) () in
  test ~root ~load ~run ~execute ~capture ~fallback_capture

let records path = In_channel.with_open_bin path In_channel.input_lines
  |> List.map Yojson.Safe.from_string
let request name rows = List.find (fun row -> member "method" row = `String name) rows

let test_response mode = with_fixture mode @@ fun ~root:_ ~load ~run ~execute:_ ~capture ~fallback_capture:_ ->
  load ~include_fallback:false ~vision_reader:"official" ();
  (match mode, run () with
   | "valid", V.Vo_ok reading ->
     check string "validated text" "A red pixel." reading.text;
     check string "selected runtime" "official.vision-request-model" reading.runtime_id;
     check string "requested identity" "vision-request-model" reading.requested_model;
     check string "actual response identity" "vision-response-model" reading.response_model
   | ("malformed" | "empty" | "wrong-type"), V.Vo_invalid_structured_response _ -> ()
   | _ -> fail "unexpected vision outcome");
  let rows = records capture in
  let thread = request "thread/start" rows |> member "params" in
  let instructions = member "developerInstructions" thread |> Yojson.Safe.Util.to_string in
  check bool "nonempty analysis contract" true (String.length instructions > 0);
  check bool "user query is not promoted to system instructions" false
    (String_util.string_contains_substring ~needle:query instructions);
  let turn = request "turn/start" rows |> member "params" in
  let input = member "input" turn |> Yojson.Safe.Util.to_list in
  check bool "query reaches the user input" true
    (List.exists (fun item -> member "type" item = `String "text" &&
       match member "text" item with
       | `String text -> String_util.string_contains_substring ~needle:query text
       | _ -> false) input);
  let images = input
    |> List.filter (fun item -> member "type" item = `String "image") in
  check int "one actual image" 1 (List.length images);
  check string "exact image bytes" ("data:image/png;base64," ^ png)
    (List.hd images |> member "url" |> Yojson.Safe.Util.to_string);
  let schema = member "outputSchema" turn in
  check bool "text field is required" true
    (member "required" schema = `List [`String "text"]);
  check string "text field type" "string"
    (schema |> member "properties" |> member "text" |> member "type" |> Yojson.Safe.Util.to_string)

let test_selection () = with_fixture "malformed" @@ fun ~root:_ ~load ~run ~execute:_ ~capture ~fallback_capture ->
  load ~vision_input:false ();
  (match run () with V.Vo_no_runtime _ -> () | _ -> fail "non-vision runtime leaked into vision candidates");
  check bool "no non-vision dispatch" false (Sys.file_exists capture);
  load ~vision_reader:"official" ();
  (match run ~runtime_id:"official.vision-request-model" () with
   | V.Vo_invalid_structured_response _ -> () | _ -> fail "explicit selection unexpectedly succeeded");
  check bool "explicit runtime never falls back" false (Sys.file_exists fallback_capture);
  (match run () with
   | V.Vo_invalid_structured_response _ -> ()
   | _ -> fail "strict [runtime.media].vision_reader pin unexpectedly fell back");
  check bool "strict vision_reader pin never spills over to fallback" false
    (Sys.file_exists fallback_capture);
  load ();
  (match run () with
   | V.Vo_ok reading -> check string "auto-discovered fallback succeeds" "fallback.vision-request-model" reading.runtime_id
   | _ -> fail "invalid output did not advance to auto-discovered fallback")

let test_transport_failure mode = with_fixture mode @@ fun ~root:_ ~load ~run ~execute ~capture ~fallback_capture ->
  load ();
  let outcome = run () in
  (match mode, outcome with
   | "no-account", V.Vo_ok reading ->
     check string "typed auth failure advances" "fallback.vision-request-model" reading.runtime_id;
     let rows = records capture in
     check bool "auth failure happened before thread start" false
       (List.exists (fun row -> member "method" row = `String "thread/start") rows);
     check bool "fallback submitted its image" true
       (List.exists (fun row -> member "method" row = `String "turn/start") (records fallback_capture))
   | "exit-before-turn", V.Vo_ok reading ->
     (* The client died answering thread/start, so it submitted no turn and owes
        the walk nothing. Before the exit carried that fact it was classified
        like an exit mid-turn, and one crashed client ended the walk. *)
     check string "pre-admission exit advances" "fallback.vision-request-model" reading.runtime_id;
     let rows = records capture in
     check bool "the dead client never started a turn" false
       (List.exists (fun row -> member "method" row = `String "turn/start") rows);
     check bool "the fallback submitted its image" true
       (List.exists (fun row -> member "method" row = `String "turn/start")
          (records fallback_capture))
   | "interrupted", V.Vo_official_failure _ ->
     check bool "intentional stop does not rotate" false (Sys.file_exists fallback_capture);
     let execution = execute () in
     check bool "accepted failure receipt preserves uncertainty" true
       (execution.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
     check bool "handler remains failed" true
       (match execution.disposition with Tool_result.Failed _ -> true | _ -> false);
     check bool "handler did not rotate after stop" false (Sys.file_exists fallback_capture)
   | _ -> fail "incorrect typed failure rotation")

let test_reasoning_metadata_refusal mode =
  with_fixture mode @@ fun ~root:_ ~load ~run ~execute ~capture ~fallback_capture ->
  let effort = "ultra" in
  load ~effort ~include_fallback:false ~vision_reader:"official" ();
  let execution = execute () in
  check bool "metadata refusal is proven before any effect" true
    (execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
  check bool "metadata refusal remains a failed result" true
    (match execution.disposition with Tool_result.Failed _ -> true | _ -> false);
  let rows = records capture in
  check bool "account metadata was queried" true
    (List.exists (fun row -> member "method" row = `String "model/list") rows);
  check bool "refused account receives no turn or history input" false
    (List.exists (fun row -> List.mem (member "method" row)
       [`String "turn/start"; `String "thread/inject_items"]) rows);
  check bool "single candidate never invokes another account" false
    (Sys.file_exists fallback_capture);
  load ~effort ~include_fallback:true ();
  (match run () with
   | V.Vo_ok reading -> check string "auto-discovered fallback survives metadata refusal"
       ("fallback." ^ vision_model ~effort ()) reading.runtime_id
   | _ -> fail "effort metadata refusal did not advance to the auto-discovered fallback");
  let params = request "turn/start" (records fallback_capture) |> member "params" in
  check string "fallback negotiates its own effort ladder" "high"
    (member "effort" params |> Yojson.Safe.Util.to_string);
  check bool "fallback sends the actual image" true
    (member "input" params |> Yojson.Safe.Util.to_list
     |> List.exists (fun item -> member "type" item = `String "image"))

let claude_then_codex ~claude ~codex = Printf.sprintf {|
[providers.claude]
protocol = "claude-code"
command = %S
[providers.fallback]
protocol = "codex-app-server"
command = %S
max-concurrent = 2
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "claude-code", model = "vision-request-model" }]
[runtime.orders.fallback]
steps = [{ service = "codex", model = "vision-request-model" }]
[runtime.services.claude-code.models.vision-request-model]
max-context = 400000
[runtime.services.claude-code.models.vision-request-model.capabilities]
supports-image-input = true
[runtime.services.codex.models.vision-request-model]
max-context = 400000
[runtime.services.codex.models.vision-request-model.capabilities]
supports-image-input = true
|} claude codex

let test_claude_admission_failure () =
  with_fixture "valid" @@ fun ~root ~load:_ ~run ~execute:_ ~capture:_ ~fallback_capture ->
  let command = Filename.concat root "claude-invalid-auth" in
  let capture = Filename.concat root "claude-args.json" in
  write command (Printf.sprintf {|#!/usr/bin/env python3
import json, sys
with open(%S, 'w') as out:
    json.dump(sys.argv[1:], out)
print('{}', flush=True)
|} capture);
  Unix.chmod command 0o700;
  let fallback = Filename.concat root "valid-codex" in
  let config_path = Filename.concat root "runtime.toml" in
  write config_path (claude_then_codex ~claude:command ~codex:fallback);
  (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
  (match run () with
   | V.Vo_ok reading -> check string "admission failure advances" "fallback.vision-request-model" reading.runtime_id
   | _ -> fail "Claude preflight failure prevented declared Codex fallback");
  let args = In_channel.with_open_bin capture In_channel.input_all
    |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_list in
  check bool "Claude only measured authentication" true
    (List.mem (`String "auth") args && List.mem (`String "status") args);
  check bool "Claude never received a model prompt" false (List.mem (`String "--print") args);
  check bool "fallback received actual turn" true
    (List.exists (fun row -> member "method" row = `String "turn/start") (records fallback_capture))

(* Without the key of its file the client is not started, or it would answer on
   the login of its home. The next account reads the image. *)
let test_claude_without_the_key_of_its_file () =
  with_fixture "valid" @@ fun ~root ~load:_ ~run ~execute:_ ~capture:_ ~fallback_capture:_ ->
  let started = Filename.concat root "claude-started" in
  let claude = Filename.concat root "claude-without-a-key" in
  write claude (Printf.sprintf "#!/bin/sh\n: > %s\n" (Filename.quote started));
  Unix.chmod claude 0o700;
  let config_path = Filename.concat root "runtime.toml" in
  write config_path
    (claude_then_codex ~claude ~codex:(Filename.concat root "valid-codex")
     ^ "[providers.claude.credentials]\ntype = \"file\"\npath = \"/nowhere/no-such-key\"\n");
  (match Runtime.init_default_degraded_report ~config_path with
   | Ok (Runtime.Initialized | Initialized_degraded _) -> ()
   | Error error -> fail (Runtime.strict_init_error_to_string error));
  (match run () with
   | V.Vo_ok reading ->
     check string "the next account reads it" "fallback.vision-request-model" reading.runtime_id
   | _ -> fail "an account without its key kept the image from the next one");
  check bool "the client is not started" false (Sys.file_exists started)

let stored_frame ~root bytes =
  let sha256 = Agent_core_sha256.(digest_string bytes |> to_hex) in
  match Attachment_store.get_bytes_by_sha256 (Attachment_store.create ~base_path:root) ~sha256 with
  | Ok stored -> stored
  | Error err -> fail (Attachment_store.get_error_to_string err)

let test_frame_store_in_pool () =
  with_fixture "valid" @@
  fun ~root ~load:_ ~run:_ ~execute:_ ~capture:_ ~fallback_capture:_ ->
  let bytes = Base64.decode_exn png in
  let handle =
    match V.store_frame ~keeper_name:"vision-fixture" bytes with
    | Ok stored -> stored.V.handle
    | Error detail -> fail detail
  in
  check string "the handle is the content hash"
    Agent_core_sha256.(digest_string bytes |> to_hex)
    (Multimodal.Vision_artifact_store.to_string handle);
  check (option string)
    "frame stored in Attachment_store from Eio fiber through installed pool"
    (Some bytes) (stored_frame ~root bytes)

let test_cancelled_frame_store_does_not_start () =
  with_fixture "valid" @@
  fun ~root ~load:_ ~run:_ ~execute:_ ~capture:_ ~fallback_capture:_ ->
  let bytes = Base64.decode_exn png in
  let cancelled =
    try
      Eio.Cancel.sub (fun context ->
        Eio.Cancel.cancel context (Failure "cancel artifact store");
        ignore (V.store_frame ~keeper_name:"vision-fixture" bytes));
      false
    with Eio.Cancel.Cancelled _ -> true
  in
  check bool "cancelled caller rejected before pool submission" true cancelled;
  check (option string) "cancelled caller stored no frame" None (stored_frame ~root bytes)

let test_cancelled_queued_frame_store_does_not_start () =
  with_fixture "valid" @@
  fun ~root ~load:_ ~run:_ ~execute:_ ~capture:_ ~fallback_capture:_ ->
  let bytes = Base64.decode_exn png in
  Eio.Switch.run @@ fun sw ->
  let pool = Option.get (Domain_pool_ref.get ()) in
  let occupied, signal_occupied = Eio.Promise.create () in
  let released, release_worker = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
      Eio.Promise.resolve signal_occupied ();
      Eio.Promise.await released));
  Eio.Promise.await occupied;
  Fun.protect
    ~finally:(fun () ->
      if not (Eio.Promise.is_resolved released) then Eio.Promise.resolve release_worker ())
    (fun () ->
      let context, signal_context = Eio.Promise.create () in
      let cancelled = Eio.Fiber.fork_promise ~sw (fun () ->
        try
          Eio.Cancel.sub (fun cc ->
            Eio.Promise.resolve signal_context cc;
            ignore (V.store_frame ~keeper_name:"vision-fixture" bytes));
          false
        with Eio.Cancel.Cancelled _ -> true)
      in
      let cc = Eio.Promise.await context in
      Eio.Fiber.yield ();
      check bool "store waits behind the occupied worker" false
        (Eio.Promise.is_resolved cancelled);
      Eio.Cancel.cancel cc Exit;
      check bool "queued store propagates cancellation" true
        (Eio.Promise.await_exn cancelled);
      Eio.Promise.resolve release_worker ();
      Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () -> ());
      check (option string) "cancelled queued store stored no frame" None
        (stored_frame ~root bytes))

let () =
  run "Keeper standalone official-client vision"
  [ "artifact pool", [test_case "frame store" `Quick test_frame_store_in_pool;
                       test_case "cancelled frame store" `Quick test_cancelled_frame_store_does_not_start;
                       test_case "cancelled queued frame store" `Quick test_cancelled_queued_frame_store_does_not_start]
  ; "image and result", List.map (fun mode -> test_case mode `Quick (fun () -> test_response mode))
      ["valid"; "malformed"; "empty"; "wrong-type"]
  ; "selection", [test_case "explicit media membership and fallback" `Quick test_selection]
  ; "transport failure", List.map (fun mode -> test_case mode `Quick (fun () -> test_transport_failure mode))
      ["no-account"; "interrupted"; "exit-before-turn"]
  ; "admission", [test_case "Claude preflight failure advances" `Quick test_claude_admission_failure;
                  test_case "Claude without the key of its file" `Quick test_claude_without_the_key_of_its_file]
  ; "effort admission", List.map (fun mode ->
      test_case mode `Quick (fun () -> test_reasoning_metadata_refusal mode))
      ["effort-empty"; "effort-unknown"]
  ]
