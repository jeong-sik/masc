module State = Trpg_state
module Turns = Trpg_turn_laws

open Result.Syntax

let request_id (table : State.t) number =
  Printf.sprintf "seat-%s-%d-%d" table.opened.campaign_id table.turns.round number

let asked (table : State.t) = Turns.asked_seats String.equal table.turns

let seat_of table id =
  Option.map snd (List.find_opt (fun (number, _) -> String.equal (request_id table number) id) (asked table))

let payload (table : State.t) (scene : Trpg_event.scene) (you : State.character) ~history : Yojson.Safe.t =
  let opened = table.opened in
  let others = List.filter (fun (one : State.character) -> not (String.equal one.seat you.seat))
      (State.party_of_scene table) in
  `Assoc [
    "language", `String opened.language; "premise", `String opened.premise; "goal", `String opened.goal;
    "round", `Int scene.round; "you", Trpg_story.character you; "others", `List (List.map Trpg_story.character others);
    "tracks", Trpg_tally.tracks_to_json opened.ruleset ~goal:table.goal_track ~danger:table.danger_track;
    "history", Trpg_story.rounds table ~last:(scene.round - 1) ~most:history; "scene", Trpg_story.scene scene ]

let requests ~system ~fits table =
  match State.scene table, Trpg_package.here with
  | None, (Ok _ | Error _) | Some _, Error (`Log_error _) -> []
  | Some scene, Ok package ->
    let schema = Trpg_exact.within [ "properties"; "choice" ] [ "maximum", `Int (List.length scene.choices) ]
        package.declare in
    List.filter_map (fun (number, seat) ->
        Option.map (fun you ->
            Trpg_exact.longest ~fits (fun history ->
                Trpg_exact.request ~request_id:(request_id table number) ~output:(Printf.sprintf "seat_%d" number)
                  ~system ~schema (payload table scene you ~history)) (scene.round - 1))
          (State.member table seat)) (asked table)

type does = { choice : int; how : string }

let written output =
  let made =
    let* get = Trpg_json.exact output [ "choice"; "how" ] "the answer" in
    let* choice = Trpg_json.counted (get "choice") "choice" in
    let* how = Trpg_json.words (get "how") "how" in
    Ok { choice; how } in
  Result.map_error (fun (`Log_error why) -> why) made
