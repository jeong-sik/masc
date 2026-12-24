module Laws = Trpg_campaigns_laws
module State = Trpg_state

type seat = {
  seat : string;
  name : string;
  operator : bool;
  hp : int;
  down : bool;
  declared : int;
  rolled : int;
  succeeded : int;
}

type finished = { ending : Trpg_ending.t; at : float; score : int; opens_next : bool; goal : int; danger : int }

type t = {
  number : int;
  opened : Trpg_event.opened;
  follows : Trpg_ending.next;
  design : Trpg_scene_laws.proposal option;
  seats : seat list;
  rounds : int;
  refused : int;
  finished : finished option;
}

let shown = 5

let rolls declarations = List.filter_map (fun (declared : State.declaration) -> match declared.act with
    | State.Rolled { choice = _; roll = _; outcome } -> Some outcome.success
    | State.Held_back -> None) declarations

let finished (table : State.t) =
  Option.map (fun ending ->
      let standing = List.map (fun member -> not (State.down member)) table.party in
      { ending; at = table.at; opens_next = Laws.opens_next table.follows ending;
        score = Laws.score table.opened.ruleset.points { Laws.rolls = rolls table.declarations; standing; result = ending };
        goal = table.goal_track; danger = table.danger_track }) table.ended

let of_table number (table : State.t) =
  let seat (member : State.character) =
    let declared = List.filter (fun (one : State.declaration) -> String.equal one.seat member.seat) table.declarations in
    let rolls = rolls declared in
    { seat = member.seat; name = member.name; operator = member.operator; hp = member.hp; down = State.down member;
      declared = List.length declared; rolled = List.length rolls; succeeded = Laws.count rolls } in
  { number; opened = table.opened; follows = table.follows; design = table.design; seats = List.map seat table.party;
    rounds = table.rounds_closed; refused = table.narrations_refused; finished = finished table }

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value

let tracks_to_json (ruleset : Trpg_ruleset.t) ~goal ~danger : Yojson.Safe.t =
  let track value length : Yojson.Safe.t = `Assoc [ "value", number value; "length", number length ] in
  `Assoc [ "goal", track goal ruleset.numbers.goal_track; "danger", track danger ruleset.numbers.danger_track ]

let to_json ?seconds tally : Yojson.Safe.t =
  let opened = tally.opened in
  let seat one : Yojson.Safe.t =
    `Assoc [ "seat", text one.seat; "name", text one.name; "operator", `Bool one.operator; "hp", number one.hp;
             "down", `Bool one.down; "declared", number one.declared; "rolled", number one.rolled;
             "succeeded", number one.succeeded ] in
  let result finished : Yojson.Safe.t =
    `Assoc (Trpg_ending.to_fields finished.ending @ [
        "ended_at", `Float finished.at;
        "seconds", `Float (Option.value seconds ~default:(finished.at -. opened.at));
        "score", number finished.score; "opens_next", `Bool finished.opens_next;
        "tracks", tracks_to_json opened.ruleset ~goal:finished.goal ~danger:finished.danger ]) in
  let title = opened.ruleset.title in
  `Assoc [
    "number", number tally.number; "campaign", text opened.campaign_id; "premise", text opened.premise;
    "goal", text opened.goal; "then", text (Trpg_ending.next_name tally.follows); "language", text opened.language;
    "theme", text opened.theme; "ruleset", text opened.ruleset.called;
    "ruleset_title", `Assoc [ "en", text title.en; "ko", text title.ko ];
    "design", (match tally.design with Some design -> text (Trpg_event.proposal_text design) | None -> `Null);
    "seats", `List (List.map seat tally.seats); "rounds", number tally.rounds;
    "refused_narrations", number tally.refused; "opened_at", `Float opened.at;
    "result", (match tally.finished with Some finished -> result finished | None -> `Null);
  ]
