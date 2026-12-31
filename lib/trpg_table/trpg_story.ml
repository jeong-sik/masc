module State = Trpg_state
module Event = Trpg_event

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let list make values : Yojson.Safe.t = `List (List.map make values)

let scene_fields (scene : Event.scene) =
  [ "narration", text scene.narration; "situation", text scene.situation;
    "options", list Event.choice_to_json scene.choices ]

let scene scene : Yojson.Safe.t = `Assoc (scene_fields scene)

let declaration (table : State.t) (declared : State.declaration) : Yojson.Safe.t =
  let rolled = match declared.act with
    | State.Held_back -> None
    | State.Rolled { choice; roll; outcome } ->
      let offered = Option.bind (State.scene_of table declared.in_round) (fun (scene : Event.scene) ->
          List.nth_opt scene.choices (choice - 1)) in
      Some (choice, offered, roll, outcome) in
  let of_roll make = Json_encode.option make rolled in
  `Assoc [
    "seat", text declared.seat; "intent", text declared.intent;
    "option", of_roll (fun (choice, _, _, _) -> number choice);
    "choice", of_roll (fun (_, offered, _, _) -> Json_encode.option (fun (offered : Event.choice) -> text offered.text) offered);
    "dice", of_roll (fun (_, _, (roll : Event.roll), _) -> list number roll.dice);
    "modifier", of_roll (fun (_, _, (roll : Event.roll), _) -> number roll.modifier);
    "total", of_roll (fun (_, _, _, (outcome : Trpg_ruleset.outcome)) -> number outcome.total);
    "dc", of_roll (fun (_, _, (roll : Event.roll), _) -> number roll.against);
    "success", of_roll (fun (_, _, _, (outcome : Trpg_ruleset.outcome)) -> `Bool outcome.success) ]

let declarations table round = list (declaration table) (State.declared_in table round)

let result table round =
  let told (counted : State.result) : Yojson.Safe.t =
    `Assoc [
      "goal", number counted.goal; "danger", number counted.danger;
      "lost", list (fun (seat, hp) -> `Assoc [ "seat", text seat; "hp", number hp ]) counted.lost;
      "found", list (fun (seat, item) -> `Assoc [ "seat", text seat; "item", text item ]) counted.found ] in
  Json_encode.option told (State.result_of table round)

let round (table : State.t) at : Yojson.Safe.t =
  `Assoc (("round", number at)
          :: Option.fold ~none:[] ~some:scene_fields (State.scene_of table at)
          @ [ "declarations", declarations table at; "result", result table at ])

let rounds table ~last ~most =
  let count = max 0 (min most last) in
  list (round table) (List.init count (fun at -> last - count + 1 + at))

let character (member : State.character) : Yojson.Safe.t =
  `Assoc [ "seat", text member.seat; "name", text member.name; "operator", `Bool member.operator;
           "hp", number member.hp; "max_hp", number member.scores.most_hp; "down", `Bool (State.down member);
           "items", list text member.items;
           "abilities", `Assoc (List.map (fun (id, score) -> id, number score) member.scores.named) ]
