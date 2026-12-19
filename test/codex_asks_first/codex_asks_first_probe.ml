(* The two programs the Codex walk measurement hands to Codex
   (RFC-a-walk-runs-on-a-runtime-that-asks-first §4.4): the hook Codex asks
   before a tool call, and a stdio MCP server whose tools and resource a
   refused call must not reach. Each appends what it was asked to a log the
   measurement reads, one JSON value a line. The server logs every message
   it is sent; which of them belong to starting a session is the
   measurement's to say.

     codex_asks_first_probe hook <log> refuse
     codex_asks_first_probe hook <log> admit <heard name> ...
     codex_asks_first_probe hook <log> exit-one
     codex_asks_first_probe hook <log> never-answer <seconds>
     codex_asks_first_probe mcp <log> <resource uri> *)

let append_line path line =
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_APPEND; Unix.O_CREAT ] 0o600 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
       let bytes = Bytes.of_string (line ^ "\n") in
       let rec write offset =
         if offset < Bytes.length bytes
         then write (offset + Unix.write fd bytes offset (Bytes.length bytes - offset))
       in
       write 0)
;;

let json_of_text text =
  match Yojson.Safe.from_string text with
  | json -> Some json
  | exception (Yojson.Json_error _ | Yojson.End_of_input) -> None
;;

type hook_answer =
  | Refuse
  | Admit of string list
  | Exit_one
  | Never_answer of int (* seconds *)

(* Exit status 2 is the one Codex reads as a refusal, with the reason on
   stderr; 0 lets the call through. *)
let refusal_status = 2

let refuse () =
  prerr_endline "refused by the walk hook";
  exit refusal_status
;;

let hook ~log answer =
  let asked = In_channel.input_all stdin in
  let question =
    match json_of_text asked with
    | Some json -> json
    | None -> `Assoc [ "unread", `String asked ]
  in
  append_line log (Yojson.Safe.to_string question);
  match answer with
  | Exit_one -> exit 1
  | Never_answer seconds ->
    (* Codex ends it at the hook's time limit. Left behind by a Codex that
       ended first, it ends by itself. *)
    Unix.sleep seconds;
    exit 1
  | Refuse -> refuse ()
  | Admit heard ->
    (match question with
     | `Assoc fields ->
       (match List.assoc_opt "tool_name" fields with
        | Some (`String name) when List.mem name heard -> exit 0
        | Some _ | None -> refuse ())
     | _ -> refuse ())
;;

let mcp_tools =
  let tool name =
    `Assoc
      [ "name", `String name
      ; "description", `String "A tool of the measurement's probe server."
      ; "inputSchema", `Assoc [ "type", `String "object" ]
      ]
  in
  (* [masc_lookup] is also the name of the MASC tool the measurement gives, so
     the hook hears both and the two heard names can be compared. *)
  `List [ tool "masc_lookup"; tool "probe_tool" ]
;;

(* What the server answers with when [initialize] names no version. *)
let mcp_protocol_version = "2025-06-18"
let text_mime_type = "text/plain"

let mcp ~log ~resource_uri =
  let send json =
    print_string (Yojson.Safe.to_string json);
    print_newline ()
  in
  let reply id result = send (`Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", result ]) in
  let request id method_ params =
    match method_ with
    | "initialize" ->
      let version =
        match params with
        | `Assoc fields ->
          (match List.assoc_opt "protocolVersion" fields with
           | Some (`String version) -> version
           | Some _ | None -> mcp_protocol_version)
        | _ -> mcp_protocol_version
      in
      reply
        id
        (`Assoc
           [ "protocolVersion", `String version
           ; "capabilities", `Assoc [ "tools", `Assoc []; "resources", `Assoc [] ]
           ; "serverInfo", `Assoc [ "name", `String "masc-probe"; "version", `String "0" ]
           ])
    | "ping" -> reply id (`Assoc [])
    | "tools/list" -> reply id (`Assoc [ "tools", mcp_tools ])
    | "tools/call" ->
      reply
        id
        (`Assoc
           [ "content", `List [ `Assoc [ "type", `String "text"; "text", `String "the probe tool ran" ] ]
           ; "isError", `Bool false
           ])
    | "resources/list" ->
      reply
        id
        (`Assoc
           [ ( "resources"
             , `List
                 [ `Assoc
                     [ "uri", `String resource_uri
                     ; "name", `String "probe"
                     ; "mimeType", `String text_mime_type
                     ]
                 ] )
           ])
    | "resources/templates/list" -> reply id (`Assoc [ "resourceTemplates", `List [] ])
    | "resources/read" ->
      reply
        id
        (`Assoc
           [ ( "contents"
             , `List
                 [ `Assoc
                     [ "uri", `String resource_uri
                     ; "mimeType", `String text_mime_type
                     ; "text", `String "the probe resource was read"
                     ]
                 ] )
           ])
    | _ ->
      send
        (`Assoc
           [ "jsonrpc", `String "2.0"
           ; "id", id
           ; "error", `Assoc [ "code", `Int (-32601); "message", `String "Method not found" ]
           ])
  in
  let logged json = append_line log (Yojson.Safe.to_string json) in
  let unread line = logged (`Assoc [ "unread", `String line ]) in
  let rec loop () =
    match In_channel.input_line stdin with
    | None -> ()
    | Some line ->
      (match json_of_text line with
       | Some (`Assoc fields) ->
         (match List.assoc_opt "method" fields with
          | Some (`String method_) ->
            let params = Option.value (List.assoc_opt "params" fields) ~default:`Null in
            (* Logged before the answer is written, so the line is there by
               the time Codex goes on with the call. *)
            logged (`Assoc [ "method", `String method_; "params", params ]);
            (match List.assoc_opt "id" fields with
             | Some id -> request id method_ params
             | None -> () (* a notification *))
          (* An answer to a request this server never sends. *)
          | Some _ | None -> unread line)
       | Some _ | None -> unread line);
      loop ()
  in
  loop ()
;;

let usage_status = 64

let () =
  match Array.to_list Sys.argv with
  | [ _; "hook"; log; "refuse" ] -> hook ~log Refuse
  | _ :: "hook" :: log :: "admit" :: heard -> hook ~log (Admit heard)
  | [ _; "hook"; log; "exit-one" ] -> hook ~log Exit_one
  | [ _; "hook"; log; "never-answer"; seconds ] ->
    (match int_of_string_opt seconds with
     | Some seconds when seconds > 0 -> hook ~log (Never_answer seconds)
     | Some _ | None ->
       prerr_endline "never-answer takes a number of seconds above 0";
       exit usage_status)
  | [ _; "mcp"; log; resource_uri ] -> mcp ~log ~resource_uri
  | _ ->
    prerr_endline
      "usage: codex_asks_first_probe (hook <log> (refuse | admit <name>... | exit-one | \
       never-answer <seconds>) | mcp <log> <resource uri>)";
    exit usage_status
;;
