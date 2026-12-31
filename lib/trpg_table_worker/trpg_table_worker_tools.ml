module S = Mcp_protocol.Mcp_types
module Package = Trpg_table.Package
module Ending = Trpg_table.Ending
module Next = Trpg_campaigns_laws

open Result.Syntax

let observe = "lane_observe"
let act = "lane_act"
let host_requests = "lane_host_requests"
let host_result = "lane_host_result"

(* -- Schemas. -- *)

let string text : Yojson.Safe.t = `String text
let names texts : Yojson.Safe.t = `List (List.map string texts)
let text_fields : (string * Yojson.Safe.t) list = [ "type", `String "string"; "minLength", `Int 1 ]
let text : Yojson.Safe.t = `Assoc text_fields

let closed ?(more = []) ?(required = []) properties : Yojson.Safe.t =
  `Assoc (("type", `String "object") :: more
          @ [ "additionalProperties", `Bool false; "required", names required; "properties", `Assoc properties ])

let every ?more properties = closed ?more ~required:(List.map fst properties) properties

let next, stop = Ending.next_name Next.Next, Ending.next_name Next.Stop

(* -- What the host calls. -- *)

let context = every [ "instance_id", text; "incarnation", text ]
let nothing : Yojson.Safe.t = `Assoc [ "type", `String "array"; "maxItems", `Int 0; "items", closed [] ]
let observing = every [ "context", context; "binding", every [ "sources", nothing ]; "sources", nothing ]

(* A person fills the action in a form that the host draws from this schema, so
   its titles and descriptions are the words of that form. *)

let titled ?about title fields : Yojson.Safe.t =
  `Assoc (fields @ [ "title", `String title ]
          @ Option.fold ~none:[] ~some:(fun about -> [ "description", `String about ]) about)

let number ?minimum () : (string * Yojson.Safe.t) list =
  ("type", `String "integer") :: Option.fold ~none:[] ~some:(fun least -> [ "minimum", `Int least ]) minimum

let yes_or_no : (string * Yojson.Safe.t) list = [ "type", `String "boolean" ]

(* One of these values, each with the name that the form shows. *)
let chosen ?about title values =
  let one (value, name) : Yojson.Safe.t =
    `Assoc [ "type", `String "string"; "const", `String value; "title", `String name ] in
  titled ?about title [ "type", `String "string"; "oneOf", `List (List.map one values) ]

let theme_names = [ "classic", "클래식"; "dungeon", "던전"; "sea", "바다"; "space", "우주" ]
let ruleset_names = [ "basic", "기본" ]

(* A theme or a ruleset that the package gained and nobody named here ends the
   worker as it starts. *)
let named names value = match List.assoc_opt value names with
  | Some name -> Ok (value, name)
  | None -> Error (Printf.sprintf "the action form has no name for %s" value)

let to_stop = "종료"
let then_names = [ next, "다음 이야기로 이어서 시작"; stop, to_stop ]
let left_out name = Printf.sprintf "고르지 않으면 '%s'입니다." name

let story_asked =
  "이어서 시작하면 끝난 이야기와 점수를 보여 주고 다음 이야기를 청합니다. 답은 next 출력에 이은 케이블이나 모델이 합니다."

let once_ended about = chosen ~about "캠페인이 끝나면" then_names

(* A ruleset names its abilities, and a campaign is played by the one its log
   names, so no schema lists them: the host keeps these schemas from the
   worker's start, and the table checks what it is sent. *)
let score = every [ "ability", text; "score", `Assoc [ "type", `String "integer" ] ]

let abilities =
  titled "능력치" ~about:"규칙에 있는 능력마다 ID와 점수를 한 번씩 입력하세요. 비워 두면 주사위로 정합니다."
    [ "type", `String "array"; "items", score ]

let seat = titled "자리 ID" text_fields
let name = titled "이름" text_fields

let party_member =
  closed ~more:[ "title", `String "참가자" ] ~required:[ "seat"; "name"; "operator" ]
    [ "seat", seat; "name", name; "operator", titled "운영자 자리" yes_or_no; "abilities", abilities ]

(* One alternative of the action: a closed object whose kind is fixed. *)
let kind called title description ?(required = []) members =
  closed ~more:[ "title", `String title; "description", `String description ] ~required:("kind" :: required)
    (("kind", `Assoc [ "type", `String "string"; "const", `String called ]) :: members)

let open_action (package : Package.t) =
  let* themes = Masc_result_list.map (named theme_names) package.themes in
  let* _, default_theme = named theme_names package.default_theme in
  let* rulesets =
    Masc_result_list.map (fun (one : Trpg_table.Ruleset.t) -> named ruleset_names one.called) package.rulesets.all in
  let* _, default_ruleset = named ruleset_names package.rulesets.default.called in
  Ok (kind "open" "캠페인 시작"
        "진행 중인 캠페인이 없을 때 캠페인을 열고 첫 장면을 요청합니다."
        ~required:[ "premise"; "goal"; "language"; "party" ]
        [ "premise", titled "이야기의 배경" ~about:"캠페인의 배경을 한 문단으로 적으세요." text_fields;
          "goal", titled "목표" ~about:"참가자들이 무엇을 해내야 하는지 한 줄로 적으세요." text_fields;
          "then", once_ended (story_asked ^ " " ^ left_out to_stop);
          "language", titled "진행 언어" ~about:"한국어로 진행하려면 ko를 입력하세요." text_fields;
          "theme", chosen "화면 테마" ~about:(left_out default_theme) themes;
          "ruleset", chosen "규칙" ~about:(left_out default_ruleset) rulesets;
          "pictures", titled "장면 그림" yes_or_no
            ~about:"운영자가 정한 그림 모델로 장면마다 그림을 그립니다. 고르지 않으면 그리지 않습니다.";
          "party", titled "참가자 목록" [ "type", `String "array"; "minItems", `Int 1; "items", party_member ]
            ~about:(Printf.sprintf
                "자리, 이름, 운영자 여부를 담은 배열을 입력하세요. 운영자 자리를 뺀 순서대로 seat_1, seat_2 출력으로 할 일을 묻고, \
                 %d명까지 앉습니다. 운영자 자리는 하나까지이고 질문 카드로 묻습니다." Trpg_table.State.most_seats) ])

(* What a cable into in.act:resolve sends: the action by its id, and pointers,
   never words. *)
let cabled =
  let reference = every [ "kind", text; "id", text; "revision_digest", text ] in
  every ~more:[ "title", `String "연결 이벤트로 라운드 마감";
                "description", `String "Patchbay에서 전달받은 이벤트로 라운드를 마감합니다." ]
    [ "action_id", `Assoc [ "type", `String "string"; "const", `String "resolve" ];
      "refs", titled "참조 목록" [ "type", `String "array"; "items", reference ];
      "subject_key", titled "대상 키" text_fields; "source_event_id", titled "원본 이벤트 ID" text_fields;
      "patch_id", titled "패치 ID" text_fields; "cable_id", titled "연결 ID" text_fields ]

let action package : (Yojson.Safe.t, string) result =
  let* opened = open_action package in
  Ok (`Assoc [ "type", `String "object"; "oneOf", `List [
      opened;
      kind "resolve" "라운드 마감"
        "모두 답하면 라운드는 저절로 끝납니다. 답을 더 기다리지 않을 때 지금까지의 선택으로 끝내고 다음 장면을 요청합니다."
        [ "round", titled "라운드 번호" (number ~minimum:0 ())
            ~about:"마감할 라운드입니다. 이미 다음 라운드로 넘어갔다면 요청이 거절됩니다." ];
      kind "sit" "참가자 등록" "운영자 자리 없이 열린 테이블에 운영자가 앉습니다."
        ~required:[ "seat"; "name" ] [ "seat", seat; "name", name; "abilities", abilities ];
      kind "then" "종료 후 진행 설정"
        "캠페인이 끝나면 이어서 진행할지 정합니다. 끝난 뒤에도 바꿀 수 있고, 다음 이야기를 열지 못했을 때 다시 고르면 또 청합니다."
        ~required:[ "then" ] [ "then", once_ended story_asked ];
      kind "end" "캠페인 종료"
        "테이블이 답을 기다리는 질문이 없을 때 현재 캠페인을 끝냅니다. 설정한 다음 단계가 시작될 수 있습니다." [];
      kind "export" "플레이 기록 가져오기" "캠페인 하나의 진행 기록 전체를 요청합니다."
        [ "campaign", titled "캠페인 번호" (number ~minimum:1 ()) ~about:"비워 두면 마지막에 연 캠페인입니다." ];
      cabled ] ])

let result = every [ "request_id", text; "result", `Assoc [ "type", `String "object" ] ]

let tool name ~description ?output_schema ~annotations input_schema : S.tool =
  { name; description = Some description; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = Some annotations }

let port ~read_only name description ?output_schema input_schema =
  tool name ~description ?output_schema input_schema
    ~annotations:{ S.title = None; read_only_hint = Some read_only; destructive_hint = Some false;
                   idempotent_hint = Some true; open_world_hint = Some false }

let all package =
  let* action = action package in
  Ok [
  port ~read_only:false observe "Publish the table: its scenes, its characters and every declaration."
    ~output_schema:Addon_worker.output_schema observing;
  port ~read_only:false act
    "open: open a campaign and ask for the first scene; resolve: close the round without waiting any longer; sit: the \
     operator takes a seat; then: what follows the campaign; end: end it; export: return the whole log."
    (every [ "context", context; "request_id", text; "action", action ]);
  port ~read_only:true host_requests "The host requests this package waits for." (closed []);
  port ~read_only:false host_result "Consume one delivered host request result." result;
]
