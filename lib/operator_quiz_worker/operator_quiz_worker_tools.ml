module S = Mcp_protocol.Mcp_types

let text = [ "type", `String "string"; "minLength", `Int 1 ]
let described description = `Assoc (text @ [ "description", `String description ])

let closed ?(required = []) properties =
  `Assoc ([ "type", `String "object"; "additionalProperties", `Bool false ]
          @ (match required with [] -> [] | _ :: _ -> [ "required", `List (List.map (fun key -> `String key) required) ])
          @ [ "properties", `Assoc properties ])

let context = closed ~required:[ "instance_id"; "incarnation" ] [ "instance_id", `Assoc text; "incarnation", `Assoc text ]

(* One alternative of the action: a closed object whose kind is fixed, so
   the host refuses a member another kind uses before the worker sees it. *)
let action_kind ~title ~kind ~description members required =
  `Assoc [ "type", `String "object"; "title", `String title; "description", `String description;
           "additionalProperties", `Bool false;
           "required", `List (List.map (fun key -> `String key) ("kind" :: required));
           "properties", `Assoc (("kind", `Assoc [ "type", `String "string"; "const", `String kind ]) :: members) ]

(* The object node carries nothing but its alternatives: the host checker
   refuses required or additionalProperties on an object without properties. *)
let action = `Assoc [ "type", `String "object"; "oneOf", `List [
    action_kind ~title:"Compose" ~kind:"compose" ~description:"Start a quiz session"
      [ "questions", `Assoc [ "type", `String "integer"; "minimum", `Int 1;
                              "description", `String "How many questions to write" ] ]
      [ "questions" ];
    action_kind ~title:"Dispute" ~kind:"dispute" ~description:"Ask for one answered question to be graded again"
      [ "ask_id", described "The answered question's ask";
        "question_id", described "The question within that ask";
        "note", described "What is wrong with the grade" ]
      [ "ask_id"; "question_id"; "note" ];
    action_kind ~title:"Export" ~kind:"export" ~description:"Return the whole log" [] [] ] ]

let action_schema =
  closed ~required:[ "context"; "request_id"; "action" ] [ "context", context; "request_id", `Assoc text; "action", action ]

let observe_schema =
  closed ~required:[ "context"; "binding"; "sources" ]
    [ "context", context; "binding", `Assoc [ "type", `String "object" ];
      "sources", `Assoc [ "type", `String "array"; "items", `Assoc [ "type", `String "object" ] ] ]

let empty_schema = closed []

let result_schema =
  closed ~required:[ "request_id"; "result" ] [ "request_id", `Assoc text; "result", `Assoc [ "type", `String "object" ] ]

let tool ?output_schema ~read_only name description input_schema : S.tool =
  { name; description = Some description; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = Some { title = None; read_only_hint = Some read_only; destructive_hint = Some false;
                         idempotent_hint = Some true; open_world_hint = Some false } }

let observe =
  tool ~output_schema:Addon_worker.output_schema ~read_only:false "lane_observe"
    "Publish the quiz sessions, reveals, topics, items and measures." observe_schema

let act =
  tool ~read_only:false "lane_act"
    "compose: start a quiz session; dispute: grade one answered question again with a note; export: return the whole log."
    action_schema

let host_requests = tool ~read_only:true "lane_host_requests" "The host requests this package waits for." empty_schema
let host_result = tool ~read_only:false "lane_host_result" "Consume one delivered host request result." result_schema
let all = [ observe; act; host_requests; host_result ]
