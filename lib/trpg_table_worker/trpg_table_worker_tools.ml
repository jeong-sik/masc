module S = Mcp_protocol.Mcp_types
module Context = Lane_addon_call_context
module Package = Trpg_table.Package
module Ending = Trpg_table.Ending
module Next = Trpg_campaigns_laws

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

let score = every [ "ability", ability; "score", `Assoc [ "type", `String "integer" ] ]

let abilities : Yojson.Safe.t =
  `Assoc [ "type", `String "array"; "items", score;
           "description", `String "A score for each ability of the table's ruleset, each once" ]

let party_member =
  every ~more:[ "title", `String "Party member" ]
    [ "seat", text; "name", text; "operator", `Assoc [ "type", `String "boolean" ]; "abilities", abilities ]

(* One alternative of the action: a closed object whose kind is fixed. *)
let kind name description ?(required = []) members =
  closed ~more:[ "title", `String (String.capitalize_ascii name); "description", `String description ]
    ~required:("kind" :: required)
    (("kind", `Assoc [ "type", `String "string"; "const", `String name ]) :: members)

(* What a cable into in.act:resolve sends: the action by its id, and pointers,
   never words. *)
let cabled =
  let reference = every [ "kind", text; "id", text; "revision_digest", text ] in
  every ~more:[ "title", `String "Cabled close";
                "description", `String "What a cable into in.act:resolve sends: the action by its id, and pointers, \
                                        never words" ]
    [ "action_id", `Assoc [ "type", `String "string"; "const", `String "resolve" ];
      "refs", `Assoc [ "type", `String "array"; "items", reference ];
      "subject_key", text; "source_event_id", text; "patch_id", text; "cable_id", text ]

let action package : Yojson.Safe.t =
  `Assoc [ "type", `String "object"; "oneOf", `List [
      kind "open" "Open the next campaign and ask for its first scene, once none is being played: directly with a \
                   premise and a goal, or from a scenario designer's proposal by its id, which holds them and the \
                   ruleset. A party that names no character leaves the seats to whoever declares first. One \
                   operator's seat at most"
        ~required:[ "language"; "party" ]
        (opening package @ [ "party", `Assoc [ "type", `String "array"; "items", party_member ] ]);
      kind "declare" "One seat takes one of the scene's options this round; the table rolls the dice"
        ~required:[ "seat"; "option"; "intent" ] [ "seat", text; "option", option_; "intent", intent ];
      kind "resolve" "Close the round and ask for the next scene. A round named is the round closed"
        [ "round", integer ~minimum:0 "The round the caller means to close: refused once the table has moved on" ];
      kind "sit" "The operator takes a seat at a table opened without one"
        ~required:[ "seat"; "name"; "abilities" ] [ "seat", text; "name", text; "abilities", abilities ];
      kind "then" "Change what follows the campaign being played once it ends" ~required:[ "then" ]
        [ "then", one_of [ next; design_next; stop ]
            (Printf.sprintf "%s opens the next campaign once this one ends, %s opens it from a scenario designer's \
                             proposal, %s stops" next design_next stop) ];
      kind "end" "End the campaign being played, once no question of the table is open" [];
      kind "export" "Return the whole log of a campaign: the one opened last unless campaign names another"
        [ "campaign", integer ~minimum:1 "The number of the campaign whose log is returned" ];
      cabled ] ]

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

let all package = [
  port ~read_only:false observe "Publish the table: its scenes, its characters and every declaration."
    ~output_schema:Addon_worker.output_schema observing;
  port ~read_only:false act
    "open: open a campaign and ask for the first scene; declare: one seat takes one of the scene's options, the table \
     rolls the dice; resolve: close the round; sit: the operator takes a seat; export: return the whole log."
    (every [ "context", context; "request_id", text; "action", action package ]);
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
