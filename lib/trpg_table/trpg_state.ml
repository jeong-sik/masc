module Turns = Trpg_turn_laws
module Rules = Trpg_rules_laws
module Scenes = Trpg_scene_laws
module Event = Trpg_event
module Ruleset = Trpg_ruleset

open Result.Syntax
let refuse = Trpg_json.refuse

type character = {
  seat : string;
  name : string;
  operator : bool;
  scores : Ruleset.scores;
  hp : int;
  items : string list;
}

type act = Rolled of { choice : int; roll : Event.roll; outcome : Ruleset.outcome } | Held_back
type declaration = { in_round : int; seat : string; intent : string; act : act; at : float }

type result = {
  of_round : int;
  goal : int;
  danger : int;
  lost : (string * int) list;
  found : (string * string) list;
}

type pending = { request_id : string; round : int; party : character list }
type stall = { request_id : string; round : int; reason : string; words : string option }
type asked = { ask_id : string; about : string }
type question = { ask_id : string; round : int }

(* What was asked last. The turns say whether it is open. *)
type asks = { story : pending option; decision : asked option; declaration : question option }

type drawing = { request_id : string; asked_at : float }
type undrawn = { of_round : int; reason : string; at : float }
type untold = { reason : string; at : float }
type next_story = { attempt : int; untold : untold option; waits : bool }

type t = {
  opened : Event.opened;
  follows : Trpg_ending.next;
  draws : bool;
  turns : (string, Trpg_ending.decision) Turns.table;
  party : character list;
  scenes : Event.scene list;
  declarations : declaration list;
  results : result list;
  goal_track : int;
  danger_track : int;
  asks : asks;
  refusals : int;
  rounds_closed : int;
  narrations_refused : int;
  stall : stall option;
  told : Event.told option;
  ended : Trpg_ending.t option;
  pictures : drawing Scenes.pictures;
  undrawn : undrawn option;
  next : next_story;
  at : float;
}

let most_seats = 4

let scene_of table round = List.find_opt (fun (scene : Event.scene) -> Int.equal scene.round round) table.scenes
let scene table = scene_of table table.turns.round
let member table seat = List.find_opt (fun (member : character) -> String.equal member.seat seat) table.party
let down (member : character) = member.hp <= 0
let declared_in table round = List.filter (fun declared -> Int.equal declared.in_round round) table.declarations
let result_of table round = List.find_opt (fun (result : result) -> Int.equal result.of_round round) table.results

let pending table = Turns.open_story table.turns table.asks.story
let decision table = Turns.open_decision table.turns table.asks.decision
let question table = Turns.open_question table.turns table.asks.declaration
let party_of_scene table = Option.fold ~none:[] ~some:(fun (asked : pending) -> asked.party) table.asks.story

let next_request table =
  let drawing = match table.pictures.waited_for with [] -> false | _ :: _ -> true in
  match table.ended with
  | Some ending when Trpg_campaigns_laws.asks_next table.follows ending drawing table.next.waits ->
    Some (Printf.sprintf "next-%s-%d" table.opened.campaign_id table.next.attempt)
  | Some _ | None -> None

let character ruleset ~seat ~name ~operator abilities =
  Result.map (fun (scores : Ruleset.scores) -> { seat; name; operator; scores; hp = scores.most_hp; items = [] })
    (Ruleset.scores ruleset abilities)

(* -- Why something is refused. -- *)

let refusal table = function
  | Turns.Over ->
    (match table.ended, table.turns.decided with
     | Some ending, (Some _ | None) -> "the campaign ended as " ^ Trpg_ending.said ending
     | None, Some decided ->
       Printf.sprintf "the campaign is decided as %s: only its epilogue is left"
         (Trpg_ending.said (Trpg_ending.of_decision decided))
     | None, None -> "the campaign is over")
  | Turns.Not_over -> "the end of the campaign is not decided"
  | Turns.No_scene -> "no scene has been narrated yet"
  | Turns.Another_round -> Printf.sprintf "the table is at round %d" table.turns.round
  | Turns.No_such_choice ->
    Printf.sprintf "scene %d offers choices 1 to %d" table.turns.round table.turns.choices
  | Turns.Not_at_the_table -> "the seat is not at the table"
  | Turns.At_the_table_already -> "the seat is already at the table"
  | Turns.The_operator_has_a_seat -> "the operator takes one seat at most"
  | Turns.Is_down -> "the seat is down and cannot act"
  | Turns.Has_declared -> "the seat already declared this round"
  | Turns.Says_nothing -> "it needs words: what the character sets out to do, or a seat and a name"
  | Turns.Next_is_asked -> "the next scene is already being asked for"
  | Turns.The_operator_owes ->
    Printf.sprintf "round %d is closed: the operator's seat has not declared" table.turns.round
  | Turns.Answer_first -> "the table asks the operator a question: answer that first"
  | Turns.Nothing_is_asked -> "the table waits for no such answer"
  | Turns.Nothing_was_refused -> "no narration was refused that the operator could decide about"
  | Turns.Another_end -> "the campaign ends as its tracks or its party decided"

(* -- What a scene offers. -- *)

let scene_flaw (ruleset : Ruleset.t) choices =
  let offer (choice : Event.choice) =
    { Rules.offer_gain = choice.gain; offer_danger = choice.danger; offer_hp = choice.hp_delta } in
  let alike (one : Event.choice) (other : Event.choice) =
    String.equal one.ability other.ability && Int.equal one.difficulty other.difficulty
    && Int.equal one.gain other.gain && Int.equal one.hp_delta other.hp_delta && Int.equal one.danger other.danger
    && Option.equal String.equal one.item other.item in
  match Trpg_package.here with
  | Error (`Log_error problem) -> Some problem
  | Ok { bounds; _ } ->
    let flaw = Scenes.flaw_of
        (fun (choice : Event.choice) -> Ruleset.place ruleset choice.ability)
        (fun (choice : Event.choice) -> Rules.holds ruleset.difficulty choice.difficulty)
        (fun choice -> Rules.fair ruleset.numbers [ offer choice ] [])
        alike bounds.choices.low bounds.choices.high choices in
    Option.map (function
        | Scenes.Too_few_or_too_many -> "options is an array of " ^ Ruleset.range_text bounds.choices ^ " choices"
        | Scenes.Rolls_no_ability choice ->
          Printf.sprintf "a choice rolls %s, which %s does not score" choice.Event.ability ruleset.called
        | Scenes.Difficulty_outside choice ->
          Printf.sprintf "a choice's difficulty %d lies outside %s" choice.Event.difficulty
            (Ruleset.range_text ruleset.difficulty)
        | Scenes.Stakes_outside _ ->
          Printf.sprintf "a choice's gain, danger or hit point change lies outside %s's ranges" ruleset.called
        | Scenes.All_roll_one_ability -> "the choices roll two abilities at least"
        | Scenes.Two_are_alike -> "no two choices hold the same ability, numbers and item") flaw

(* -- Opening. -- *)

let on_one_line text =
  let rec go at =
    at >= String.length text ||
    let decoded = String.get_utf_8_uchar text at in
    match Uchar.to_int (Uchar.utf_decode_uchar decoded) with
    | 0x0A | 0x0B | 0x0C | 0x0D | 0x1C | 0x1D | 0x1E | 0x85 | 0x2028 | 0x2029 -> false
    | _ -> go (at + Uchar.utf_decode_length decoded) in
  go 0

let seated ruleset (member : Event.character) =
  Result.map (fun scores ->
      { seat = member.seat; name = member.name; operator = member.operator; scores; hp = member.hp;
        items = member.items })
    (Ruleset.scores ruleset member.abilities)

let turn_member (member : character) = { Turns.who = member.seat; operators = member.operator; down = down member }

let opening (opened : Event.opened) =
  let blank = Addon_records.Json.is_blank in
  let* themes = match Trpg_package.here with
    | Ok package -> Ok package.themes
    | Error (`Log_error problem) -> Error problem in
  let sitters = List.map (fun (member : Event.character) ->
      { Scenes.sits = member.seat; for_the_operator = member.operator;
        has_names = not (blank member.seat || blank member.name);
        scores_fit = Result.is_ok (seated opened.ruleset member) }) opened.party in
  let says = {
    Scenes.a_premise = not (blank opened.premise); a_goal = not (blank opened.goal);
    one_line = on_one_line opened.goal; a_language = not (blank opened.language);
    a_known_theme = List.exists (String.equal opened.theme) themes } in
  match Scenes.opens String.equal most_seats sitters says with
  | Some flaw ->
    Error (match flaw with
        | Scenes.Nobody_sits -> "a campaign opens with somebody at the table"
        | Scenes.Too_many_sit -> Printf.sprintf "at most %d seats besides the operator's are asked" most_seats
        | Scenes.Shares_a_seat _ -> "two party members share a seat"
        | Scenes.Two_operators -> "the operator takes one seat at most"
        | Scenes.Has_no_name _ -> "each party member has a seat and a name"
        | Scenes.Scores_do_not_fit { sits; for_the_operator = _; has_names = _; scores_fit = _ } ->
          Printf.sprintf "%s does not hold a score for each ability of %s, in its range" sits opened.ruleset.called
        | Scenes.No_premise -> "a campaign opens with a premise"
        | Scenes.No_goal -> "a campaign opens with a goal"
        | Scenes.Goal_of_many_lines -> "the goal is one line of text"
        | Scenes.No_language -> "a campaign opens in a language"
        | Scenes.No_such_theme -> "the theme is one of " ^ String.concat ", " themes)
  | None ->
    let* party = Masc_result_list.map (seated opened.ruleset) opened.party in
    Ok { opened; follows = opened.follows; draws = false;
         turns = Turns.opened (List.map turn_member party); party; scenes = []; declarations = []; results = [];
         goal_track = 0; danger_track = 0; asks = { story = None; decision = None; declaration = None }; refusals = 0;
         rounds_closed = 0; narrations_refused = 0; stall = None; told = None; ended = None;
         pictures = Scenes.no_pictures; undrawn = None; next = { attempt = 1; untold = None; waits = false };
         at = opened.at }

(* -- What the last round came to. -- *)

type settlement = {
  after : character list;
  goal_now : int;
  danger_now : int;
  counted : result;
  comes_to : Trpg_ending.decision option;
}

(* The rules name a seat by its place at the table. *)
let settle table (scene : Event.scene) =
  let numbers = table.opened.ruleset.numbers in
  let offers = List.map (fun (choice : Event.choice) ->
      { Rules.offer_gain = choice.gain; offer_danger = choice.danger; offer_hp = choice.hp_delta }) scene.choices in
  let taken = List.filter_map (fun (declared : declaration) ->
      Option.map (fun place -> match declared.act with
          | Rolled { choice; roll = _; outcome } -> Rules.Rolled (place, choice - 1, outcome.success)
          | Held_back -> Rules.HeldBack place)
        (List.find_index (fun (member : character) -> String.equal member.seat declared.seat) table.party))
      (declared_in table scene.round) in
  let found = List.concat (List.mapi (fun pick (choice : Event.choice) ->
      match choice.item, Option.bind (Rules.finder pick taken) (List.nth_opt table.party) with
      | Some item, Some member -> [ member.seat, item ]
      | Some _, None | None, (Some _ | None) -> []) scene.choices) in
  let after = List.mapi (fun place (member : character) ->
      let hp = Rules.after member.hp member.scores.most_hp (Rules.wounds offers place taken) in
      let items = List.filter_map (fun (seat, item) ->
          if String.equal seat member.seat then Some item else None) found in
      { member with hp; items = member.items @ items }) table.party in
  let lost = List.concat (List.map2 (fun (before : character) (now : character) ->
      if Int.equal before.hp now.hp then [] else [ before.seat, before.hp - now.hp ]) table.party after) in
  let goal = Rules.goal_rise offers taken in
  let danger = Rules.danger_rise numbers offers taken in
  let goal_now = table.goal_track + goal and danger_now = table.danger_track + danger in
  { after; goal_now; danger_now; counted = { of_round = scene.round; goal; danger; lost; found };
    comes_to = Rules.decided numbers (List.map (fun member -> not (down member)) after) goal_now danger_now }

(* -- One more event. -- *)

let out_of_place table event why =
  refuse "%s of campaign %s is out of place: %s" (Event.name event) table.opened.campaign_id why

(* The turns after an event, by the proved rules. *)
let turned table event move =
  match Turns.read String.equal Trpg_ending.same_decision table.turns move with
  | Turns.Reads turns -> Ok turns
  | Turns.Misread why -> out_of_place table event (refusal table why)

let declared_act table event (declared : Event.declared) =
  let no why = out_of_place table event (declared.seat ^ ": " ^ why) in
  match declared.taken with
  | Event.Held_back -> Ok Held_back
  | Event.Chose { choice; roll } ->
    let offered = Option.bind (scene table) (fun (scene : Event.scene) ->
        if choice < 1 then None else List.nth_opt scene.choices (choice - 1)) in
    (match offered, member table declared.seat with
     | None, (Some _ | None) -> no (refusal table Turns.No_such_choice)
     | Some _, None -> no (refusal table Turns.Not_at_the_table)
     | Some offered, Some member ->
       let ruleset = table.opened.ruleset in
       if not (Int.equal roll.against offered.difficulty) then
         no (Printf.sprintf "the roll is against %d, not the choice's %d" roll.against offered.difficulty)
       else if not (Option.equal Int.equal (Some roll.modifier) (Ruleset.modifier ruleset member.scores offered.ability))
       then no "the roll does not add what the seat scores"
       else match Ruleset.outcome ruleset member.scores ~ability:offered.ability ~dice:roll.dice ~dc:roll.against with
         | Some outcome -> Ok (Rolled { choice; roll; outcome })
         | None -> no (Printf.sprintf "the dice are not those of a check of %s" ruleset.called))

let same_drawing one other = String.equal one.request_id other.request_id

(* What plays nothing leaves the time of the last play. *)
let picture_came table event (picture : Event.picture) =
  match Scenes.picture_came same_drawing table.pictures
          { by_name = { request_id = picture.request_id; asked_at = 0. }; of_round = picture.of_round } with
  | Some pictures -> Ok { table with pictures }
  | None -> out_of_place table event (Printf.sprintf "%s answers no open picture" picture.request_id)

let step table event =
  let turned = turned table event in
  match event with
  | Event.Campaign_opened _ | Event.Pictures_chosen ->
    out_of_place table event "it belongs to the first line of a log"
  | Event.Picture_drawn { picture; shapes = _; at = _ } -> picture_came table event picture
  | Event.Picture_refused { picture; reason; at } ->
    let* table = picture_came table event picture in
    Ok { table with undrawn = Some { of_round = picture.of_round; reason; at } }
  | Event.Picture_requested { picture; at } ->
    let* turns = turned Turns.Plays_nothing in
    let told = match table.told with Some told -> told.of_round | None -> table.turns.round in
    let asked = { Scenes.by_name = { request_id = picture.request_id; asked_at = at }; of_round = picture.of_round } in
    if not table.draws then out_of_place table event "the campaign draws no pictures"
    else (match Scenes.ask_picture table.pictures told asked with
        | Some pictures -> Ok { table with turns; pictures; at }
        | None ->
          out_of_place table event
            (Printf.sprintf "a picture is asked once, with the scene just told, which is %d" told))
  | Event.Narration_requested { request_id; round; at } ->
    (* The first request after a round counts what the round came to. *)
    let settlement = if Turns.counts table.turns round then Option.map (settle table) (scene table) else None in
    let party = match settlement with Some now -> now.after | None -> table.party in
    let fallen seat = List.exists (fun (member : character) -> String.equal member.seat seat && down member) party in
    let* turns = turned (Turns.Next_asked (round, fallen, Option.bind settlement (fun now -> now.comes_to))) in
    let table = match settlement with
      | Some now ->
        { table with party = now.after; goal_track = now.goal_now; danger_track = now.danger_now;
                     results = table.results @ [ now.counted ] }
      | None -> table in
    Ok { table with turns; asks = { table.asks with story = Some { request_id; round; party = table.party } }; at }
  | Event.Scene_narrated scene ->
    let* turns = turned (Turns.Scene_told (scene.round, List.length scene.choices)) in
    (match scene_flaw table.opened.ruleset scene.choices with
     | Some why -> out_of_place table event why
     | None ->
       Ok { table with turns; scenes = table.scenes @ [ scene ]; refusals = 0; stall = None; at = scene.at })
  | Event.Epilogue told ->
    let* turns = turned (Turns.End_told told.of_round) in
    Ok { table with turns; told = Some told; stall = None; at = told.at }
  | Event.Narration_refused { request_id; round; reason; at } ->
    let* turns = turned Turns.Telling_refused in
    let words = Option.bind table.stall (fun stall -> stall.words) in
    Ok { table with turns; refusals = table.refusals + 1; narrations_refused = table.narrations_refused + 1;
                    stall = Some { request_id; round; reason; words }; at }
  | Event.Decision_asked { ask_id; request_id; at } ->
    let* turns = turned Turns.Decision_asked in
    Ok { table with turns; asks = { table.asks with decision = Some { ask_id; about = request_id } }; at }
  | Event.Decision_answered { ask_id = _; retry = _; responder = _; at } ->
    let* turns = turned Turns.Decision_answered in
    Ok { table with turns; at }
  | Event.Decision_written { ask_id = _; words; responder = _; at } ->
    let* turns = turned Turns.Decision_answered in
    Ok { table with turns; stall = Option.map (fun stall -> { stall with words = Some words }) table.stall; at }
  | Event.Declared declared ->
    let choice = match declared.taken with Event.Chose { choice; roll = _ } -> Some choice | Event.Held_back -> None in
    let* turns = turned (Turns.Declared (declared.in_round, declared.seat, choice)) in
    let* act = declared_act table event declared in
    let one = { in_round = declared.in_round; seat = declared.seat; intent = declared.intent; act; at = declared.at } in
    Ok { table with turns; declarations = table.declarations @ [ one ]; at = declared.at }
  | Event.Operator_asked { ask_id; round; at } ->
    let* turns = turned Turns.Operator_asked in
    Ok { table with turns; asks = { table.asks with declaration = Some { ask_id; round } }; at }
  | Event.Operator_answered { ask_id = _; skipped = _; responder = _; at } ->
    let* turns = turned Turns.Operator_answered in
    Ok { table with turns; at }
  | Event.Round_closed { round = _; at } ->
    let* turns = turned Turns.Closed_by_hand_or_all in
    Ok { table with turns; rounds_closed = table.rounds_closed + 1; at }
  | Event.Seat_joined joined ->
    (match character table.opened.ruleset ~seat:joined.seat ~name:joined.name ~operator:true joined.abilities with
     | Error why -> out_of_place table event (joined.seat ^ ": " ^ why)
     | Ok member ->
       let* turns = turned (Turns.Joined member.seat) in
       Ok { table with turns; party = table.party @ [ member ]; at = joined.at })
  | Event.Follows_set { follows; at = _ } ->
    let next =
      if table.next.waits then { table.next with attempt = table.next.attempt + 1; waits = false } else table.next in
    Ok { table with follows; next }
  | Event.Next_refused { request_id; reason; at } ->
    (match next_request table with
     | Some asked when String.equal asked request_id ->
       Ok { table with next = { table.next with untold = Some { reason; at }; waits = true } }
     | Some _ | None -> out_of_place table event (request_id ^ " asks for no campaign"))
  | Event.Ended { ending; at } ->
    let* turns = turned (Turns.Ended (Trpg_ending.decision ending)) in
    Ok { table with turns; ended = Some ending; stall = None; at }

let rec steps table = function
  | [] -> Ok table
  | event :: rest -> let* table = step table event in steps table rest

(* The first line: the campaign, and its pictures if it draws. *)
let first_line events =
  let opens (opened : Event.opened) draws rest =
    match opening opened with
    | Ok table -> steps { table with draws } rest
    | Error why -> refuse "campaign %s cannot be opened: %s" opened.campaign_id why in
  match events with
  | Event.Campaign_opened opened :: Event.Pictures_chosen :: rest -> opens opened true rest
  | Event.Campaign_opened opened :: rest -> opens opened false rest
  | [] | (Event.Pictures_chosen | Event.Narration_requested _ | Event.Scene_narrated _ | Event.Epilogue _
         | Event.Narration_refused _ | Event.Decision_asked _ | Event.Decision_answered _ | Event.Decision_written _
         | Event.Declared _ | Event.Operator_asked _ | Event.Operator_answered _ | Event.Round_closed _
         | Event.Seat_joined _ | Event.Follows_set _ | Event.Next_refused _ | Event.Ended _
         | Event.Picture_requested _ | Event.Picture_drawn _ | Event.Picture_refused _) :: _ ->
    refuse "the first line of the log does not open a campaign"

let advance table events =
  let* table = match table with
    | Some table -> steps table events
    | None -> first_line events in
  if Turns.may_stop table.turns then Ok table
  else refuse "the end of campaign %s is told and not written" table.opened.campaign_id
