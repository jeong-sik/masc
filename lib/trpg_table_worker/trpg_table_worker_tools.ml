module S = Mcp_protocol.Mcp_types
module Context = Lane_addon_call_context
module Package = Trpg_table.Package
module Ending = Trpg_table.Ending
module Next = Trpg_campaigns_laws

let ( let* ) = Result.bind

let observe = "lane_observe"
let act = "lane_act"
let host_requests = "lane_host_requests"
let host_result = "lane_host_result"
let table = "trpg_table"
let turn = "trpg_turn"
let resolve = "trpg_resolve"
let open_campaign = "trpg_open"
let design = "trpg_design"
let design_note = "trpg_design_note"

let effects = Context.effects_to_json
    ((table, Context.Reads_only)
     :: List.map (fun name -> name, Context.May_change) [ turn; resolve; open_campaign; design; design_note ])

(* -- Schemas. -- *)

let string text : Yojson.Safe.t = `String text
let names texts : Yojson.Safe.t = `List (List.map string texts)
let text_fields : (string * Yojson.Safe.t) list = [ "type", `String "string"; "minLength", `Int 1 ]
let text : Yojson.Safe.t = `Assoc text_fields
let said description : Yojson.Safe.t = `Assoc (text_fields @ [ "description", `String description ])

let closed ?(more = []) ?(required = []) properties : Yojson.Safe.t =
  `Assoc (("type", `String "object") :: more
          @ [ "additionalProperties", `Bool false; "required", names required; "properties", `Assoc properties ])

let every ?more properties = closed ?more ~required:(List.map fst properties) properties
let integer ?minimum description : Yojson.Safe.t =
  `Assoc (("type", `String "integer") :: Option.fold ~none:[] ~some:(fun least -> [ "minimum", `Int least ]) minimum
          @ [ "description", `String description ])

let one_of values description : Yojson.Safe.t =
  `Assoc [ "type", `String "string"; "enum", names values; "description", `String description ]

(* A ruleset names its abilities, and a campaign is played by the one its log
   names, so no schema lists them: the host keeps these schemas from the
   worker's start, and the table checks what it is sent. *)
let ability = said (Printf.sprintf "The id of one ability of the table's ruleset, as %s names them" table)
let option_ = integer ~minimum:1 (Printf.sprintf "The number of one of the scene's options, from 1, as %s lists them" table)
let intent = said "How the character goes about that option, in your own words"
let premise = said "The campaign in a paragraph"
let goal = said "What the party sets out to achieve, in one line"
let language = said "The language every scene is written in, such as ko"
let round = integer ~minimum:1 (Printf.sprintf "The round you just read from %s" table)

let next, design_next, stop = Ending.next_name Next.Next, Ending.next_name Next.Design, Ending.next_name Next.Stop

let follows = one_of [ next; design_next; stop ]
    (Printf.sprintf "What follows the campaign once it ends: %s opens the next one, %s opens the next one from a \
                     scenario designer's proposal, %s stops. %s when left out" next design_next stop stop)

let theme (package : Package.t) =
  one_of package.themes (Printf.sprintf "The look the screen takes. %s when left out" package.default_theme)

let pictures : Yojson.Safe.t =
  `Assoc [ "type", `String "boolean";
           "description", `String "true draws a picture of each scene and of the epilogue beside its text, with the \
                                   model the operator set for pictures. false when left out" ]

let rulesets (package : Package.t) = one_of (List.map (fun (one : Trpg_table.Ruleset.t) -> one.called) package.rulesets.all)

let ruleset (package : Package.t) =
  rulesets package (Printf.sprintf "The rules the campaign is played by. %s when left out" package.rulesets.default.called)

(* The schema names no pattern: the host reads an action's schema only in the
   keywords that it can check, and refuses the worker otherwise. The table
   says what is wrong with an id. *)
let proposal : Yojson.Safe.t =
  `Assoc [ "type", `String "string";
           "description", `String (Printf.sprintf "A proposal's id as %s lists it under design, such as 4-2" table) ]

let opening package = [
  "premise", premise; "goal", goal; "design", proposal; "then", follows; "language", language; "theme", theme package;
  "ruleset", ruleset package; "pictures", pictures ]

(* A proposal always names the ruleset that it narrows: left out, the next
   campaign would change rules that nobody chose. *)
let narrowed package = rulesets package
    "The ruleset the difficulty narrows. The ended campaign's, unless the proposal changes the rules"

let difficulty =
  let whole : Yojson.Safe.t = `Assoc [ "type", `String "integer" ] in
  let steps : Yojson.Safe.t = `Assoc [ "type", `String "integer"; "minimum", `Int 1 ] in
  let span = every [ "low", whole; "high", whole ] in
  every ~more:[ "description", `String (Printf.sprintf
      "How long each track is, and the ranges of a check's difficulty, of an option's gain and danger, and of a \
       failure's hit point change: each within the ruleset's, as %s lists them under design.rulesets" table) ]
    [ "tracks", every [ "goal", steps; "danger", steps; "idle", steps ]; "dc", span;
      "option", every [ "gain", span; "danger", span ]; "scene_hp", span ]

(* -- What the host calls. -- *)

let context = every [ "instance_id", text; "incarnation", text ]
let nothing : Yojson.Safe.t = `Assoc [ "type", `String "array"; "maxItems", `Int 0; "items", closed [] ]
let observing = every [ "context", context; "binding", every [ "sources", nothing ]; "sources", nothing ]

(* A person fills the action in a form that the host draws from this schema, so
   its titles and descriptions are the words of that form. A Keeper that sends
   an action through the host reads the same words. *)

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

let to_design, to_stop = "새 시나리오로 시작", "종료"
let then_names = [ next, "다음 캠페인 시작"; design_next, to_design; stop, to_stop ]
let by_design = Printf.sprintf "'%s'은 디자이너가 낸 시나리오 제안으로 다음 캠페인을 엽니다." to_design
let left_out name = Printf.sprintf "고르지 않으면 '%s'입니다." name
let once_ended about = chosen ~about "캠페인이 끝나면" then_names

let score = every [ "ability", ability; "score", `Assoc [ "type", `String "integer" ] ]

let abilities =
  titled "능력치" ~about:"규칙에 있는 능력마다 ID와 점수를 한 번씩 입력하세요."
    [ "type", `String "array"; "items", score ]

let seat = titled "자리 ID" text_fields
let name = titled "이름" text_fields

let party_member =
  every ~more:[ "title", `String "참가자" ]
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
        "진행 중인 캠페인이 없을 때 다음 캠페인을 열고 첫 장면을 요청합니다. 이야기의 배경과 목표를 직접 적거나, 그 둘과 \
         규칙이 담긴 시나리오 제안을 고르세요."
        ~required:[ "language"; "party" ]
        [ "premise", titled "이야기의 배경" ~about:"캠페인의 배경을 한 문단으로 적으세요." text_fields;
          "goal", titled "목표" ~about:"참가자들이 무엇을 해내야 하는지 한 줄로 적으세요." text_fields;
          "design", titled "시나리오 제안 ID" ~about:"제안 목록에서 고른 ID를 입력하세요. 예를 들어 4-2입니다."
            [ "type", `String "string" ];
          "then", once_ended (by_design ^ " " ^ left_out to_stop);
          "language", titled "진행 언어" ~about:"한국어로 진행하려면 ko를 입력하세요." text_fields;
          "theme", chosen "화면 테마" ~about:(left_out default_theme) themes;
          "ruleset", chosen "규칙" ~about:(left_out default_ruleset) rulesets;
          "pictures", titled "장면 그림" yes_or_no
            ~about:"운영자가 정한 그림 모델로 장면마다 그림을 그립니다. 고르지 않으면 그리지 않습니다.";
          "party", titled "참가자 목록" [ "type", `String "array"; "items", party_member ]
            ~about:"자리, 이름, 운영자 여부와 능력치를 담은 배열을 입력하세요. 운영자 자리는 하나까지입니다. []를 입력하면 먼저 \
                    행동을 고른 사람이 자리를 얻습니다." ])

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
      kind "declare" "행동 선택" "참가자 한 명이 이번 라운드에 할 행동을 고릅니다. 주사위는 테이블이 굴립니다."
        ~required:[ "seat"; "option"; "intent" ]
        [ "seat", seat;
          "option", titled "선택지 번호" (number ~minimum:1 ())
            ~about:"장면의 선택지 목록에서 몇 번째인지 적으세요. 첫 번째 선택지는 1입니다.";
          "intent", titled "행동 의도" ~about:"이 행동을 어떻게 할지 적으세요." text_fields ];
      kind "resolve" "라운드 마감" "현재 라운드의 선택을 확정하고 다음 장면을 요청합니다."
        [ "round", titled "라운드 번호" (number ~minimum:0 ())
            ~about:"마감할 라운드입니다. 이미 다음 라운드로 넘어갔다면 요청이 거절됩니다." ];
      kind "sit" "참가자 등록" "운영자 자리 없이 열린 테이블에 운영자가 앉습니다."
        ~required:[ "seat"; "name"; "abilities" ] [ "seat", seat; "name", name; "abilities", abilities ];
      kind "then" "종료 후 진행 설정" "지금 캠페인이 끝나면 이어서 진행할지 정합니다." ~required:[ "then" ]
        [ "then", once_ended by_design ];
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

let exported ~read_only name description input_schema =
  tool name ~description input_schema
    ~annotations:{ S.title = None; read_only_hint = Some read_only; destructive_hint = None; idempotent_hint = None;
                   open_world_hint = None }

let all package =
  let* action = action package in
  Ok [
  port ~read_only:false observe "Publish the table: its scenes, its characters and every declaration."
    ~output_schema:Addon_worker.output_schema observing;
  port ~read_only:false act
    "open: open a campaign and ask for the first scene; declare: one seat takes one of the scene's options, the table \
     rolls the dice; resolve: close the round; sit: the operator takes a seat; export: return the whole log."
    (every [ "context", context; "request_id", text; "action", action ]);
  port ~read_only:true host_requests "The host requests this package waits for." (closed []);
  port ~read_only:false host_result "Consume one delivered host request result." result;
  port ~read_only:false Context.tool_name "One of the table's tools, called by a Keeper." Context.input_schema;
  port ~read_only:true Context.effects_tool "What each exported tool leaves in the worker's last observation."
    Context.effects_input_schema;
  exported ~read_only:true table
    (Printf.sprintf "Read the TRPG table as your character sees it: the scene being played, your character, the party \
                     and what each declared this round. `your_turn` says whether the table waits for your %s." turn)
    (closed []);
  exported ~read_only:false turn
    "Take one of the scene's options for your character this round, and say how. The table rolls the option's ability \
     against its difficulty and the reply carries the dice: do not describe an outcome the reply does not show. What a \
     success gains and a failure costs is the option's, and the table counts it once the round closes. Once a round. \
     At a table that takes seats as they declare, your first call seats you."
    (every [ "round", round; "option", option_; "intent", intent ]);
  exported ~read_only:false resolve
    "Close the round and ask for the next scene. The game master calls it once every character that will act has \
     declared. If the operator has a seat, the scene waits for their turn."
    (every [ "round", round ]);
  exported ~read_only:false open_campaign
    "Open the next campaign and ask for its first scene. One campaign is played at a time: a call while one is being \
     played is refused. Seats are taken by declaring; the operator takes a seat from the Add-ons screen. Open it one \
     of two ways. Directly: give `premise` and `goal`, what the party sets out to achieve, and `ruleset`, the rules, \
     if not the default. From a scenario designer's proposal: give `design`, its id, and none of those three, which \
     come from the proposal. Either way `then` is what follows once the campaign ends and `theme` the look of the \
     screen."
    (closed ~required:[ "language" ] (opening package));
  exported ~read_only:false design
    (Printf.sprintf "Propose the premise, goal and difficulty of the campaign that opens next. The difficulty narrows \
                     a ruleset of the package: each track no longer and each range no wider than the ruleset's, as %s \
                     lists them under design.rulesets. Read the campaigns %s lists and the notes on your last proposal \
                     first. The reply is the proposal's id; the game master opens the campaign from it or notes what \
                     is at odds with it." table table)
    (every [ "premise", premise; "goal", goal; "ruleset", narrowed package; "difficulty", difficulty;
             "reason", said "Why this difficulty, in one line" ]);
  exported ~read_only:false design_note
    (Printf.sprintf "Note what a proposal for the campaign that opens next is at odds with: the ended campaign's \
                     tally, or its own premise and goal. Note only what you can point at; a proposal with nothing to \
                     point at is one to open with %s." open_campaign)
    (every [ "proposal", proposal; "note", said "What the proposal is at odds with" ]);
]
