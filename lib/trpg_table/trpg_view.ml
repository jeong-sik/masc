module State = Trpg_state
module Event = Trpg_event
module Turns = Trpg_turn_laws
module Design = Trpg_design
module Ruleset = Trpg_ruleset
module Flow = Trpg_flow

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let flag value : Yojson.Safe.t = `Bool value
let list one values : Yojson.Safe.t = `List (List.map one values)
let maybe one value : Yojson.Safe.t = Option.fold ~none:`Null ~some:one value

let last count values = List.filteri (fun at _ -> at < count) (List.rev values)

let choice_to_json at (choice : Event.choice) : Yojson.Safe.t =
  `Assoc [ "option", number at; "text", text choice.text; "ability", text choice.ability; "dc", number choice.difficulty;
           "gain", number choice.gain; "hp_delta", number choice.hp_delta; "danger", number choice.danger;
           "item", maybe text choice.item ]

let check_to_json (roll : Event.roll) (outcome : Ruleset.outcome) : Yojson.Safe.t =
  `Assoc [ "dice", list number roll.dice; "modifier", number roll.modifier; "total", number outcome.total;
           "dc", number roll.against; "success", flag outcome.success ]

let member (table : State.t) (one : State.character) : Yojson.Safe.t =
  `Assoc [ "seat", text one.seat; "name", text one.name; "operator", flag one.operator; "hp", number one.hp;
           "max_hp", number one.scores.most_hp; "down", flag (State.down one); "items", list text one.items;
           "abilities", `Assoc (List.map (fun (id, score) -> id, number score) one.scores.named);
           "declared", flag (Turns.has_declared String.equal table.turns one.seat) ]

let ruleset (table : State.t) : Yojson.Safe.t =
  let rules = table.opened.ruleset in
  let said = Ruleset.in_language table.opened.language in
  `Assoc [ "name", text rules.called; "title", text (said rules.title); "about", text (said rules.about);
           "abilities", list (fun (ability : Ruleset.ability) ->
               `Assoc [ "id", text ability.id; "name", text (said ability.name) ]) rules.abilities;
           "dice", `Assoc [ "count", number rules.numbers.dice_count; "sides", number rules.numbers.dice_sides ] ]

let scene (one : Event.scene) : Yojson.Safe.t =
  `Assoc [ "round", number one.round; "narration", text one.narration; "situation", text one.situation;
           "options", `List (List.mapi (fun at choice -> choice_to_json (at + 1) choice) one.choices) ]

let declaration (one : State.declaration) =
  let choice, check = match one.act with
    | State.Rolled { choice; roll; outcome } -> number choice, check_to_json roll outcome
    | State.Held_back -> `Null, `Null in
  [ "seat", text one.seat; "intent", text one.intent; "option", choice; "check", check ]

let declaration_to_json (one : State.declaration) : Yojson.Safe.t =
  `Assoc (("round", number one.in_round) :: declaration one)

let result (one : State.result) : Yojson.Safe.t =
  `Assoc [ "round", number one.of_round; "goal", number one.goal; "danger", number one.danger;
           "lost", list (fun (seat, hp) -> `Assoc [ "seat", text seat; "hp", number hp ]) one.lost;
           "found", list (fun (seat, item) -> `Assoc [ "seat", text seat; "item", text item ]) one.found ]

let table (table : State.t option) caller : Yojson.Safe.t = match table with
  | None ->
    `Assoc [ "campaign", `Null; "seat", text caller; "at_the_table", flag false; "seats_open", flag false;
             "your_turn", flag false ]
  | Some table ->
    let opened = table.opened and turns = table.turns in
    let mine = State.member table caller in
    let your_turn = match Turns.turn_of String.equal turns caller with
      | Turns.Takes _ -> true
      | Turns.Refuses _ -> false in
    `Assoc [
      "campaign", text opened.campaign_id; "premise", text opened.premise; "goal", text opened.goal;
      "then", text (Trpg_ending.next_name table.follows); "language", text opened.language; "theme", text opened.theme;
      "ruleset", ruleset table; "round", number turns.round;
      "ended", maybe (fun ending -> `Assoc (Trpg_ending.to_fields ending)) table.ended;
      "seat", text caller; "at_the_table", flag (Option.is_some mine); "seats_open", flag (not turns.whole);
      "your_turn", flag your_turn; "you", maybe (member table) mine; "scene", maybe scene (State.scene table);
      "tracks", Trpg_tally.tracks_to_json opened.ruleset ~goal:table.goal_track ~danger:table.danger_track;
      "last_result", maybe result (List.nth_opt (last 1 table.results) 0);
      "decided", maybe (fun how -> text (Trpg_ending.name (Trpg_ending.of_decision how))) turns.decided;
      "party", list (member table) table.party;
      "declarations", list (fun one -> `Assoc (declaration one)) (State.declared_in table turns.round);
      "waiting_for", list text (Turns.waiting String.equal turns); "round_closed", flag turns.closed;
      "narration_pending", flag (Option.is_some (State.pending table));
      "stalled", flag (Option.is_some (State.decision table));
      "operator_question_open", flag (Option.is_some (State.question table)) ]

(* -- The next campaign. -- *)

let proposal_to_json (one : Design.proposed) : Yojson.Safe.t =
  `Assoc [ "proposal", text (Event.proposal_text one.proposal); "by", text one.by; "premise", text one.premise;
           "goal", text one.goal; "ruleset", text one.ruleset; "difficulty", Ruleset.difficulty_to_json one.difficulty;
           "reason", text one.reason ]

let note (one : Design.noted) : Yojson.Safe.t =
  `Assoc [ "proposal", text (Event.proposal_text one.on); "by", text one.by; "note", text one.note ]

let waits_for_a_design shown (designs : Design.t) =
  let opening = Trpg_campaigns.opens shown.Flow.current in
  let noted = List.nth_opt (last 1 (Design.notes_for designs opening)) 0 in
  Trpg_scene_laws.waits_for_a_design (Flow.designs_next shown) designs.named opening
    (Option.map (fun (noted : Design.noted) -> noted.on) noted)

let next (package : Trpg_package.t) (shown : Flow.shown) : Yojson.Safe.t =
  let opening = Trpg_campaigns.opens shown.current in
  let widest (rules : Ruleset.t) : Yojson.Safe.t =
    `Assoc [ "name", text rules.called; "difficulty", Ruleset.difficulty_to_json (Ruleset.widest rules) ] in
  let waiting, unreadable, proposals, notes = match shown.designs with
    | Ok designs ->
      waits_for_a_design shown designs, `Null, last Trpg_tally.shown (Design.proposals_for designs opening),
      last Trpg_tally.shown (Design.notes_for designs opening)
    | Error why -> Flow.designs_next shown, text why, [], [] in
  `Assoc [ "next", number opening; "designs_next", flag (Flow.designs_next shown);
           "rulesets", list widest package.rulesets.all; "waiting", flag waiting; "unreadable", unreadable;
           "proposals", list proposal_to_json proposals; "notes", list note notes ]

let whole package (shown : Flow.shown) ~tallies caller : Yojson.Safe.t =
  let fields = match table shown.current.table caller with
    | `Assoc fields -> fields
    | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) as other -> [ "table", other ] in
  `Assoc (fields @ [ "campaigns", `List tallies; "opens_next", flag (Flow.opens_next shown);
                     "design", next package shown ])
