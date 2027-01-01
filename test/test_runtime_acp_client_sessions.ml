open Alcotest
open Masc
open Test_runtime_acp_client_fixture

(* Grok Build's counts, from the prompt result's [_meta.usage]. *)
let parse_grok_prompt_usage =
  Runtime_acp_session_update.parse_prompt_usage_for
    ~channel:Runtime_acp_driver.Usage_in_grok_prompt_meta
    ~span:Runtime_acp_driver.Counts_per_prompt

let test_parse_wire_updates_and_usage () =
  let text_ev =
    `Assoc
      [ "sessionUpdate", `String "agent_message_chunk"
      ; "content", `Assoc [ "type", `String "text"; "text", `String "hello" ]
      ]
    |> Runtime_acp_session_update.parse_session_update ~driver:Antigravity
  in
  check bool "text delta parsed" true
    (text_ev = Some (Runtime_acp_protocol.Text_delta { text = "hello"; message_id = None }));
  let thought_ev =
    `Assoc
      [ "sessionUpdate", `String "agent_thought_chunk"
      ; "content", `Assoc [ "type", `String "text"; "text", `String "pondering" ]
      ]
    |> Runtime_acp_session_update.parse_session_update ~driver:Antigravity
  in
  check bool "thought delta parsed" true
    (thought_ev = Some (Runtime_acp_protocol.Thought_delta "pondering"));
  let usage_ev =
    `Assoc
      [ "sessionUpdate", `String "usage_update"
      ; "used", `Int 11651
      ; "size", `Int 1048576
      ]
    |> Runtime_acp_session_update.parse_session_update ~driver:Antigravity
  in
  (match usage_ev with
   | Some (Runtime_acp_protocol.Usage_updated { used = Some 11651; size = Some 1048576; _ }) -> ()
   | _ -> fail "expected Usage_updated with used=11651 size=1048576");
  let mode_ev =
    `Assoc
      [ "sessionUpdate", `String "current_mode_update"
      ; "currentModeId", `String "auto-approve"
      ]
    |> Runtime_acp_session_update.parse_session_update ~driver:Antigravity
  in
  check bool "mode update parsed" true
    (mode_ev = Some (Runtime_acp_protocol.Mode_updated "auto-approve"));
  let usage =
    `Assoc
      [ "usage", `Assoc
          [ "inputTokens", `Int 15716
          ; "outputTokens", `Int 542
          ; "cachedReadTokens", `Int 17945
          ; "cachedWriteTokens", `Int 0
          ; "thoughtTokens", `Int 405
          ; "totalTokens", `Int 34203
          ]
      ]
    |> parse_prompt_usage
  in
  check (option int) "input_tokens" (Some 15716) usage.input_tokens;
  check (option int) "output_tokens" (Some 542) usage.output_tokens;
  check (option int) "cached_read_tokens" (Some 17945) usage.cached_read_tokens;
  check (option int) "a reported zero cache write" (Some 0) usage.cached_write_tokens;
  check (option int) "thought_tokens" (Some 405) usage.thought_tokens;
  check (option int) "total_tokens" (Some 34203) usage.total_tokens;
  let zero = parse_prompt_usage (`Assoc ["usage", `Assoc ["inputTokens",`Int 0; "outputTokens",`Int 0]]) in
  let accept = Runtime_acp_usage.supersedes ~driver:Runtime_acp_driver.Antigravity in
  check bool "a reset cannot erase streaming spend" false (accept ~previous:usage zero);
  check bool "a zero with no contrary observation remains measured" true
    (accept ~previous:Runtime_acp_usage.empty_usage zero)
;;

(* Pinned directly to live PR #54358 wire payloads for Antigravity and Mistral Vibe. *)
let test_driver_aware_usage_normalization () =
  let measured driver raw =
    match Keeper_acp_usage.measurement ~driver raw with
    | Some m -> m.usage
    | None -> fail "complete usage was dropped"
  in
  let vibe_wire : Runtime_acp_usage.usage =
    { input_tokens = Some 26920
    ; output_tokens = Some 166
    ; cached_read_tokens = Some 26112
    ; cached_write_tokens = Some 0
    ; thought_tokens = Some 0
    ; total_tokens = Some 27086
    ; context_used = Some 9322
    ; context_size = Some 400000
    }
  in
  let vibe_api =
    measured Runtime_acp_driver.Mistral_vibe vibe_wire
  in
  check int "vibe input_tokens does not double-count cached_read_tokens" 26920
    vibe_api.input_tokens;
  check int "vibe output_tokens" 166 vibe_api.output_tokens;
  check int "vibe cache_read_input_tokens" 26112 vibe_api.cache_read_input_tokens;
  let agy_wire : Runtime_acp_usage.usage =
    { input_tokens = Some 12929
    ; output_tokens = Some 401
    ; cached_read_tokens = Some 8558
    ; cached_write_tokens = Some 0
    ; thought_tokens = Some 273
    ; total_tokens = Some 21888
    ; context_used = Some 11093
    ; context_size = Some 1048576
    }
  in
  let agy_api =
    measured Runtime_acp_driver.Antigravity agy_wire
  in
  check int "agy input_tokens adds exclusive input + cached_read" (12929 + 8558)
    agy_api.input_tokens;
  check int "agy output_tokens does not double-count thought_tokens" 401
    agy_api.output_tokens;
  check int "agy cache_read_input_tokens" 8558 agy_api.cache_read_input_tokens
;;

let test_acp_report_boundaries () =
  let report fields =
    Runtime_acp_session_update.parse_prompt_usage_of_profile
      (Runtime_acp_profile.profile_of_driver Kimi_code)
      (`Assoc [ "usage", `Assoc fields ])
    |> Keeper_acp_usage.client_usage_report ~driver:Kimi_code
         ~official_turn:2 ~response_id:"response" ~model:"server"
         ~conversation_id:"conversation" ~position:Fresh
  in
  let sample fields =
    match report fields with
    | Some { count = Running_count counts; vendor_total_tokens; _ } ->
      counts, vendor_total_tokens
    | _ -> fail "expected a complete input and output report"
  in
  let wire input read write =
    [ "inputTokens", `Int input; "outputTokens", `Int 2;
      "cachedReadTokens", `Int read; "cachedWriteTokens", `Int write ]
  in
  List.iter (fun (input, read, write) ->
    let counts, vendor_total = sample (wire input read write) in
    check int "inclusive input is authoritative" input counts.input_tokens;
    check (option int) "inconsistent read is unknown" None counts.cache_read_input_tokens;
    check (option int) "inconsistent write is unknown" None counts.cache_creation_input_tokens;
    check (option int) "a vendor total must be reported" None vendor_total)
    [ 80, 100, 0; 100, 90, 11; max_int, max_int, 1 ];
  List.iter (fun fields ->
    check bool "missing primary counts cannot become a spend" true (Option.is_none (report fields)))
    [ [ "cachedReadTokens", `Int 100; "outputTokens", `Int 2 ];
      [ "inputTokens", `Int 100; "cachedReadTokens", `Int 100 ];
      wire (-1) 100 0 ];
  List.iter (fun r ->
    let counts, _ = sample (wire 100 r 0) in
    check (option int) "measured extremes remain distinct" (Some r) counts.cache_read_input_tokens)
    [0; 100];
  let invalid, _ = sample (wire 100 (-1) 0) in
  check (option int) "negative read is not a measured zero" None invalid.cache_read_input_tokens;
  let zero, _ = sample [ "inputTokens", `Int 0; "outputTokens", `Int 0 ] in
  check int "explicit zero" 0 zero.input_tokens;
  check (option int) "missing split" None zero.cache_read_input_tokens
;;

let test_stop_reason_mapping () =
  let map = Keeper_acp_runtime.For_testing.stop_reason_of_acp_stop_reason in
  check bool "End_turn -> EndTurn" true (map End_turn = Agent_core.Types.EndTurn);
  check bool "Max_tokens -> MaxTokens" true (map Max_tokens = Agent_core.Types.MaxTokens);
  check bool "Refusal -> Refusal" true (map Refusal = Agent_core.Types.Refusal);
  check bool "Max_turn_requests -> PauseTurn" true
    (map Max_turn_requests = Agent_core.Types.PauseTurn);
  check bool "Cancelled -> PauseTurn" true (map Cancelled = Agent_core.Types.PauseTurn);
  check bool "Other -> PauseTurn" true
    (map (Other_stop_reason "custom") = Agent_core.Types.PauseTurn)
;;

(* With MASC's ask rule, Grok asks before its plan list and MCP tool search
   too (grok 1.0.92, 2026-11-30). A policy that admits MASC's MCP tools admits
   them; another kind, a conflict or another driver leaves them native. *)
let test_grok_host_session_tools () =
  let classify ?(driver = Runtime_acp_driver.Grok_build) json =
    Runtime_acp_tool_call.classify_tool_call_json ~driver (Yojson.Safe.from_string json)
  in
  let frame ~name ~kind =
    Printf.sprintf
      {|{"toolCallId": "t", "title": %S, "kind": %S, "_meta": {"x.ai/tool": {"name": %S}}}|}
      name kind name
  in
  let is_session_tool tool = function
    | Runtime_acp_protocol.Host_session_tool { tool = t; name = _ } -> t = tool
    | Runtime_acp_protocol.Mcp_tool _
    | Runtime_acp_protocol.Managed_mcp_schema_read _
    | Runtime_acp_protocol.Native_tool _ -> false
  in
  let plan = classify (frame ~name:"todo_write" ~kind:"think") in
  let search = classify (frame ~name:"search_tool" ~kind:"other") in
  check bool "todo_write is the plan list" true (is_session_tool Runtime_acp_protocol.Plan_list plan);
  check bool "search_tool is the MCP tool search" true
    (is_session_tool Runtime_acp_protocol.Mcp_tool_search search);
  check bool "todo_write that runs a command stays native" false
    (is_session_tool Runtime_acp_protocol.Plan_list (classify (frame ~name:"todo_write" ~kind:"execute")));
  check bool "another driver's todo_write stays native" false
    (is_session_tool Runtime_acp_protocol.Plan_list
       (classify ~driver:Runtime_acp_driver.Muse_code (frame ~name:"todo_write" ~kind:"think")));
  let allowed policy identity = Runtime_acp_permission.should_allow_tool_call ~policy identity in
  let masc_only =
    Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name = "masc_x"; allowed_tool_names = [] }
  in
  let read_and_masc =
    Runtime_acp_permission.Allow_read_and_masc_mcp { mcp_server_name = "masc_x"; allowed_tool_names = []; read_roots = [] }
  in
  List.iter
    (fun (label, identity) ->
       check bool (label ^ " under none") true (allowed masc_only identity);
       check bool (label ^ " under read") true (allowed read_and_masc identity);
       check bool (label ^ " under deny all") false (allowed Runtime_acp_permission.Deny_all identity))
    [ "todo_write", plan; "search_tool", search ]
;;

(* Mistral Vibe marks its own compaction and names its own tools in [_meta]
   (vibe 3.1.0, 2026-12-23). The title and the kind decide nothing: its
   sub-agents are of kind think as well. *)
let test_vibe_host_session_tools () =
  let session_work ?(driver = Runtime_acp_driver.Mistral_vibe) ~kind meta =
    match
      Runtime_acp_tool_call.classify_tool_call_json
        ~driver
        (`Assoc
            [ "toolCallId", `String "t"
            ; "title", `String "Compacting context"
            ; "kind", `String kind
            ; "_meta", `Assoc (List.map (fun (key, value) -> key, `String value) meta)
            ])
    with
    | Runtime_acp_protocol.Host_session_tool { tool; name } -> Some (tool, name)
    | Runtime_acp_protocol.Mcp_tool _
    | Runtime_acp_protocol.Managed_mcp_schema_read _
    | Runtime_acp_protocol.Native_tool _ -> None
  in
  let named name = [ "tool_name", name; "effect_kind", "tool" ] in
  let compaction = [ "checkpoint_kind", "compaction" ] in
  List.iter
    (fun (label, expected, found) -> check bool label true (found = expected))
    Runtime_acp_protocol.
      [ ( "its compaction"
        , Some (Context_compaction, None)
        , session_work ~kind:"think" compaction )
      ; ( "its plan list"
        , Some (Plan_list, Some "vibe.todo")
        , session_work ~kind:"other" (named "vibe.todo") )
      ; ( "its MCP tool search"
        , Some (Mcp_tool_search, Some "search_tool_functions")
        , session_work ~kind:"other" (named "search_tool_functions") )
      ; ( "its wait for a time"
        , Some (Session_wait, Some "self.sleep")
        , session_work ~kind:"other" (named "self.sleep") )
      ; ( "its wait for input"
        , Some (Session_wait, Some "self.wait")
        , session_work ~kind:"other" (named "self.wait") )
      ; "a sub-agent", None, session_work ~kind:"think" (named "agent.run")
      ; "a think call that says nothing", None, session_work ~kind:"think" []
      ; ( "another checkpoint"
        , None
        , session_work ~kind:"think" [ "checkpoint_kind", "relocation" ] )
      ; ( "a checkpoint that also names a tool"
        , None
        , session_work ~kind:"think" (named "bash" @ compaction) )
      ; "a compaction that runs a command", None, session_work ~kind:"execute" compaction
      ; ( "another driver's mark"
        , None
        , session_work ~driver:Runtime_acp_driver.Muse_code ~kind:"think" compaction )
      ; ( "another driver's tool name"
        , None
        , session_work ~driver:Runtime_acp_driver.Kimi_code ~kind:"other" (named "vibe.todo") )
      ]
;;

let test_grok_prompt_usage_reads_the_turn_sum () =
  let usage =
    Yojson.Safe.from_string
      {|{"stopReason": "end_turn", "_meta": {"inputTokens": 34537, "outputTokens": 178,
         "usage": {"inputTokens": 95918, "outputTokens": 800, "totalTokens": 96718,
                   "cachedReadTokens": 89472, "cacheCreationTokens": 7,
                   "reasoningTokens": 663, "modelCalls": 3}}}|}
    |> parse_grok_prompt_usage
  in
  check (option int) "input is the turn's sum, not the last call" (Some 95918) usage.input_tokens;
  check (option int) "output" (Some 800) usage.output_tokens;
  check (option int) "cached read" (Some 89472) usage.cached_read_tokens;
  check (option int) "cache creation" (Some 7) usage.cached_write_tokens;
  check (option int) "reasoning" (Some 663) usage.thought_tokens;
  check (option int) "total" (Some 96718) usage.total_tokens;
  let none =
    parse_grok_prompt_usage
      (Yojson.Safe.from_string {|{"stopReason": "end_turn"}|})
  in
  check (option int) "no _meta.usage reads as no counts" None none.total_tokens;
  (* #47538: a cache count [_meta.usage] leaves out stays unreported. *)
  let no_cache =
    Yojson.Safe.from_string
      {|{"stopReason": "end_turn", "_meta": {"usage": {"inputTokens": 10, "outputTokens": 2, "totalTokens": 12}}}|}
    |> parse_grok_prompt_usage
  in
  check (option int) "the counts it sent" (Some 10) no_cache.input_tokens;
  check (option int) "absent cachedReadTokens stays unreported" None no_cache.cached_read_tokens;
  check (option int) "absent cacheCreationTokens stays unreported" None
    no_cache.cached_write_tokens
;;

let test_image_update_keeps_distinct_media () =
  let image mime data =
    `Assoc [ "type", `String "image"; "mimeType", `String mime
           ; "data", `String data ]
  in
  let mime = "image/x-example" in
  let second_mime = mime ^ "\000a" in
  let first = image mime "YQBi" and second = image second_mime "Yg==" in
  let meta = `Assoc [ "version", `Int 1; "name", `String "image_gen"
                    ; "kind", `String "image_gen"; "namespace", `String "grok_build" ] in
  let update =
    `Assoc [ "sessionUpdate", `String "tool_call_update"; "toolCallId", `String "tc-media"
           ; "title", `String "image_gen"; "kind", `String "other"
           ; "_meta", `Assoc [ "x.ai/tool", meta ]; "content", `List [ first; second; first ] ]
  in
  match Runtime_acp_session_update.parse_session_update ~driver:Grok_build update with
  | Some (Tool_call_updated { media_outputs; _ } as event) ->
    let observed =
      List.map (fun (m : Runtime_acp_media.media_output) -> m.mime_type, m.data_bytes, m.tool_call_id)
        media_outputs
    in
    check (list (triple string string (option string))) "first observation of each exact pair"
      [ mime, "a\000b", Some "tc-media"; second_mime, "b", Some "tc-media" ] observed;
    let streamed = ref [] in
    let on_acp_event, _, _, _, _ =
      Keeper_acp_runtime.For_testing.project_stream_for_testing
        ~on_event:(fun event ->
          match[@warning "-4"] event with
          | Agent_core.Types.ContentBlockDelta { delta = MediaDelta { media_type; source }; _ } ->
            streamed := (media_type, source) :: !streamed
          | _ -> ())
        ~driver:Grok_build ~mcp_server_name:(bridge_name_of Grok_build)
        ~model:"fixture" ~session_id:"sess-media" ~turn_count:1
        ~native_posture:Runtime_native_tools.Native_none ~allowed_tool_names:[] ()
    in
    on_acp_event event;
    on_acp_event event;
    let source = testable Llm_provider.Types.pp_media_source ( = ) in
    check (list (pair string source)) "live images after replaying the update"
      [ mime, Base64 "YQBi"; second_mime, Base64 "Yg==" ] (List.rev !streamed)
  | None
  | Some (Text_delta _ | Media_output _ | Thought_delta _ | Tool_call_started _
         | Usage_updated _ | Mode_updated _ | Config_options_updated _) ->
    fail "expected a tool-call update with two media outputs"
;;

let test_host_saved_image_path () =
  let path json = Runtime_acp_media.host_saved_image_path (Yojson.Safe.from_string json) in
  check (option string) "ImageGen rawOutput" (Some "/g/sessions/c/s/images/a.jpg")
    (path {|{"type": "ImageGen", "path": "/g/sessions/c/s/images/a.jpg", "filename": "a.jpg", "session_folder": "images"}|});
  check (option string) "another rawOutput type" None
    (path {|{"type": "ReadFile", "path": "/g/sessions/c/s/images/a.jpg"}|});
  check (option string) "an empty path" None (path {|{"type": "ImageGen", "path": " "}|});
  check (option string) "no type" None (path {|{"path": "/g/a.jpg"}|})
;;

let png_bytes = "\x89PNG\r\n\x1a\n" ^ String.make 24 '\x00'

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

(* The picture is read only from [<root>/<one folder>/<session>/images/],
   after links are resolved, and only when its bytes read as an image. *)
let test_read_host_saved_image () =
  let tmp = Filename.temp_dir "acp-grok-image-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    let root = Filename.concat tmp "sessions" in
    let images = Filename.concat (Filename.concat (Filename.concat root "%2Fwork") "sess-1") "images" in
    List.iter
      (fun d -> Unix.mkdir d 0o700)
      [ root
      ; Filename.dirname (Filename.dirname images)
      ; Filename.dirname images
      ; images
      ];
    let read ?(session_id = "sess-1") path =
      Runtime_acp_media.read_host_saved_image
        ~sessions_root:root
        ~session_id
        ~tool_call_id:"tc-1"
        path
    in
    let good = Filename.concat images "a.png" in
    write_file good png_bytes;
    (match read good with
     | Ok media ->
       check string "mime from the bytes" "image/png" media.mime_type;
       check string "bytes" png_bytes media.data_bytes;
       check (option string) "tool call id" (Some "tc-1") media.tool_call_id
     | Error reason -> failf "the session's picture was refused: %s" reason);
    check bool "another session's folder" true (Result.is_error (read ~session_id:"sess-2" good));
    let outside = Filename.concat tmp "outside.png" in
    write_file outside png_bytes;
    check bool "a file outside the sessions folder" true (Result.is_error (read outside));
    let link = Filename.concat images "link.png" in
    Unix.symlink outside link;
    check bool "a link that leads out of the images folder" true (Result.is_error (read link));
    let text = Filename.concat images "notes.png" in
    write_file text "not an image";
    check bool "bytes that are not an image" true (Result.is_error (read text));
    let dir = Filename.concat images "folder.png" in
    Unix.mkdir dir 0o700;
    check bool "a folder" true (Result.is_error (read dir));
    let fifo = Filename.concat images "pipe.png" in
    Unix.mkfifo fifo 0o600;
    check bool "a FIFO, refused without waiting for a writer" true (Result.is_error (read fifo));
    check bool "a relative path" true (Result.is_error (read "images/a.png"));
    check bool "a missing file" true (Result.is_error (read (Filename.concat images "gone.png"))))
;;

(* End-to-end mock of Grok Build's /imagine (grok 1.0.92, 2026-11-30): the
   host asks before [image_gen], saves the picture under
   [$GROK_HOME/sessions/<cwd>/<session>/images/] and answers with its path
   only. Under [Allow_host_image_generation] the client allows the image tool,
   refuses a write and an MCP call, and returns the saved file as media once,
   though its update repeats; a path outside the session's images folder and
   a link out of it are not read. [$GROK_HOME] is the host's own, inside its
   [HOME], and goes with the host. *)
let test_grok_build_image_gen_file_becomes_media () =
  let tmp = Filename.temp_dir "acp-grok-imagine-" "" in
  let mock_script = Filename.concat tmp "mock_grok.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let profile_copy = Filename.concat tmp "profile_seen.md" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, sys, urllib.parse

PNG = b"\x89PNG\r\n\x1a\n" + bytes(24)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def meta(name):
    return {"x.ai/tool": {"version": 1, "name": name, "kind": name, "namespace": "grok_build"}}

def update(u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok", "update": u}})

def ask(rid, tool_call):
    send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
        "sessionId": "sess-grok", "toolCall": tool_call, "options": [
            {"optionId": "allow-once", "kind": "allow_once"},
            {"optionId": "reject-once", "kind": "reject_once"}]}})

def image_gen(rid, call_id, filename):
    raw = {"prompt": "a blue glass sphere", "aspect_ratio": "1:1", "filename": filename}
    update({"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "image_gen",
            "rawInput": raw, "_meta": meta("image_gen")})
    later = {"toolCallId": call_id, "kind": "other", "title": "imagine: a blue glass sphere",
             "locations": [], "rawInput": dict(raw, variant="ImageGen"), "_meta": meta("image_gen")}
    update(dict(later, sessionUpdate="tool_call_update"))
    ask(rid, later)

def saved(call_id, path):
    update({"sessionUpdate": "tool_call_update", "toolCallId": call_id, "status": "completed",
            "content": [{"type": "content", "content": {"type": "text", "text": json.dumps(
                {"path": path, "message": "Do not re-display it"})}}],
            "rawOutput": {"type": "ImageGen", "path": path, "filename": os.path.basename(path),
                          "session_folder": "images"}})

grok_home = os.environ["GROK_HOME"]
with open(sys.argv[sys.argv.index("--agent-profile") + 1]) as src, open(%S, "w") as dst:
    dst.write(src.read())
cwd = None
outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
        elif m == "session/new":
            cwd = msg["params"]["cwd"]
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-grok"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. The host's image tool -> allow
            image_gen(3001, "tc-img", "sphere.png")
            # 2. A write -> reject
            ask(3002, {"toolCallId": "tc-write", "kind": "edit", "title": "Write `/tmp/x`",
                       "rawInput": {"variant": "Write", "file_path": "/tmp/x", "content": "hi"},
                       "_meta": meta("write")})
            # 3. An MCP call through use_tool -> reject
            ask(3003, {"toolCallId": "tc-mcp", "kind": "other", "title": "masc_x__keeper_memory_write",
                       "rawInput": {"variant": "UseTool", "tool_name": "masc_x__keeper_memory_write",
                                    "tool_input": {}}, "_meta": meta("use_tool")})
    else:
        rid = msg.get("id")
        if rid in (3001, 3002, 3003):
            outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(outcomes) == 3 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(dict(outcomes, grok_home=grok_home), f)
                session_dir = os.path.join(grok_home, "sessions", urllib.parse.quote(cwd, safe=""), "sess-grok")
                images = os.path.join(session_dir, "images")
                os.makedirs(images)
                if outcomes["3001"].get("optionId") == "allow-once":
                    path = os.path.join(images, "sphere.png")
                    with open(path, "wb") as f:
                        f.write(PNG)
                    saved("tc-img", path)
                    saved("tc-img", path)
                # Not in the session's images folder -> not read
                outside = os.path.join(session_dir, "elsewhere.png")
                with open(outside, "wb") as f:
                    f.write(PNG + b"outside")
                image_gen(3004, "tc-outside", "elsewhere.png")
                saved("tc-outside", outside)
                # A link in the images folder that leads out of it -> not read
                link = os.path.join(images, "link.png")
                os.symlink(outside, link)
                update({"sessionUpdate": "tool_call", "toolCallId": "tc-link", "title": "image_gen",
                        "rawInput": {"prompt": "a link", "filename": "link.png"}, "_meta": meta("image_gen")})
                saved("tc-link", link)
                update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}})
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {"stopReason": "end_turn"}})
                pending_prompt_id = None
|}
      profile_copy
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Unix.chmod mock_script 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    let host_grok_home =
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_protocol.default_config ~driver:Grok_build ~cwd:tmp) with
            cli_path = mock_script
          ; args = [ "agent"; "stdio" ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg
                ~grok_host_use:Runtime_grok_home.Image_generation ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
            let sess =
              match Runtime_acp_session.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:sess.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "Generate the requested image." ]
                 ~permission_policy:Runtime_acp_permission.Allow_host_image_generation
                 ()
             with
             | Ok r ->
               check string "prompt reply" "done" r.text;
               (match r.media_outputs with
                | [ media ] ->
                  check string "the saved picture's type" "image/png" media.mime_type;
                  check string "the saved picture's bytes" png_bytes media.data_bytes;
                  check (option string) "the image tool's call" (Some "tc-img") media.tool_call_id
                | other -> failf "expected the one saved picture, got %d" (List.length other))
             | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err));
            let outcomes = Yojson.Safe.from_file perm_log_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            check string "the host's image tool allowed" "allow-once" (option_of "3001");
            check string "a write refused" "reject-once" (option_of "3002");
            check string "an MCP call refused" "reject-once" (option_of "3003");
            let host_grok_home = Yojson.Safe.Util.(outcomes |> member "grok_home" |> to_string) in
            check string "the picture was saved in the host's own Grok home"
              Runtime_grok_home.grok_home_directory (Filename.basename host_grok_home);
            host_grok_home)))
    in
    check bool "the host's Grok home goes with the host" false (Sys.file_exists host_grok_home);
    check string "an image run's profile offers the host's image tool alone"
      (Runtime_grok_home.agent_profile Runtime_grok_home.Image_generation)
      (In_channel.with_open_text profile_copy In_channel.input_all))
;;

(* ── The Muse host's token counts, read from its session journal ───────────

   The mock host does what muse acp 1.4.25 does. At session/new it creates its
   session journal under its data home ($XDG_DATA_HOME, else
   $HOME/.local/share) in muse/sessions. MASC gives a Muse host its own HOME
   and no XDG_DATA_HOME, so the journal lands under that HOME. While a prompt runs it
   appends the first run of the fixture to the journal, and it answers the
   prompt with a stopReason and no token counts. The fixture is a journal
   muse acp wrote: two model requests and one approval review. *)

let muse_journal_fixture = "fixtures/muse/muse-acp-1.4.25-two-runs.jsonl"

let muse_journal_session_id = "01a2113e-b6c0-7f71-bab2-c29018711194"

(* Lines of the fixture, counted from 0: the first run is lines 18 to 58. *)
let muse_journal_first_prompt_line = 18

let muse_journal_last_prompt_line = 58

(* A host that narrates before it calls a tool sends two messages in one turn,
   each with its own [messageId]. *)
let narrating_host_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def chunk(message_id, text):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {
        "sessionId": "sess-narrate",
        "update": {"sessionUpdate": "agent_message_chunk", "messageId": message_id,
                   "content": {"type": "text", "text": text}}}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-narrate"}})
    elif method == "session/prompt":
        chunk("m1", "Calling the tool.")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-narrate",
            "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "lookup",
                       "kind": "other", "status": "completed"}}})
        chunk("m2", "{\"answer\":")
        chunk("m2", "1}")
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
|}
;;

let test_final_message_is_the_last_message_of_the_turn () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-final-message-" "" in
  let mock_script = Filename.concat tmp "mock_narrate.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc narrating_host_script);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          let session =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "go" ]
              ()
          with
          | Ok result ->
            check string "every chunk of the turn" "Calling the tool.{\"answer\":1}"
              result.Runtime_acp_client.text;
            check string "only the last message" "{\"answer\":1}"
              result.Runtime_acp_client.final_message
          | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)))))
;;

let muse_mock_host_script ~writes_journal ~sends_occupancy =
  let python_bool b = if b then "True" else "False" in
  Printf.sprintf
    {|#!/usr/bin/env python3
import json, os, sys

SESSION = %S
FIXTURE = %S
FIRST_PROMPT_LINE = %d
LAST_PROMPT_LINE = %d
WRITES_JOURNAL = %s
SENDS_OCCUPANCY = %s

with open(FIXTURE, encoding="utf-8") as f:
    records = [line for line in f.read().split("\n") if line]

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def lines(first, last):
    return "".join(r + "\n" for r in records[first:last + 1])

journal = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        if WRITES_JOURNAL:
            data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(
                os.environ["HOME"], ".local", "share")
            directory = os.path.join(
                data_home, "muse", "sessions", "2026", "11", "25", SESSION)
            os.makedirs(directory)
            journal = os.path.join(directory, "session.jsonl")
            with open(journal, "w", encoding="utf-8") as f:
                f.write(lines(0, FIRST_PROMPT_LINE - 1))
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        if WRITES_JOURNAL:
            with open(journal, "a", encoding="utf-8") as f:
                f.write(lines(FIRST_PROMPT_LINE, LAST_PROMPT_LINE))
        if SENDS_OCCUPANCY:
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": SESSION,
                "update": {"sessionUpdate": "usage_update", "used": 23500, "size": 262144}
            }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
    muse_journal_session_id
    (Filename.concat (Sys.getcwd ()) muse_journal_fixture)
    muse_journal_first_prompt_line
    muse_journal_last_prompt_line
    (python_bool writes_journal)
    (python_bool sends_occupancy)
;;

(* The mock host with one session open, and with [pooled] a pool of one
   worker. [f] is also given the sessions directory under the Keeper HOME the
   host was given. The server's own XDG_DATA_HOME names another folder, which
   the host must not use. *)
let with_muse_session ?(pooled = false) ~writes_journal ~sends_occupancy f =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-muse-usage-" "" in
  let mock_script = Filename.concat tmp "mock_muse.py" in
  let data_home = Filename.concat tmp "server-data" in
  Unix.mkdir data_home 0o700;
  let muse_home = Filename.concat tmp "keeper-home" in
  Unix.mkdir muse_home 0o700;
  Out_channel.with_open_text mock_script (fun oc ->
    output_string oc (muse_mock_host_script ~writes_journal ~sends_occupancy));
  let sessions_directory =
    List.fold_left Filename.concat muse_home [ ".local"; "share"; "muse"; "sessions" ]
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    with_xdg_data_home data_home (fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd:tmp) with
            cli_path = muse_python_shim ~dir:tmp
          ; args = [ mock_script ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
                ~config:cfg ~kept_home:muse_home ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
          in
          if pooled
          then
            Domain_pool_ref.set
              (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
          let finally () =
            Domain_pool_ref.clear_for_tests ();
            Runtime_acp_connection.close client
          in
          Fun.protect ~finally (fun () ->
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok session -> f ~sw ~sessions_directory client ~session_id:session.session_id
            | Error err ->
              failf "new_session failed: %s" (Runtime_acp_error.error_to_string err))))))
;;

let test_prompt_writer_boundary () =
  with_muse_session ~writes_journal:false ~sends_occupancy:true
    (fun ~sw:_ ~sessions_directory:_ client ~session_id ->
       let events = ref [] in
       let observed_start = ref None in
       let started () =
         observed_start := Some (Runtime_acp_connection.last_activity client).last;
         events := "started" :: !events
       in
       let ask ?before_send ?project_context () =
         Runtime_acp_client.prompt client ~session_id
           ~blocks:[ Runtime_acp_protocol.Text_block "ping" ]
           ?before_send ?project_context ~on_prompt_write_start:started
           ~on_prompt_sent:(fun () -> events := "complete" :: !events) ()
       in
       check bool "local authorization refused" true
         (Result.is_error (ask ~before_send:(fun () -> Error "fixture refused")
           ~project_context:(fun _ -> fail "projection before admission") ()));
       check (list string) "refused authorization predates both write events" [] !events;
       let invalid _ =
         Some [ Runtime_acp_protocol.Image_block { mime_type = "image/png"; base64_data = "" } ]
       in
       check bool "the replacement is subject to the same image validation" true
         (Result.is_error (ask ~project_context:invalid ()));
       check (list string) "an invalid replacement sends neither candidate" [] !events;
       check bool "the following prompt can be sent without an authorization hook"
         true (Result.is_ok (ask ()));
       check bool "an in-progress write is not marked sent" true
         (!observed_start = Some (Runtime_acp_error.Request_write_started "session/prompt"));
       check (list string) "the unguarded prompt has distinct start and completion events"
         [ "started"; "complete" ] (List.rev !events))
;;

(* One prompt to the mock host. Returns the prompt result and the sessions
   directory. *)
let run_muse_prompt ?prior_context_used ?pooled ~writes_journal ~sends_occupancy () =
  with_muse_session ?pooled ~writes_journal ~sends_occupancy
    (fun ~sw:_ ~sessions_directory client ~session_id ->
       match
         Runtime_acp_client.prompt
           client
           ~session_id
           ~blocks:[ Runtime_acp_protocol.Text_block "ping" ]
           ?prior_context_used
           ()
       with
       | Ok result -> result, sessions_directory
       | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err))
;;

(* Kimi Code answers [session/prompt] first and sends the turn's
   [usage_update] after it. The mock does the same. Whether the prompt's own
   usage holds that count depends on which fiber runs first, so the test does
   not read it; the session keeps the count either way. The second
   [session/new] answers after the late frames on the same pipe, so the reader
   has handled them when it returns. *)
let late_usage_mock_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

sessions = 0
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"sessionCapabilities": {"close": {}}}
        }})
    elif method == "session/new":
        sessions += 1
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-late-%d" % sessions}})
    elif method == "session/prompt":
        sid = params.get("sessionId")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 681551, "size": 1048576}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 0, "size": 1048576}
        }})
    elif method == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
;;

(* A new complete sample replaces its predecessor. Later partial
   cumulative updates may change occupancy but cannot replace that sample. *)
let streamed_cache_mock_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

prompts = 0
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"sessionCapabilities": {"close": {}}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-streamed-cache"}})
    elif method == "session/prompt":
        prompts += 1
        if prompts > 1:
            send({"jsonrpc": "2.0", "id": mid, "result": {"usage": {"inputTokens": 500, "outputTokens": 2}}})
            continue
        sid = params.get("sessionId")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1200, "size": 200000,
                       "_meta": {"inputTokens": 1000, "outputTokens": 200, "cachedReadTokens": 300}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1300, "size": 200000,
                       "_meta": {"inputTokens": 1100, "outputTokens": 210}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1500, "size": 200000,
                       "_meta": {"inputTokens": 1500}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1600, "size": 200000,
                       "_meta": {"inputTokens": -2, "outputTokens": 30}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1700, "size": 200000,
                       "_meta": {"promptTokens": 1200, "completionTokens": -1}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1700, "size": 200000,
                       "_meta": {"inputTokens": 0, "outputTokens": 0}}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "stopReason": "end_turn", "usage": {"inputTokens": 1600}
        }})
    elif method == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
;;

let test_partial_session_usage_preserves_last_complete_sample () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-streamed-cache-" "" in
  let mock_script = Filename.concat tmp "mock_streamed_cache.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc streamed_cache_mock_script);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match
            Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          let session_id =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s.Runtime_acp_protocol.session_id
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          let observed_counts = ref [] in
          let on_event = function
            | Runtime_acp_protocol.Usage_updated
                { prompt_tokens = Some input; completion_tokens = Some output; _ } ->
              observed_counts := (input, output) :: !observed_counts
            | _ -> ()
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "ping" ]
              ~on_event
              ()
          with
          | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
          | Ok result ->
            let usage = result.Runtime_acp_client.usage in
            check (list (pair int int)) "only complete nonnegative counts reach the observer"
              [ (1000, 200); (1100, 210); (0, 0) ] (List.rev !observed_counts);
            check (option int) "input from the frames" (Some 1100) usage.Runtime_acp_usage.input_tokens;
            check (option int) "output from the frames" (Some 210) usage.Runtime_acp_usage.output_tokens;
            check (option int) "latest context occupancy" (Some 1700)
              usage.Runtime_acp_usage.context_used;
            check (option int) "the previous cache read cannot follow the new counts" None
              usage.Runtime_acp_usage.cached_read_tokens;
            check (option int) "no frame sent a cache write" None
              usage.Runtime_acp_usage.cached_write_tokens;
            (match Runtime_acp_client.prompt client ~session_id
                     ~blocks:[ Runtime_acp_protocol.Text_block "no stop reason" ] () with
             | Error (Runtime_acp_error.Protocol_error _) -> ()
             | Error err -> failf "unexpected error: %s" (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "usage alone must not complete a prompt")))))
;;

let test_a_usage_update_after_the_prompt_response_stays_with_the_session () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-late-usage-" "" in
  let mock_script = Filename.concat tmp "mock_late_usage.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc late_usage_mock_script);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match
            Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          let new_session () =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s.Runtime_acp_protocol.session_id
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          let session_id = new_session () in
          let held () =
            Option.map
              (fun (c : Runtime_acp_connection.session_context) -> c.held_tokens, c.window_tokens)
              (Runtime_acp_connection.latest_session_context client ~session_id)
          in
          let held_testable = option (pair int (option int)) in
          check held_testable "no count before the first prompt" None (held ());
          let result =
            match
              Runtime_acp_client.prompt
                client
                ~session_id
                ~blocks:[ Runtime_acp_protocol.Text_block "ping" ]
                ()
            with
            | Ok result -> result
            | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
          in
          check string "the reply" "pong" result.Runtime_acp_client.text;
          let (_ : string) = new_session () in
          check held_testable "the late count stays with the session; a zero count is no count"
            (Some (681551, Some 1048576)) (held ());
          (match Runtime_acp_session.close_session client ~session_id with
           | Ok () -> ()
           | Error err -> failf "close_session failed: %s" (Runtime_acp_error.error_to_string err));
          check held_testable "a closed session has no count" None (held ())))))
;;

let test_muse_prompt_reads_its_token_counts_from_the_host_journal () =
  let result, _ = run_muse_prompt ~writes_journal:true ~sends_occupancy:true () in
  let usage = result.Runtime_acp_client.usage in
  check string "the reply" "pong" result.Runtime_acp_client.text;
  check (option int) "input: two requests and one review" (Some (46670 + 12628))
    usage.Runtime_acp_usage.input_tokens;
  check (option int) "output: two requests and one review" (Some (170 + 244))
    usage.Runtime_acp_usage.output_tokens;
  check (option int) "cache read" (Some 23156) usage.Runtime_acp_usage.cached_read_tokens;
  check (option int) "cache write" (Some 0) usage.Runtime_acp_usage.cached_write_tokens;
  check (option int) "reasoning" (Some (83 + 112)) usage.Runtime_acp_usage.thought_tokens;
  check (option int) "total is input plus output" (Some (46670 + 12628 + 170 + 244))
    usage.Runtime_acp_usage.total_tokens;
  check (option int)
    "the session holds the newest request's counted input plus output, not \
     the host's estimate"
    (Some (23429 + 36)) usage.Runtime_acp_usage.context_used;
  check (option int) "the window the host sent over ACP" (Some 262144)
    usage.Runtime_acp_usage.context_size;
  (match result.Runtime_acp_client.usage_source with
   | Runtime_acp_client.Usage_from_muse_journal turn ->
     check int "requests" 2 turn.Runtime_muse_session_log.main_requests;
     check int "reviews" 1 turn.Runtime_muse_session_log.reviews;
     check int "request input" 46670
       turn.Runtime_muse_session_log.main.Runtime_muse_session_log.input_tokens;
     check int "review input" 12628
       turn.Runtime_muse_session_log.review.Runtime_muse_session_log.input_tokens
   | Runtime_acp_client.Usage_from_acp | Runtime_acp_client.Usage_unreadable _ ->
     fail "expected the counts of the host's journal");
  let normalized = Runtime_acp_usage.normalize_usage Muse_code usage in
  check (option int) "normalized input" (Some (46670 + 12628))
    normalized.Runtime_acp_usage.input;
  check (option int) "normalized cache read" (Some 23156)
    normalized.Runtime_acp_usage.cache_read
;;

(* How many jobs of [name] the pool has run, as /health reports them under
   [pool_wait]. *)
let pool_jobs name =
  let open Yojson.Safe.Util in
  Pool_wait.to_json ()
  |> member (Pool_lane.to_string Pool_lane.Background)
  |> member "by_name"
  |> to_list
  |> List.fold_left
       (fun total job ->
          if String.ends_with ~suffix:name (job |> member "name" |> to_string)
          then total + (job |> member "count" |> to_int)
          else total)
       0
;;

let test_muse_prompt_reads_its_journal_on_the_pool () =
  let marks () = pool_jobs "Runtime_acp_client.mark_usage_journal" in
  let reads () = pool_jobs "Runtime_acp_client.usage_of_answered_prompt" in
  let marks_before = marks () in
  let reads_before = reads () in
  let result, _ =
    run_muse_prompt ~pooled:true ~writes_journal:true ~sends_occupancy:true ()
  in
  check int "the journal was marked on the pool" 1 (marks () - marks_before);
  check int "and read on the pool" 1 (reads () - reads_before);
  check (option int) "the counts are the journal's" (Some (46670 + 12628))
    result.Runtime_acp_client.usage.Runtime_acp_usage.input_tokens
;;

(* A Gate pause stops a turn by cancelling the fiber that waits for the
   prompt, and the session goes on only if a prompt the host has answered still
   returns. The stop comes here while the answered prompt waits to read its
   journal: the pool's one worker is held from the moment the prompt is sent
   until after the stop. The host answers in order, so the prompt's answer is in
   when a request sent after it returns. *)
let test_a_stop_waits_for_an_answered_muse_prompt () =
  with_muse_session ~pooled:true ~writes_journal:true ~sends_occupancy:true
    (fun ~sw ~sessions_directory:_ client ~session_id ->
       let sent, prompt_sent = Eio.Promise.create () in
       let stopped, stop = Eio.Promise.create () in
       let released, release = Eio.Promise.create () in
       let hold_the_worker () =
         Eio.Fiber.fork ~sw (fun () ->
           Domain_pool_ref.submit_cpu_or_inline ~name:"held worker" (fun () ->
             Eio.Promise.await released));
         Eio.Promise.resolve prompt_sent ()
       in
       let returned = ref None in
       let prompt () =
         returned :=
           Some
             (Runtime_acp_client.prompt
                client
                ~session_id
                ~blocks:[ Runtime_acp_protocol.Text_block "ping" ]
                ~on_prompt_sent:hold_the_worker
                ())
       in
       (* The worker is released when this ends in a failure too, which would
          otherwise wait for it and never be reported. *)
       let stop_once_answered () =
         Fun.protect ~finally:(Eio.Promise.resolve stop) (fun () ->
           Eio.Promise.await sent;
           match Runtime_acp_session.set_mode client ~session_id ~mode_id:"any" with
           | Ok () -> ()
           | Error err -> failf "set_mode failed: %s" (Runtime_acp_error.error_to_string err))
       in
       Eio.Fiber.both
         (fun () -> Eio.Fiber.first prompt stop_once_answered)
         (fun () ->
            Eio.Promise.await stopped;
            Eio.Promise.resolve release ());
       match !returned with
       | Some (Ok result) ->
         check (option int) "with the counts of its journal" (Some (46670 + 12628))
           result.Runtime_acp_client.usage.Runtime_acp_usage.input_tokens
       | Some (Error err) -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
       | None -> fail "the stop dropped a prompt the host had answered")
;;

let test_muse_prompt_without_occupancy_counts_the_session_from_its_journal () =
  let result, _ =
    run_muse_prompt ~prior_context_used:30_000 ~writes_journal:true ~sends_occupancy:false ()
  in
  (match result.Runtime_acp_client.context_compaction with
   | Runtime_acp_client.No_compaction_observed -> ()
   | Runtime_acp_client.Compacted -> fail "a lower request count does not establish a compaction"
   | Runtime_acp_client.Compaction_unknown _ -> fail "the Muse journal was readable");
  let usage = result.Runtime_acp_client.usage in
  check (option int)
    "the newest request's counted input plus output, not the input of the whole \
     prompt"
    (Some (23429 + 36)) usage.Runtime_acp_usage.context_used;
  check (option int) "the rollover reads the same count" (Some (23429 + 36))
    (Keeper_acp_runtime.For_testing.effective_context_used usage);
  check (option int) "no window was sent" None usage.Runtime_acp_usage.context_size
;;

let test_muse_prompt_without_a_journal_keeps_the_prompt_and_says_why () =
  let result, sessions_directory =
    run_muse_prompt ~writes_journal:false ~sends_occupancy:true ()
  in
  check string "the reply" "pong" result.Runtime_acp_client.text;
  check (option int) "no token counts are made up" None
    result.Runtime_acp_client.usage.Runtime_acp_usage.input_tokens;
  check (option int) "the host's estimate is no count of the session" None
    result.Runtime_acp_client.usage.Runtime_acp_usage.context_used;
  match result.Runtime_acp_client.usage_source with
  | Runtime_acp_client.Usage_unreadable
      (Runtime_muse_session_log.Session_log_not_found { searched; session_id }) ->
    check string "where it looked" sessions_directory searched;
    check string "for which session" muse_journal_session_id session_id
  | Runtime_acp_client.Usage_from_acp
  | Runtime_acp_client.Usage_from_muse_journal _
  | Runtime_acp_client.Usage_unreadable _ -> fail "expected the journal to be reported missing"
;;

let suites =
  [ ( "host session tools and images"
    , [ test_case "Grok Build host session tools" `Quick test_grok_host_session_tools
      ; test_case "Mistral Vibe host session tools" `Quick test_vibe_host_session_tools
      ; test_case "Grok Build turn usage from _meta.usage" `Quick
            test_grok_prompt_usage_reads_the_turn_sum
      ; test_case "image update retains each distinct MIME and payload" `Quick
            test_image_update_keeps_distinct_media
      ; test_case "host-saved image path from ImageGen rawOutput" `Quick
            test_host_saved_image_path
      ; test_case "host-saved image read only from the session's images folder" `Quick
            test_read_host_saved_image
      ; test_case "Grok Build image_gen file becomes media" `Quick
            test_grok_build_image_gen_file_becomes_media
      ] )
  ; ( "session_context"
    , [ test_case "a usage_update after the prompt response stays with the session" `Quick
            test_a_usage_update_after_the_prompt_response_stays_with_the_session
      ; test_case "partial session usage preserves the last complete sample" `Quick
            test_partial_session_usage_preserves_last_complete_sample
      ] )
  ; ( "muse_usage_journal"
    , [ test_case "prompt writer reports only admitted input" `Quick test_prompt_writer_boundary
      ; test_case "prompt reads its token counts from the host journal" `Quick
            test_muse_prompt_reads_its_token_counts_from_the_host_journal
      ; test_case "with a pool in the process the journal is read on it" `Quick
            test_muse_prompt_reads_its_journal_on_the_pool
      ; test_case "a stop waits for the journal of an answered prompt" `Quick
            test_a_stop_waits_for_an_answered_muse_prompt
      ; test_case "prompt without occupancy counts the session from its journal" `Quick
            test_muse_prompt_without_occupancy_counts_the_session_from_its_journal
      ; test_case "prompt without a journal keeps the reply and says why" `Quick
            test_muse_prompt_without_a_journal_keeps_the_prompt_and_says_why
      ] )
  ; ( "wire"
    , [ test_case "session update & usage parsing" `Quick test_parse_wire_updates_and_usage
      ; test_case "driver-aware usage normalization (vibe + agy live payloads)" `Quick
            test_driver_aware_usage_normalization
      ; test_case "ACP report boundaries preserve absence, zero and contradictory splits" `Quick
          test_acp_report_boundaries
      ; test_case "exhaustive stop_reason mapping" `Quick test_stop_reason_mapping
      ; test_case "final message is the last messageId of the turn" `Quick
            test_final_message_is_the_last_message_of_the_turn
      ] )
  ]
