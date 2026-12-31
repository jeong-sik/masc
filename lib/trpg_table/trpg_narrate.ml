module State = Trpg_state
module Event = Trpg_event
module Ruleset = Trpg_ruleset

open Result.Syntax

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let list make values : Yojson.Safe.t = `List (List.map make values)

(* -- The prompt. -- *)

let fillings (ruleset : Ruleset.t) (bounds : Trpg_package.bounds) =
  let numbers = ruleset.numbers in
  let range name (range : Trpg_rules_laws.range) =
    [ name ^ "_min", string_of_int range.low; name ^ "_max", string_of_int range.high ] in
  List.concat [
    range "dc" ruleset.difficulty; range "hp_delta" numbers.scene_hp; range "gain" numbers.option_gain;
    range "danger" numbers.option_danger; range "options" bounds.choices;
    [ "rules", String.concat "\n" (List.map (fun rule -> "- " ^ rule) ruleset.rules) ] ]

let tokens = [ "dc_min"; "dc_max"; "hp_delta_min"; "hp_delta_max"; "gain_min"; "gain_max"; "danger_min"; "danger_max";
               "options_min"; "options_max"; "rules" ]

(* -- What the model is told. -- *)

let payload (table : State.t) (pending : State.pending) ~history : Yojson.Safe.t =
  let last = pending.round - 1 in
  let opened = table.opened in
  let stall = Option.bind table.stall (fun (stall : State.stall) ->
      if Int.equal stall.round pending.round then Some stall else None) in
  `Assoc [
    "language", text opened.language; "premise", text opened.premise; "goal", text opened.goal;
    "round", number pending.round; "party", list Trpg_story.character pending.party;
    "tracks", Trpg_tally.tracks_to_json opened.ruleset ~goal:table.goal_track ~danger:table.danger_track;
    "history", Trpg_story.rounds table ~last:(last - 1) ~most:history;
    "last_scene", Json_encode.option Trpg_story.scene (State.scene_of table last);
    "declarations", Trpg_story.declarations table last;
    "result", Trpg_story.result table last;
    "ending", Json_encode.option (fun decided -> text (Trpg_ending.name (Trpg_ending.of_decision decided))) table.turns.decided;
    "refused", Json_encode.option (fun (stall : State.stall) -> text stall.reason) stall;
    "operator_words", Json_encode.option (fun (stall : State.stall) -> Json_encode.option text stall.words) stall ]

(* -- The answer's schema: the one answer that is asked for, within the
   ruleset's ranges. -- *)

let schema (package : Trpg_package.t) (ruleset : Ruleset.t) ~epilogue =
  if epilogue then package.epilogue
  else
    let numbers = ruleset.numbers in
    let within name (range : Trpg_rules_laws.range) schema =
      Trpg_exact.within [ "properties"; "options"; "items"; "properties"; name ]
        [ "minimum", number range.low; "maximum", number range.high ] schema in
    package.scene |> within "dc" ruleset.difficulty |> within "gain" numbers.option_gain
    |> within "hp_delta" numbers.scene_hp |> within "danger" numbers.option_danger
    |> Trpg_exact.within [ "properties"; "options"; "items"; "properties"; "ability" ]
      [ "enum", list (fun (ability : Ruleset.ability) -> text ability.id) ruleset.abilities ]

(* -- The request. -- *)

let request prompt ~fits (table : State.t) =
  match State.pending table, Trpg_package.here with
  | None, (Ok _ | Error _) | Some _, Error (`Log_error _) -> None
  | Some pending, Ok package ->
    let ruleset = table.opened.ruleset in
    let filled = fillings ruleset package.bounds in
    let system = Trpg_prompt.fill prompt (fun token -> Option.value (List.assoc_opt token filled) ~default:"") in
    let schema = schema package ruleset ~epilogue:(Option.is_some table.turns.decided) in
    let body history =
      Trpg_exact.request ~request_id:pending.request_id ~output:"narrate" ~system ~schema
        (payload table pending ~history) in
    Some (Trpg_exact.longest ~fits body (max 0 (pending.round - 2)))

(* -- What the model wrote. -- *)

type written =
  | Scene of { narration : string; situation : string; choices : Event.choice list }
  | Epilogue of { narration : string; epilogue : string }

let words value label = Result.map Addon_records.Json.stripped (Trpg_json.words value label)

let choice label value =
  let* fields = Trpg_json.obj value label in
  let finds = List.mem_assoc "item" fields in
  let* get = Trpg_json.exact value
      ([ "text"; "ability"; "dc"; "gain"; "hp_delta"; "danger" ] @ if finds then [ "item" ] else []) label in
  let at field = label ^ "." ^ field in
  let* said = words (get "text") (at "text") in
  let* ability = words (get "ability") (at "ability") in
  let* difficulty = Trpg_json.integer (get "dc") (at "dc") in
  let* gain = Trpg_json.integer (get "gain") (at "gain") in
  let* hp_delta = Trpg_json.integer (get "hp_delta") (at "hp_delta") in
  let* danger = Trpg_json.integer (get "danger") (at "danger") in
  let* item = if finds then Result.map Option.some (words (get "item") (at "item")) else Ok None in
  Ok { Event.text = said; ability; difficulty; gain; hp_delta; danger; item }

let written (table : State.t) output =
  let made =
    match table.turns.decided with
    | Some _ ->
      let* get = Trpg_json.exact output [ "narration"; "epilogue" ] "the epilogue" in
      let* narration = words (get "narration") "narration" in
      let* epilogue = words (get "epilogue") "epilogue" in
      Ok (Epilogue { narration; epilogue })
    | None ->
      let* get = Trpg_json.exact output [ "narration"; "situation"; "options" ] "the scene" in
      let* narration = words (get "narration") "narration" in
      let* situation = words (get "situation") "situation" in
      let* choices = Trpg_json.each (get "options") "options" choice in
      (match State.scene_flaw table.opened.ruleset choices with
       | Some why -> Error (`Log_error why)
       | None -> Ok (Scene { narration; situation; choices })) in
  Result.map_error (fun (`Log_error why) -> why) made
