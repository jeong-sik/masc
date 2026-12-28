(* Use the worker's MCP server and SQLite journal with the host's decoders.
   The test supplies model results directly without invoking a provider. *)
module Action = Masc.Lane_addon_action
module Exact = Masc.Lane_addon_exact
module Host = Masc.Lane_addon_host_request
module Types = Masc.Lane_addon_types
module Call = Lane_addon_call_context
module J = Mcp_protocol.Jsonrpc
module Memory = Mcp_protocol_eio.Memory_transport
module Rpc = Mcp_protocol.Mcp_types
module Worker = Theme_studio_worker
module Server = Worker.Server (Memory)

let check = Alcotest.(check bool)
let equal label expected actual =
  if not (Yojson.Safe.equal expected actual) then
    Alcotest.failf "%s expected %s, received %s" label
      (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)

let get name = function
  | `Assoc fields ->
      (match List.assoc_opt name fields with
       | Some value -> value
       | None -> Alcotest.failf "missing %s" name)
  | _ -> Alcotest.failf "expected object containing %s" name

let items = function `List values -> values | _ -> Alcotest.fail "expected list"
let str = function `String value -> value | _ -> Alcotest.fail "expected string"
let one = function [item] -> item | _ -> Alcotest.fail "expected a single item"
let unwrap = function Ok value -> value | Error reason -> Alcotest.fail reason

let package () =
  let module Manifest = Masc.Lane_addon_manifest in
  let root = match Sys.getenv_opt "DUNE_SOURCEROOT" with
    | Some root -> root
    | None -> Filename.concat (Filename.dirname Sys.executable_name) "../.." in
  let path = Filename.concat root "addons/theme-studio/lane.toml" in
  unwrap (Manifest.load ~path |> Result.map_error Manifest.error_to_string)

let with_state f () =
  let state = Unix.realpath (Filename.temp_dir "theme-studio-" "") in
  let clean () =
    Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
    Unix.rmdir state in
  Fun.protect ~finally:clean (fun () -> f state)

let options state =
  match Types.with_state_directory ~directory:state (package ()).command with
  | "masc-addon-worker" :: "theme-studio" :: args -> unwrap (Worker.options_of_args args)
  | _ -> Alcotest.fail "the manifest must invoke the Theme Studio worker"

(* A tied clock exercises durable ordering even when answers race. *)
let now () = 1_800_000_000.

let run state use =
  let options = options state in
  Eio_main.run @@ fun _ ->
  let client, server = Memory.create_pair () in
  let (), value = Eio.Fiber.pair
      (fun () -> unwrap (Server.run options ~now ~transport:server))
      (fun () -> Fun.protect ~finally:(fun () -> Memory.close client) (fun () -> use client)) in
  value

let rpc client method_ params =
  let id = J.Int 1 in
  unwrap (Memory.write client (J.make_request ~id ~method_ ~params ()));
  match Memory.read client with
  | Some (Ok (J.Response response)) when response.id = id -> response.result
  | _ -> Alcotest.failf "%s received no response from Theme Studio" method_

let tool_schema client name =
  let tools = items (get "tools" (rpc client "tools/list" (`Assoc []))) in
  let tools = List.map (fun value -> unwrap (Rpc.tool_of_yojson value)) tools in
  let tool = one (List.filter (fun (tool : Rpc.tool) -> tool.name = name) tools) in
  tool.input_schema

let call client tool args =
  let params = `Assoc ["name", `String tool; "arguments", args] in
  unwrap (Rpc.tool_result_of_yojson (rpc client "tools/call" params))

let ok client tool args =
  let result = call client tool args in
  match result.is_error, result.structured_content with
  | Some false, Some output -> output
  | _ -> Alcotest.failf "%s failed" tool

let error client tool args =
  check (tool ^ " failed") true ((call client tool args).is_error = Some true)

let instance = "installed-studio"
let binding = ["sources", `List []; "records", `List []]

let observation ?(owner = instance) ?(inputs = []) fields =
  `Assoc ["context", Action.context owner; "binding", `Assoc fields; "sources", `List inputs]

let observe ?owner client =
  let packet = ok client "lane_observe" (observation ?owner binding) in
  let output = unwrap (Masc.Lane_addon_packet.decode packet) in
  check "no source coverage is claimed" true (output.coverage = []);
  output

let arguments ?(owner = instance) key action =
  Action.arguments ~instance_id:owner ~request_id:key ~action:(`Assoc action)

let compose ?owner client key action = ok client "lane_act" (arguments ?owner key action)

let design brief = ["kind", `String "compose"; "brief", `String brief]

let submit ?owner client key brief =
  let answer = compose ?owner client key (design brief) in
  equal "action accepted" (`String "confirmed") (get "status" answer);
  str (get "request_id" (get "result" answer))

let refused ?owner client key action =
  let answer = compose ?owner client key action in
  equal "no action occurred" (`String "failed_before_effect") (get "status" answer)

let requests ?after client =
  let page = ok client Types.host_requests_tool (Host.listing_arguments ~after) in
  unwrap (Host.page_of_json ~after page)
  |> List.map (function
       | Host.Exact_output request -> request
       | _ -> Alcotest.fail "Theme Studio requested something other than an Exact output")

let no_requests label client = check label true (requests client = [])

let message_text (request : Exact.request) =
  match request.messages with
  | [Exact.User { text; images = [] }] -> text
  | _ -> Alcotest.fail "a palette requires one text-only user message"

let delivery id result = Host.result_arguments ~request_id:id ~result

let deliver ?(accepted = true) client id result =
  let answer = ok client Types.host_result_tool (delivery id result) in
  check "delivery acknowledged" accepted (unwrap (Host.accepted_of_json answer))

let rows lane (output : Types.output) =
  List.filter (fun (row : Types.row) -> row.lane_id = lane) output.rows

let status output =
  let row = one (rows "themes/status" output) in
  `Assoc row.fields

let palettes output =
  rows "themes/palettes" output |> List.map (fun (row : Types.row) -> get "palette" (`Assoc row.fields))

let check_status output ~state ~pending ~total ~reason =
  let fields = status output in
  equal "last transition" (`String state) (get "state" fields);
  equal "pending" (`Int pending) (get "pending" fields);
  equal "published" (`Int total) (get "total" fields);
  equal "reason" reason (get "reason" fields)

let page_reader client =
  let name = Types.operator_tool in
  let schema = tool_schema client name in
  unwrap (Action.validate_value_schema schema);
  let read fields = Action.validate_input ~name ~schema (`Assoc fields) in
  check "the private tool refuses generation" true (Result.is_error (read (design "new")));
  fun cursor ->
    let args = unwrap (read ["kind", `String "palette_page"; "before", cursor]) in
    let packet = ok client name args in
    let observation_effect, page = Call.inspect_operator_reply packet in
    check "page reads leave the observation current" true (observation_effect = Some Call.Reads_only);
    page

let palette ?(name = "하늘빛") ?(base = "glass") ?(action = "#ffc98a") id =
  `Assoc ["id", `String id; "name", `String name; "base", `String base;
          "background", `String "#071d22"; "panel", `String "#0d3036";
          "text", `String "#e5fff7"; "accent", `String "#7cf6e7"; "action", `String action]

let set name value = function
  | `Assoc fields -> `Assoc ((name, value) :: List.remove_assoc name fields)
  | _ -> Alcotest.fail "cannot edit a non-object"

let answered palette = `Assoc ["status", `String "answered"; "slot", `String "fixture"; "output", palette]
