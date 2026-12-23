module S = Mcp_protocol.Mcp_types

let text = [ "type", `String "string"; "minLength", `Int 1 ]

(* A person fills the action in a form the host draws from this schema: its
   titles and descriptions are the words of that form. *)
let asked title description = `Assoc (text @ [ "title", `String title; "description", `String description ])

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
    action_kind ~title:"질문 만들기" ~kind:"compose"
      ~description:"작업 기록을 바탕으로 질문을 만듭니다. 답변은 승인 화면에서 받습니다."
      [ "questions", `Assoc [ "type", `String "integer"; "minimum", `Int 1; "title", `String "질문 수";
                              "description", `String "한 번에 만들 질문의 개수입니다." ] ]
      [ "questions" ];
    action_kind ~title:"채점 이의 제기" ~kind:"dispute"
      ~description:"이미 답한 문항 하나를 다시 채점하게 합니다."
      [ "ask_id", asked "답변한 요청 ID" "답한 문항이 들어 있던 요청입니다.";
        "question_id", asked "문항 ID" "그 요청 안의 문항입니다.";
        "note", asked "채점을 다시 봐야 하는 이유" "채점에서 무엇이 잘못됐는지 적으세요." ]
      [ "ask_id"; "question_id"; "note" ];
    action_kind ~title:"기록 내보내기" ~kind:"export"
      ~description:"퀴즈 기록 전체를 요청합니다. 결과는 실행 내역에서 확인하세요." [] [] ] ]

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
