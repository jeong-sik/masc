module S = Mcp_protocol.Mcp_types
module Study = Operator_quiz.Parts.Study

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

let modes =
  let reads = List.map (fun format -> Study.Read { format; initial_window_hours = None }) Study.formats in
  `List (List.map (fun mode -> `String (Study.name mode)) (reads @ [ Study.Review () ]))

(* The object node carries nothing but its alternatives: the host checker
   refuses required or additionalProperties on an object without properties. *)
let action = `Assoc [ "type", `String "object"; "oneOf", `List [
    action_kind ~title:"질문 만들기" ~kind:"compose"
      ~description:"바뀐 기록을 읽고 문제를 내거나 놓친 문제를 다시 냅니다."
      [ "questions", `Assoc [ "type", `String "integer"; "minimum", `Int 1; "title", `String "질문 수";
                              "description", `String "한 번에 풀 최대 문항 수입니다." ];
        "mode", `Assoc [ "type", `String "string"; "title", `String "풀이 방식"; "enum", modes;
                         "description", `String "mixed는 섞어서, quick은 하나 고르기, explain은 직접 설명하기, review는 틀리거나 건너뛴 문제를 다시 풉니다." ];
        "initial_window_hours", `Assoc [ "type", `String "integer"; "minimum", `Int 1;
                                        "title", `String "처음 읽을 범위(시간)";
                                        "description", `String "처음 읽는 출처에서 몇 시간 전부터 볼지 정합니다. review에서는 비워 두세요." ] ]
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
let operator =
  tool ~read_only:true Lane_addon_call_context.operator_tool
    "Read a page of this study revision. An ask id selects one round and the open review cards."
    (closed ~required:["kind"; "revision"; "offset"]
      [ "kind", `Assoc ["type", `String "string"; "const", `String "study_page"];
        "revision", `Assoc text;
        "offset", `Assoc ["type", `String "integer"; "minimum", `Int 0];
        "ask_id", `Assoc text ])

let all = [ observe; act; host_requests; host_result; operator ]
