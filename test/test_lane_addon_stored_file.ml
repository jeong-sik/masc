(* A stored file as an argument of an Add-on's tool. The package marks the
   argument, the host reads the file for the Keeper that calls, and the worker
   gets its bytes. *)
open Alcotest
open Masc
module Call = Lane_addon_call_context
module Protocol = Lane_addon_worker_protocol

let tool_name = "read_page"

(* Offers one tool with the schema that it is started with, writes down every
   call and answers with what the call brought. *)
let server = {|import json,sys
calls, schema = sys.argv[1], json.loads(sys.argv[2])
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request: continue
    method = request["method"]
    if method == "initialize":
        result = {"protocolVersion":"2025-11-25","capabilities":{"tools":{}},
            "serverInfo":{"name":"reads-a-page","version":"1"}}
    elif method == "tools/list":
        result = {"tools":[{"name":"lane_observe","inputSchema":{"type":"object"}},
            {"name":"lane_call","inputSchema":{"type":"object"}},
            {"name":"read_page","inputSchema":schema}]}
    elif method == "tools/call":
        with open(calls,"a") as output: output.write(request["params"]["name"]+"\n")
        result = {"content":[],"structuredContent":request["params"]["arguments"]}
    else: raise RuntimeError(method)
    print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
|}

type worker =
  { clock : float Eio.Time.clock_ty Eio.Resource.t
  ; base_path : string
  ; protocol : Protocol.t
  ; started : (unit, Protocol.error) result
  ; called : unit -> string (* the tools it was called with, one a line *)
  }

let max_message = 65536

let schema_of properties =
  `Assoc [ "type", `String "object"; "additionalProperties", `Bool false; "properties", `Assoc properties ]

let with_worker ?(tool_invocation = Lane_addon_types.Host_context) ?(tool_hooks = [ Lane_addon_types.Validate_input ])
    properties f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base_path = Unix.realpath (Filename.temp_dir "masc-stored-file-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let calls = Filename.concat base_path "calls" in
  let contract =
    Protocol.contract ~host_requests:false ~action_tool:None ~tool_invocation ~exported_tools:[ tool_name ]
      ~tool_hooks ~max_reply_bytes:max_message
    |> Result.get_ok
  in
  let protocol = Protocol.create ~instance_id:"reads-a-page" ~contract () in
  let client =
    Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env) ~command:"python3"
      ~args:[ "-c"; server; calls; Yojson.Safe.to_string (schema_of properties) ] ~max_response_bytes:max_message ()
    |> Result.get_ok
  in
  Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) @@ fun () ->
  f { clock = Eio.Stdenv.clock env; base_path; protocol
    ; started = Protocol.initialize protocol client
    ; called = (fun () ->
        if Sys.file_exists calls then In_channel.with_open_bin calls In_channel.input_all else "") }

let plain = `Assoc [ "type", `String "string" ]
let marked ~max_bytes = `Assoc [ "type", `String "string"; Call.stored_file_mark ~max_bytes ]

(* What a tool made, or a finished download. *)
let store worker bytes =
  let file =
    Tool_blob_store.put_durable (Tool_blob_store.create ~base_path:worker.base_path) ~bytes
      ~mime:"application/octet-stream"
  in
  Agent_core_sha256.to_hex file.Tool_output.sha256

(* A file that this Keeper holds and has not posted. *)
let attach worker ~keeper ~filename bytes =
  match
    Attachment_store.put (Attachment_store.create ~base_path:worker.base_path) ~filename
      ~origin:Attachment_store.Tool_capture ~created_by:keeper
      ~retention:(Attachment_store.Ephemeral { keeper }) ~bytes
  with
  | Ok meta -> meta
  | Error error -> fail (Attachment_store.put_error_to_string error)

let call worker ~principal arguments =
  Protocol.call_exported_tool ~stored_files:(Lane_addon_stored_file.reader ~base_path:worker.base_path)
    ~principal worker.protocol ~name:tool_name ~arguments

let envelope = function
  | Ok reply -> Option.get reply.Mcp_protocol.Mcp_types.structured_content
  | Error _ -> fail "the call did not reach the worker"

(* What the call brought to the worker. *)
let brought answer =
  match Call.of_json (envelope answer) with
  | Ok brought -> brought
  | Error detail -> fail detail

let rejected = function
  | Error (Protocol.Host_refusal (Call.Rejected why)) -> why
  | Error _ -> fail "the call failed for another reason"
  | Ok _ -> fail "the worker got the call"

(* The tools of the worker as a Keeper has them. *)
let descriptors worker =
  let owner =
    Lane_addon_tool_export.create_owner ~installation_id:"pages" ~package_id:"pages" ~instance_id:"pages-1"
  in
  List.map (fun tool -> Keeper_lane_addon_descriptor.create (Lane_addon_tool_export.create ~owner ~tool))
    (Protocol.exported_tools worker.protocol)

let known_tools worker = Keeper_identity_tool_index.of_tools ~descriptors:(descriptors worker) []

(* What the Keeper's approval gate makes of the call before it runs. *)
let ask worker ~keeper arguments =
  let gate =
    Keeper_tool_approval_gate.create ~occurrence_for:(Fun.const None)
      ~origin:Keeper_tool_approval_gate.Non_slack ~redact_text:Fun.id
      ~registry:(Keeper_tool_approval_registry.create ()) ~late_approvals:(Keeper_late_approval.create ())
      ~publish:ignore ~clock:worker.clock ~base_path:worker.base_path ~keeper_name:keeper
      ~timeout_sec:(Fun.const None)
  in
  let invocation =
    Agent_core.Tool_contract.(
      Invocation.create ~tool_use_id:"call-1" ~turn:1
        ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = Serial }
        ~completion:Continue_after_success)
  in
  gate.Keeper_tool_approval_gate.pre_tool_use
    ~identity_tool_index:(known_tools worker)
    (Agent_core.Hooks.PreToolUse { invocation; tool_name; input = arguments; usage = None })

let question = function
  | Agent_core.Hooks.ElicitToolApproval { question; because = _ } -> question
  | Block why -> fail ("refused before anybody was asked: " ^ why)
  | _ -> fail "nobody is asked"

let contains = String_util.contains_substring
let keeper = "keeper-a"
let page = "<!doctype html><title>Orders</title>" ^ String.make 3000 'a'

let json = testable Yojson.Safe.pp Yojson.Safe.equal

let check_what_a_model_reads worker properties =
  check (list json) "a model reads the tool without the marks" [ schema_of properties ]
    (List.map (fun (tool : Keeper_tool_descriptor.t) -> tool.input_schema) (descriptors worker))

let test_the_whole_way () =
  with_worker [ "page", marked ~max_bytes:4096; "orders", marked ~max_bytes:4096; "why", plain ]
  @@ fun worker ->
  check_what_a_model_reads worker [ "page", plain; "orders", plain; "why", plain ];
  let stored = store worker page in
  let rows = "id,total\n1,20\n" in
  let orders = attach worker ~keeper ~filename:"orders.csv" rows in
  let asked = question (ask worker ~keeper (`Assoc [ "page", `String stored ])) in
  check bool "whoever answers reads how large the page is" true
    (contains asked (Printf.sprintf "(%d bytes)" (String.length page)));
  check bool "and no hash" false (contains asked stored);
  check bool "a file with a name is asked about by its name" true
    (contains (question (ask worker ~keeper (`Assoc [ "orders", `String orders.id ])))
       (Printf.sprintf "orders.csv (%d bytes)" (String.length rows)));
  let arguments =
    `Assoc [ "page", `String stored; "orders", `String orders.id; "why", `String "a phone is narrower" ]
  in
  let came = brought (call worker ~principal:(Call.Keeper keeper) arguments) in
  check string "one call" "lane_call\n" (worker.called ());
  check bool "the arguments are the ones the Keeper wrote" true (Yojson.Safe.equal arguments came.arguments);
  check (list (triple string string string)) "each file under the reference that names it"
    [ stored, "application/octet-stream", page
    ; orders.id, Attachment_store.mime_type_of_content orders.content, rows ]
    (List.map (fun (reference, { Call.mime_type; bytes }) -> reference, mime_type, bytes) came.files);
  let twice = `Assoc [ "page", `String stored; "orders", `String stored ] in
  check (list string) "a file that two arguments name comes once" [ stored ]
    (List.map fst (brought (call worker ~principal:(Call.Keeper keeper) twice)).files)

let test_a_file_of_another_keeper () =
  with_worker [ "page", marked ~max_bytes:4096 ] @@ fun worker ->
  let theirs = attach worker ~keeper:"keeper-b" ~filename:"draft.txt" "not posted yet" in
  let named reference = `Assoc [ "page", `String reference ] in
  List.iter (fun reference ->
      ignore (rejected (call worker ~principal:(Call.Keeper keeper) (named reference)));
      match ask worker ~keeper (named reference) with
      | Block _ -> ()
      | _ -> fail "somebody was asked about a file that this Keeper may not read")
    [ theirs.id; Agent_core_sha256.to_hex theirs.sha256 ];
  List.iter (fun principal -> ignore (rejected (call worker ~principal (named theirs.id))))
    Call.[ Operator; Authenticated_agent keeper; Host_actor keeper; Anonymous ];
  check string "the worker heard nothing of it" "" (worker.called ());
  ignore (envelope (call worker ~principal:(Call.Keeper "keeper-b") (named theirs.id)))

let test_what_names_no_file () =
  with_worker [ "page", marked ~max_bytes:4096 ] @@ fun worker ->
  List.iter (fun reference ->
      let arguments = `Assoc [ "page", `String reference ] in
      ignore (rejected (call worker ~principal:(Call.Keeper keeper) arguments));
      match ask worker ~keeper arguments with
      | Block _ -> ()
      | _ -> fail "somebody was asked about a file that is not there")
    [ "page.html"; String.make 64 '0'; Attachment_store.id_prefix ^ String.make 64 '0' ];
  check string "the worker heard nothing of it" "" (worker.called ())

let test_a_file_over_the_bound () =
  with_worker [ "page", marked ~max_bytes:100 ] @@ fun worker ->
  let send bytes =
    call worker ~principal:(Call.Keeper keeper) (`Assoc [ "page", `String (store worker bytes) ])
  in
  let why = rejected (send (String.make 101 'a')) in
  check (pair bool bool) "the refusal says how large it is and how large it may be" (true, true)
    (contains why "101 bytes", contains why "at most 100");
  check string "the worker heard nothing of it" "" (worker.called ());
  ignore (envelope (send (String.make 100 'a')))

let test_the_files_of_a_list () =
  let pictures artifact =
    [ "pictures", `Assoc [ "type", `String "array"; "items", schema_of [ "name", plain; "artifact", artifact ] ] ]
  in
  with_worker (pictures (marked ~max_bytes:100)) @@ fun worker ->
  check_what_a_model_reads worker (pictures plain);
  let of_files references =
    let picture reference = `Assoc [ "name", `String "loaf"; "artifact", `String reference ] in
    `Assoc [ "pictures", `List (List.map picture references) ]
  in
  let send references = call worker ~principal:(Call.Keeper keeper) (of_files references) in
  let loaf = store worker (String.make 40 'a') in
  let oven = (attach worker ~keeper ~filename:"oven.txt" (String.make 60 'b')).id in
  check (result json string) "whoever approves the call reads a name and a size for each"
    (Ok (of_files [ String.sub loaf 0 12 ^ " (40 bytes)"; "oven.txt (60 bytes)" ]))
    (Keeper_outside_text.shown_input ~base_path:worker.base_path ~keeper_name:keeper
       ~identity_tool_index:(known_tools worker) ~tool_name ~input:(of_files [ loaf; oven ]));
  let came = brought (send [ loaf; oven; loaf ]) in
  check json "the arguments are the ones the Keeper wrote" (of_files [ loaf; oven; loaf ]) came.arguments;
  check (list string) "each file comes once, and counts once" [ loaf; oven ] (List.map fst came.files);
  let why = rejected (send [ loaf; store worker "c"; oven ]) in
  check (pair bool bool) "the bound is on all of them together" (true, true)
    (contains why "101 bytes", contains why "at most 100");
  let theirs = (attach worker ~keeper:"keeper-b" ~filename:"draft.txt" "not posted yet").id in
  check bool "a refusal says which one it is" true (contains (rejected (send [ loaf; theirs ])) "pictures/1/artifact");
  check string "the worker heard of one call" "lane_call\n" (worker.called ())

let test_a_package_without_a_mark () =
  with_worker [ "page", plain ] @@ fun worker ->
  let arguments = `Assoc [ "page", `String (store worker page) ] in
  check bool "the worker gets the same message as before" true
    (Yojson.Safe.equal
       (Call.to_json ~tool:tool_name ~arguments ~principal:(Call.Keeper keeper))
       (envelope (call worker ~principal:(Call.Keeper keeper) arguments)))

let test_a_mark_this_host_does_not_know () =
  let starts ?tool_invocation property =
    with_worker ?tool_invocation ~tool_hooks:[] [ "page", property ] @@ fun worker ->
    Result.is_ok worker.started
  in
  let mark = Call.stored_file_mark ~max_bytes:1 in
  check bool "the mark that it knows" true (starts (marked ~max_bytes:1));
  List.iter (fun (what, property) -> check bool what false (starts property))
    [ "a bound above the largest file", marked ~max_bytes:(Tool_blob_store.max_served_bytes + 1)
    ; "a bound that lets nothing in", marked ~max_bytes:0
    ; "a bound that stands alone", `Assoc [ "type", `String "string"; Call.stored_file_marker, `Int 1 ]
    ; "a number", `Assoc [ "type", `String "integer"; mark ]
    ; "a list", `Assoc [ "type", `String "array"; "items", plain; mark ]
    ; "one of several forms", `Assoc [ "oneOf", `List [ marked ~max_bytes:1; plain ] ]
    ; "another word", `Assoc [ "type", `String "string"; "x-io.github.jeong-sik/masc.stored-folder", `Bool true ]
    ];
  check bool "a worker that is not told who calls" false
    (starts ~tool_invocation:Lane_addon_types.Direct (marked ~max_bytes:1));
  (* No mark can stand on it, and no turn can offer the tool. *)
  check bool "an argument that is no schema" false (starts (`String "string"))

let test_the_files_of_design_studio () =
  let open Design_studio_worker in
  let exported = List.map (fun (export : Exports.t) -> export.name) Exports.all in
  let marked (tool : Mcp_protocol.Mcp_types.tool) =
    match Lane_addon_tool_hooks.prepare ~hooks:[ Lane_addon_types.Validate_input ] tool with
    | Ok hooks ->
      List.map (fun mark -> tool.name, Lane_addon_stored_file.place mark)
        (Lane_addon_tool_hooks.stored_files hooks)
    | Error why -> fail why
  in
  check (list (pair string string)) "this host reads the tools of the package that it carries"
    [ "design_draw", "pictures/*/artifact"; "design_draw", "fonts/*/artifact"; "design_import", "artifact" ]
    (List.filter (fun (tool : Mcp_protocol.Mcp_types.tool) -> List.mem tool.name exported) Ports.all
     |> List.concat_map marked)

let () =
  run "A stored file as an argument of an Add-on"
    [ "host",
      [ test_case "the worker gets the bytes, a person the name and size" `Quick test_the_whole_way
      ; test_case "a file of another Keeper goes nowhere" `Quick test_a_file_of_another_keeper
      ; test_case "what names no file goes nowhere" `Quick test_what_names_no_file
      ; test_case "a file over the bound goes nowhere" `Quick test_a_file_over_the_bound
      ; test_case "the files of a list come with one call" `Quick test_the_files_of_a_list
      ; test_case "a package without a mark" `Quick test_a_package_without_a_mark
      ; test_case "a mark that this host does not know" `Quick test_a_mark_this_host_does_not_know
      ; test_case "Design Studio marks the files that it takes" `Quick test_the_files_of_design_studio
      ]
    ]
