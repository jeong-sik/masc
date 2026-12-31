module State = Trpg_state
module Tally = Trpg_tally
module Ruleset = Trpg_ruleset

open Result.Syntax

let text value : Yojson.Safe.t = `String value

let campaign (tally : Tally.t) (finished : Tally.finished) : Yojson.Safe.t =
  let rules = tally.opened.ruleset in
  `Assoc ([ "number", `Int tally.number; "premise", text tally.opened.premise; "goal", text tally.opened.goal;
            "ruleset", text rules.called; "difficulty", Ruleset.difficulty_to_json (Ruleset.widest rules);
            "rounds", `Int tally.rounds; "score", `Int finished.score;
            "tracks", Tally.tracks_to_json rules ~goal:finished.goal ~danger:finished.danger ]
          @ Trpg_ending.to_fields finished.ending)

let ruleset language (one : Ruleset.t) : Yojson.Safe.t =
  `Assoc [ "name", text one.called; "about", text (Ruleset.in_language language one.about);
           "difficulty", Ruleset.difficulty_to_json (Ruleset.widest one) ]

let payload (package : Trpg_package.t) (table : State.t) campaigns ~history : Yojson.Safe.t =
  let language = table.opened.language in
  (* The campaign that just ended is always told. *)
  let told = List.filteri (fun at _ -> at <= history) campaigns in
  `Assoc [
    "language", text language; "theme", text table.opened.theme;
    "campaigns", `List (List.rev told); "party", `List (List.map Trpg_story.character table.party);
    "epilogue", Json_encode.option (fun (told : Trpg_event.told) -> text told.epilogue) table.told;
    "rulesets", `List (List.map (ruleset language) package.rulesets.all);
    "refused", Json_encode.option (fun (untold : State.untold) -> text untold.reason) table.next.untold ]

let request ~system ~fits ~(tallies : Tally.t list) table =
  match State.next_request table, Trpg_package.here with
  | None, (Ok _ | Error _) | Some _, Error (`Log_error _) -> None
  | Some request_id, Ok package ->
    let campaigns = List.filter_map (fun (tally : Tally.t) -> Option.map (campaign tally) tally.finished) tallies in
    let schema = Trpg_exact.within [ "properties"; "ruleset" ]
        [ "enum", `List (List.map (fun (one : Ruleset.t) -> text one.called) package.rulesets.all) ] package.next in
    Some (Trpg_exact.longest ~fits (fun history ->
        Trpg_exact.request ~request_id ~output:"next" ~system ~schema (payload package table campaigns ~history))
        (max 0 (List.length campaigns - 1)))

type written = { premise : string; goal : string; ruleset : Ruleset.t }

let written output =
  let why result = Result.map_error (fun (`Log_error why) -> why) result in
  let* package = why Trpg_package.here in
  let* premise, goal, named, difficulty = why (
      let* get = Trpg_json.exact output [ "premise"; "goal"; "ruleset"; "difficulty" ] "the next campaign" in
      let* premise = Trpg_json.words (get "premise") "premise" in
      let* goal = Trpg_json.words (get "goal") "goal" in
      let* named = Trpg_json.text (get "ruleset") "ruleset" in
      let* difficulty = Ruleset.difficulty_of_json (get "difficulty") "difficulty" in
      Ok (premise, goal, named, difficulty)) in
  let* base = Trpg_package.ruleset package named in
  let* ruleset = Ruleset.narrow base difficulty in
  Ok { premise; goal; ruleset }
