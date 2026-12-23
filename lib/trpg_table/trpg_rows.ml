module State = Trpg_state
module Event = Trpg_event
module Turns = Trpg_turn_laws
module Design = Trpg_design
module Tally = Trpg_tally
module View = Trpg_view
module Flow = Trpg_flow
module Json = Addon_records.Json

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let flag value : Yojson.Safe.t = `Bool value
let list one values : Yojson.Safe.t = `List (List.map one values)
let maybe one value : Yojson.Safe.t = Option.fold ~none:`Null ~some:one value

(* A sign, 17 digits, the point and an exponent of three digits. *)
let widest_time = -.Float.min_float

(* Lanes and subjects are texts that the log holds, so they are UTF-8. *)
let row_id lane subject =
  let named : Yojson.Safe.t = `List [ `String lane; `String subject ] in
  match Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Json.Compact ~allow_nan:false named with
  | Ok encoded -> Digestif.SHA256.(to_hex (digest_string encoded))
  | Error problem -> invalid_arg ("a row's name: " ^ Json.describe problem)

let row ~lane ~subject ~title ~at ?(kind = "value") fields : Yojson.Safe.t =
  `Assoc [ "id", text (row_id lane subject); "lane_id", text lane; "kind", text kind; "title", text title;
           "observed_at", `Float at; "subject_id", text subject; "clock", `Null; "actor", `Null;
           "fields", `Assoc fields; "evidence", `List []; "related_ids", `List [] ]

let table_row (table : State.t) =
  let opened = table.opened and turns = table.turns in
  let campaign = opened.campaign_id in
  row ~lane:"trpg/table" ~subject:campaign ~title:("Table " ^ campaign) ~at:table.at [
    "campaign", text campaign; "goal", text opened.goal; "then", text (Trpg_ending.next_name table.follows);
    "round", number turns.round; "ended", maybe (fun ending -> `Assoc (Trpg_ending.to_fields ending)) table.ended;
    "narration_pending", flag (Option.is_some (State.pending table));
    "stalled", flag (Option.is_some (State.decision table));
    "operator_question_open", flag (Option.is_some (State.question table)); "round_closed", flag turns.closed;
    "seats_open", flag (not turns.whole); "goal_track", number table.goal_track;
    "goal_length", number opened.ruleset.numbers.goal_track; "danger_track", number table.danger_track;
    "danger_length", number opened.ruleset.numbers.danger_track;
    "decided", maybe (fun how -> text (Trpg_ending.name (Trpg_ending.of_decision how))) turns.decided;
    "waiting_for", list text (Turns.waiting String.equal turns); "scenes", number (List.length table.scenes);
    "declarations", number (List.length table.declarations);
    (* The oldest picture that the host still draws, and the latest one that it refused. *)
    "picture_open", maybe (fun (asked : State.drawing Trpg_scene_laws.asked) ->
        `Assoc [ "round", number asked.of_round; "asked_at", `Float asked.by_name.asked_at ])
      (List.nth_opt table.pictures.waited_for 0);
    "picture_last_refused", maybe (fun (undrawn : State.undrawn) ->
        `Assoc [ "round", number undrawn.of_round; "reason", text undrawn.reason; "at", `Float undrawn.at ])
      table.undrawn ]

let scene_row campaign (scene : Event.scene) =
  row ~lane:"trpg/scene" ~subject:(Printf.sprintf "%s/%d" campaign scene.round)
    ~title:(Printf.sprintf "Scene %d" scene.round) ~at:scene.at [
    "campaign", text campaign; "round", number scene.round; "narration", text scene.narration;
    "situation", text scene.situation;
    "options", `List (List.mapi (fun at choice -> View.choice_to_json (at + 1) choice) scene.choices) ]

let character_row campaign at (one : State.character) =
  row ~lane:"trpg/characters" ~subject:(campaign ^ "/" ^ one.seat) ~title:one.name ~at [
    "campaign", text campaign; "seat", text one.seat; "operator", flag one.operator; "hp", number one.hp;
    "max_hp", number one.scores.most_hp; "down", flag (State.down one); "items", list text one.items;
    "abilities", `Assoc (List.map (fun (id, score) -> id, number score) one.scores.named) ]

let declaration_row campaign (one : State.declaration) =
  let choice, dice, modifier, total, against, success = match one.act with
    | State.Rolled { choice; roll; outcome } ->
      number choice, list number roll.dice, number roll.modifier, number outcome.total, number roll.against,
      flag outcome.success
    | State.Held_back -> `Null, `Null, `Null, `Null, `Null, `Null in
  row ~lane:"trpg/declarations" ~subject:(Printf.sprintf "%s/%d/%s" campaign one.in_round one.seat)
    ~title:(Printf.sprintf "%s · round %d" one.seat one.in_round) ~at:one.at ~kind:"event" [
    "round", number one.in_round; "seat", text one.seat; "intent", text one.intent; "option", choice; "dice", dice;
    "modifier", modifier; "total", total; "dc", against; "success", success; "campaign", text campaign ]

let of_table (table : State.t) =
  let campaign = table.opened.campaign_id in
  (table_row table :: List.map (scene_row campaign) table.scenes)
  @ List.map (character_row campaign table.at) table.party
  @ List.map (declaration_row campaign) table.declarations

let tallies ?seconds (shown : Flow.shown) =
  List.mapi (fun at tally -> Tally.to_json ?seconds:(if at = 0 then seconds else None) tally) shown.tallies

(* The row of a campaign that is played holds only what it opened with and
   what follows it, so it changes when a campaign opens or ends or its next
   changes, not each round. *)
let campaign_row (tally : Tally.t) (written : Yojson.Safe.t) =
  let opened = tally.opened in
  let at, fields = match tally.finished, written with
    | Some finished, `Assoc fields -> finished.at, fields
    | (Some _ | None), (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
      opened.at, [
        "number", number tally.number; "campaign", text opened.campaign_id; "premise", text opened.premise;
        "goal", text opened.goal; "ruleset", text opened.ruleset.called;
        "design", maybe (fun design -> text (Event.proposal_text design)) tally.design;
        "then", text (Trpg_ending.next_name tally.follows); "rounds", `Null; "result", `Null ] in
  row ~lane:"trpg/campaigns" ~subject:(Printf.sprintf "campaign/%d" tally.number)
    ~title:(Printf.sprintf "Campaign %d" tally.number) ~at fields

(* The latest proposal and the latest note for the campaign that opens next,
   a row each. Only the row of the notes counts them, so the game master's own
   note never wakes the game master. *)
let design_rows (shown : Flow.shown) = match shown.designs with
  | Error _ -> []
  | Ok designs ->
    let opening = Trpg_campaigns.opens shown.current in
    let proposals = Design.proposals_for designs opening and notes = Design.notes_for designs opening in
    let proposed (one : Design.proposed) =
      let fields = match View.proposal_to_json one with
        | `Assoc fields -> List.filter (fun (key, _) -> not (String.equal key "premise")) fields
        | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> [] in
      row ~lane:"trpg/design" ~subject:(Printf.sprintf "design/%d" opening)
        ~title:(Printf.sprintf "Design for campaign %d" opening) ~at:one.at (("number", number opening) :: fields) in
    let noted (one : Design.noted) =
      row ~lane:"trpg/design-notes" ~subject:(Printf.sprintf "design-notes/%d" opening)
        ~title:(Printf.sprintf "Notes for campaign %d" opening) ~at:one.at [
        "number", number opening; "proposal", text (Event.proposal_text one.on); "by", text one.by;
        "note", text one.note; "notes", number (List.length notes) ] in
    List.map proposed (View.last 1 proposals) @ List.map noted (View.last 1 notes)

let rows (shown : Flow.shown) ~tallies =
  Option.fold ~none:[] ~some:of_table shown.current.table
  @ List.map2 campaign_row shown.tallies tallies
  @ design_rows shown
