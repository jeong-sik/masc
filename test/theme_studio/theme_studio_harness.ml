(* Use the worker's real MCP server, SQLite journal and package. The only
   stand-in is the host that collects requests and supplies model results. *)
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

let with_state f () =
  let state = Unix.realpath (Filename.temp_dir "theme-studio-" "") in
  let clean () =
    Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
    Unix.rmdir state in
  Fun.protect ~finally:clean (fun () -> f state)

let options state = unwrap (Worker.options_of_args ["--state-dir"; state])

(* A tied clock exercises durable ordering even when answers race. *)
let now () = 1_800_000_000.

let run state use =
  Eio_main.run @@ fun _ ->
  let client, server = Memory.create_pair () in
  let (), value = Eio.Fiber.pair
      (fun () -> unwrap (Server.run (options state) ~now ~transport:server))
      (fun () -> Fun.protect ~finally:(fun () -> Memory.close client) (fun () -> use client)) in
  value

let rpc client method_ params =
  let id = J.Int 1 in
  unwrap (Memory.write client (J.make_request ~id ~method_ ~params ()));
  match Memory.read client with
  | Some (Ok (J.Response response)) when response.id = id -> response.result
  | _ -> Alcotest.failf "%s received no response from Theme Studio" method_

let call client tool args =
  let params = `Assoc ["name", `String tool; "arguments", `Assoc args] in
  unwrap (Rpc.tool_result_of_yojson (rpc client "tools/call" params))

let ok client tool args =
  let result = call client tool args in
  match result.is_error, result.structured_content with
  | Some false, Some output -> output
  | _ -> Alcotest.failf "%s failed" tool

let error client tool args =
  check (tool ^ " failed") true ((call client tool args).is_error = Some true)

let context instance =
  `Assoc ["instance_id", `String instance; "incarnation", `String instance]

let instance = "installed-studio"
let binding = ["sources", `List []; "records", `List []]

let observation ?(owner = instance) ?(inputs = []) fields =
  ["context", context owner; "binding", `Assoc fields; "sources", `List inputs]

let observe ?owner client = ok client "lane_observe" (observation ?owner binding)

let compose ?(owner = instance) client key action =
  ok client "lane_act" ["context", context owner; "request_id", `String key; "action", `Assoc action]

let design brief = ["kind", `String "compose"; "brief", `String brief]

let submit ?owner client key brief =
  let answer = compose ?owner client key (design brief) in
  equal "action accepted" (`String "confirmed") (get "status" answer);
  get "request_id" (get "result" answer)

let refused ?owner client key action =
  let answer = compose ?owner client key action in
  equal "no action occurred" (`String "failed_before_effect") (get "status" answer)

let requests ?after client =
  let args = match after with None -> [] | Some id -> ["after", id] in
  get "requests" (ok client "lane_host_requests" args) |> items

let delivery id result = ["request_id", id; "result", result]

let deliver ?(accepted = true) client id result =
  let answer = ok client "lane_host_result" (delivery id result) in
  equal "delivery acknowledged" (`Assoc ["accepted", `Bool accepted]) answer

let rows lane output =
  List.filter (fun row -> get "lane_id" row = `String lane) (items (get "rows" output))

let status output = get "fields" (one (rows "themes/status" output))
let palettes output = rows "themes/palettes" output |> List.map (fun row -> get "palette" (get "fields" row))

let check_status output ~state ~pending ~total ~reason =
  let fields = status output in
  equal "last transition" (`String state) (get "state" fields);
  equal "pending" (`Int pending) (get "pending" fields);
  equal "published" (`Int total) (get "total" fields);
  equal "reason" reason (get "reason" fields)

let older client cursor =
  let packet = ok client Call.operator_tool ["kind", `String "palette_page"; "before", cursor] in
  let effect, page = Call.inspect_operator_reply packet in
  check "page reads leave the observation current" true (effect = Some Call.Reads_only);
  page

let palette ?(name = "하늘빛") ?(base = "glass") ?(action = "#ffc98a") id =
  `Assoc ["id", `String id; "name", `String name; "base", `String base;
          "background", `String "#071d22"; "panel", `String "#0d3036";
          "text", `String "#e5fff7"; "accent", `String "#7cf6e7"; "action", `String action]

let set name value = function
  | `Assoc fields -> `Assoc ((name, value) :: List.remove_assoc name fields)
  | _ -> Alcotest.fail "cannot edit a non-object"

let answered palette = `Assoc ["status", `String "answered"; "slot", `String "fixture"; "output", palette]
