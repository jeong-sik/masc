type choice = {
  text : string;
  ability : string;
  difficulty : int;
  gain : int;
  hp_delta : int;
  danger : int;
  item : string option;
}

type roll = { dice : int list; modifier : int; against : int }
type taken = Chose of { choice : int; roll : roll } | Held_back

type character = {
  seat : string;
  name : string;
  operator : bool;
  abilities : (string * int) list;
  hp : int;
  items : string list;
}

type opened = {
  campaign_id : string;
  premise : string;
  goal : string;
  follows : Trpg_ending.next;
  language : string;
  seed : int;
  ruleset : Trpg_ruleset.t;
  theme : string;
  party : character list;
  at : float;
}

type told = { of_round : int; narration : string; epilogue : string; at : float }
type scene = { round : int; narration : string; situation : string; choices : choice list; at : float }

type joined = { from_round : int; seat : string; name : string; operator : bool; abilities : (string * int) list;
                at : float }

type declared = { in_round : int; seat : string; intent : string; taken : taken; at : float }
type responder = (string * Yojson.Safe.t) list
type picture = { request_id : string; of_round : int }

type t =
  | Campaign_opened of opened
  | Design_applied of Trpg_scene_laws.proposal
  | Pictures_chosen
  | Narration_requested of { request_id : string; round : int; at : float }
  | Scene_narrated of scene
  | Epilogue of told
  | Narration_refused of { request_id : string; round : int; reason : string; at : float }
  | Decision_asked of { ask_id : string; request_id : string; at : float }
  | Decision_answered of { ask_id : string; retry : bool; responder : responder; at : float }
  | Decision_written of { ask_id : string; words : string; responder : responder; at : float }
  | Declared of declared
  | Operator_asked of { ask_id : string; round : int; at : float }
  | Operator_answered of { ask_id : string; skipped : bool; responder : responder; at : float }
  | Round_closed of { round : int; at : float }
  | Seat_joined of joined
  | Follows_set of { follows : Trpg_ending.next; at : float }
  | Ended of { ending : Trpg_ending.t; at : float }
  | Picture_requested of { picture : picture; at : float }
  | Picture_drawn of { picture : picture; shapes : Trpg_picture.shape list; at : float }
  | Picture_refused of { picture : picture; reason : string; at : float }

let name = function
  | Campaign_opened _ -> "campaign_opened"
  | Design_applied _ -> "design_applied"
  | Pictures_chosen -> "pictures_chosen"
  | Narration_requested _ -> "narration_requested"
  | Scene_narrated _ -> "scene_narrated"
  | Epilogue _ -> "epilogue"
  | Narration_refused _ -> "narration_refused"
  | Decision_asked _ -> "decision_asked"
  | Decision_answered _ -> "decision_answered"
  | Decision_written _ -> "decision_written"
  | Declared _ -> "declared"
  | Operator_asked _ -> "operator_asked"
  | Operator_answered _ -> "operator_answered"
  | Round_closed _ -> "round_closed"
  | Seat_joined _ -> "seat_joined"
  | Follows_set _ -> "then_set"
  | Ended _ -> "ended"
  | Picture_requested _ -> "picture_requested"
  | Picture_drawn _ -> "picture_drawn"
  | Picture_refused _ -> "picture_refused"

let proposal_text (proposal : Trpg_scene_laws.proposal) =
  Printf.sprintf "%d-%d" proposal.for_campaign proposal.place

(* The keys and their order are the log's: the Python worker wrote the same. *)

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let truth value : Yojson.Safe.t = `Bool value
let texts values : Yojson.Safe.t = `List (List.map text values)
let at time = "at", (`Float time : Yojson.Safe.t)
let answered_at time = "answered_at", (`Float time : Yojson.Safe.t)
let abilities scores : Yojson.Safe.t = `Assoc (List.map (fun (id, score) -> id, number score) scores)

let choice_to_json { text = said; ability; difficulty; gain; hp_delta; danger; item } : Yojson.Safe.t =
  `Assoc [ "text", text said; "ability", text ability; "dc", number difficulty; "gain", number gain;
           "hp_delta", number hp_delta; "danger", number danger;
           "item", (match item with Some item -> text item | None -> `Null) ]

let taken_to_json : taken -> Yojson.Safe.t = function
  | Chose { choice; roll } ->
    `Assoc [ "kind", text "chose"; "option", number choice;
             "roll", `Assoc [ "dice", `List (List.map number roll.dice); "modifier", number roll.modifier;
                              "dc", number roll.against ] ]
  | Held_back -> `Assoc [ "kind", text "held_back" ]

let character_to_json (member : character) : Yojson.Safe.t =
  `Assoc [ "seat", text member.seat; "name", text member.name; "operator", truth member.operator;
           "abilities", abilities member.abilities; "hp", number member.hp; "items", texts member.items ]

let picture_fields { request_id; of_round } = [ "request_id", text request_id; "round_no", number of_round ]

let fields = function
  | Campaign_opened opened ->
    [ "campaign_id", text opened.campaign_id; "premise", text opened.premise; "goal", text opened.goal;
      "then", text (Trpg_ending.next_name opened.follows); "language", text opened.language;
      "seed", number opened.seed; at opened.at;
      "ruleset", `Assoc [ "name", text opened.ruleset.called; "file", Trpg_ruleset.to_json opened.ruleset ];
      "theme", text opened.theme; "characters", `List (List.map character_to_json opened.party) ]
  | Design_applied proposal -> [ "proposal", text (proposal_text proposal) ]
  | Pictures_chosen -> []
  | Narration_requested { request_id; round; at = time } ->
    [ "request_id", text request_id; "round_no", number round; at time ]
  | Scene_narrated scene ->
    [ "round_no", number scene.round; "narration", text scene.narration; "situation", text scene.situation;
      "options", `List (List.map choice_to_json scene.choices); at scene.at ]
  | Epilogue told ->
    [ "round_no", number told.of_round; "narration", text told.narration; "epilogue", text told.epilogue; at told.at ]
  | Narration_refused { request_id; round; reason; at = time } ->
    [ "request_id", text request_id; "round_no", number round; "reason", text reason; at time ]
  | Decision_asked { ask_id; request_id; at = time } ->
    [ "ask_id", text ask_id; "request_id", text request_id; at time ]
  | Decision_answered { ask_id; retry; responder; at } ->
    [ "ask_id", text ask_id; "retry", truth retry; "responder", `Assoc responder; answered_at at ]
  | Decision_written { ask_id; words; responder; at } ->
    [ "ask_id", text ask_id; "words", text words; "responder", `Assoc responder; answered_at at ]
  | Declared declared ->
    [ "round_no", number declared.in_round; "seat", text declared.seat; "intent", text declared.intent;
      "taken", taken_to_json declared.taken; at declared.at ]
  | Operator_asked { ask_id; round; at = time } -> [ "ask_id", text ask_id; "round_no", number round; at time ]
  | Operator_answered { ask_id; skipped; responder; at } ->
    [ "ask_id", text ask_id; "skipped", truth skipped; "responder", `Assoc responder; answered_at at ]
  | Round_closed { round; at = time } -> [ "round_no", number round; at time ]
  | Seat_joined joined ->
    [ "round_no", number joined.from_round; "seat", text joined.seat; "name", text joined.name;
      "operator", truth joined.operator; "abilities", abilities joined.abilities; at joined.at ]
  | Follows_set { follows; at = time } -> [ "then", text (Trpg_ending.next_name follows); at time ]
  | Ended { ending; at = time } -> Trpg_ending.to_fields ending @ [ at time ]
  | Picture_requested { picture; at = time } -> picture_fields picture @ [ at time ]
  | Picture_drawn { picture; shapes; at = time } ->
    picture_fields picture @ [ "picture", Trpg_picture.to_json shapes; at time ]
  | Picture_refused { picture; reason; at = time } -> picture_fields picture @ [ "reason", text reason; at time ]

let to_json event : Yojson.Safe.t = `Assoc (("kind", text (name event)) :: fields event)
