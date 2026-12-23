module Laws = Trpg_rules_laws
module Scenes = Trpg_scene_laws
module Points = Trpg_campaigns_laws
open Trpg_json

let ( let* ) = Result.bind

type said = { en : string; ko : string }

let in_language language said = if String.equal language "ko" then said.ko else said.en

type ability = { id : string; name : said; short : said }

type t = {
  title : said;
  about : said;
  called : string;
  abilities : ability list;
  difficulty : Laws.range;
  points : Points.points;
  rules : string list;
  numbers : Laws.ruleset;
}

let range_text (range : Laws.range) = Printf.sprintf "%d..%d" range.low range.high

let place_in abilities id = List.find_index (fun ability -> String.equal ability.id id) abilities
let place ruleset id = place_in ruleset.abilities id

(* -- Reading a file. -- *)

let said_of value label =
  let* get = exact value [ "en"; "ko" ] label in
  let* en = words (get "en") (label ^ ".en") in
  let* ko = words (get "ko") (label ^ ".ko") in
  Ok { en; ko }

let range_of value label =
  let* get = exact value [ "low"; "high" ] label in
  let* low = integer (get "low") (label ^ ".low") in
  let* high = integer (get "high") (label ^ ".high") in
  let range = { Laws.low; high } in
  if Laws.upright range then Ok range else refuse "%s.low must not be above %s.high" label label

let ability_of label value =
  let* get = exact value [ "id"; "name"; "short" ] label in
  let* id = words (get "id") (label ^ ".id") in
  let* name = said_of (get "name") (label ^ ".name") in
  let* short = said_of (get "short") (label ^ ".short") in
  Ok { id; name; short }

let abilities_of value label =
  let* abilities = each value label ability_of in
  match Addon_records.Json.repeated (List.map (fun ability -> ability.id) abilities) with
  | Some id -> refuse "%s names %s twice" label id
  | None ->
    if Scenes.can_be_told (List.length abilities) then Ok abilities
    else refuse "%s must name two abilities at least: a scene's choices roll two" label

(* One modifier for each score, lowest first. The file names each score in
   decimal, as JSON names a key. *)
let modifiers_of value (score : Laws.range) label =
  let* fields = obj value label in
  let missing () = refuse "%s must hold exactly the scores %s" label (range_text score) in
  let count = List.length fields in
  if count <> score.high - score.low + 1 then missing ()
  else
    Masc_result_list.map (fun at ->
        match List.assoc_opt (string_of_int at) fields with
        | Some number -> integer number (Printf.sprintf "%s.%d" label at)
        | None -> missing ())
      (List.init count (fun index -> score.low + index))

let dice_of get label =
  let* count = integer (get "count") (label ^ ".count") in
  let* sides = integer (get "sides") (label ^ ".sides") in
  if count < 1 || sides < 2 then refuse "%s rolls one die of 2 sides at least" label else Ok (count, sides)

let points_of value label =
  let* get = exact value [ "goal"; "success"; "survivor" ] label in
  let worth key = whole (get key) (label ^ "." ^ key) in
  let* goal = worth "goal" in
  let* success = worth "success" in
  let* survivor = worth "survivor" in
  Ok { Points.goal; success; survivor }

let rules_of value label =
  let* rules = each value label (fun at rule -> words rule at) in
  match rules with
  | [] -> refuse "%s must be one sentence at least" label
  | _ :: _ -> Ok rules

(* What a file did wrong, in the order that [Laws.kept_assumptions] answers. *)
let broken = [
  "modifiers must hold exactly the scores";
  "modifiers must not fall as the score rises";
  "hp.ability must be one of the abilities";
  "hp.floor must be 1 at least: a seat sits down standing";
  "scene_hp must not reach above 0: a scene does not heal";
  "deal must keep one die at least, and deal a score";
  "option.gain.low must be 1 at least: every round moves a track";
  "option.danger.low must be 1 at least: every round moves a track";
  "tracks must each be 1 at least: a campaign opens undecided, and every round moves a track";
]

let keeps_every_assumption called numbers =
  let rec go kept said =
    match kept, said with
    | true :: kept, _ :: said -> go kept said
    | false :: _, why :: _ -> refuse "%s.%s" called why
    | [], (_ :: _ | []) -> Ok ()
    | _ :: _, [] -> refuse "%s breaks an assumption of proofs/trpg_rules" called in
  go (Laws.kept_assumptions numbers) broken

let file_fields = [ "labels"; "abilities"; "score"; "deal"; "modifiers"; "dice"; "hp"; "dc"; "scene_hp"; "tracks";
                    "option"; "points"; "rules" ]

let of_json called value =
  let at field = called ^ "." ^ field in
  let* _ = words (`String called) "a ruleset's name" in
  let* get = exact value file_fields called in
  let* labels = exact (get "labels") [ "title"; "about" ] (at "labels") in
  let* title = said_of (labels "title") (at "labels.title") in
  let* about = said_of (labels "about") (at "labels.about") in
  let* abilities = abilities_of (get "abilities") (at "abilities") in
  let* score = range_of (get "score") (at "score") in
  let* deal = exact (get "deal") [ "count"; "sides"; "dropped" ] (at "deal") in
  let* deal_count, deal_sides = dice_of deal (at "deal") in
  let* dropped = integer (deal "dropped") (at "deal.dropped") in
  let* modifiers = modifiers_of (get "modifiers") score (at "modifiers") in
  let* dice = exact (get "dice") [ "count"; "sides" ] (at "dice") in
  let* dice_count, dice_sides = dice_of dice (at "dice") in
  let* hp = exact (get "hp") [ "base"; "ability"; "floor" ] (at "hp") in
  let* hp_base = integer (hp "base") (at "hp.base") in
  let* hp_named = text (hp "ability") (at "hp.ability") in
  let* hp_floor = integer (hp "floor") (at "hp.floor") in
  let* hp_ability = match place_in abilities hp_named with
    | Some place -> Ok place
    | None -> refuse "%s must be one of the abilities" (at "hp.ability") in
  let* difficulty = range_of (get "dc") (at "dc") in
  let* scene_hp = range_of (get "scene_hp") (at "scene_hp") in
  let* tracks = exact (get "tracks") [ "goal"; "danger"; "idle" ] (at "tracks") in
  let* goal_track = integer (tracks "goal") (at "tracks.goal") in
  let* danger_track = integer (tracks "danger") (at "tracks.danger") in
  let* idle_track = integer (tracks "idle") (at "tracks.idle") in
  let* stakes = exact (get "option") [ "gain"; "danger" ] (at "option") in
  let* option_gain = range_of (stakes "gain") (at "option.gain") in
  let* option_danger = range_of (stakes "danger") (at "option.danger") in
  let* points = points_of (get "points") (at "points") in
  let* rules = rules_of (get "rules") (at "rules") in
  let numbers = {
    Laws.abilities = List.mapi (fun place _ -> place) abilities; score; deal_count; deal_sides; dropped; modifiers;
    dice_count; dice_sides; hp_base; hp_ability; hp_floor; scene_hp; goal_track; danger_track; idle_track;
    option_gain; option_danger } in
  let* () = keeps_every_assumption called numbers in
  Ok { title; about; called; abilities; difficulty; points; rules; numbers }

(* -- Writing one. -- *)

let said_json said : Yojson.Safe.t = `Assoc [ "en", `String said.en; "ko", `String said.ko ]
let range_json (range : Laws.range) : Yojson.Safe.t = `Assoc [ "low", `Int range.low; "high", `Int range.high ]

let stakes_json gain danger : Yojson.Safe.t = `Assoc [ "gain", range_json gain; "danger", range_json danger ]

let tracks_json goal danger idle : Yojson.Safe.t =
  `Assoc [ "goal", `Int goal; "danger", `Int danger; "idle", `Int idle ]

let to_json { title; about; called = _; abilities; difficulty; points; rules; numbers } : Yojson.Safe.t =
  let name_of place = match List.nth_opt abilities place with Some ability -> `String ability.id | None -> `Null in
  `Assoc [
    "labels", `Assoc [ "title", said_json title; "about", said_json about ];
    "abilities", `List (List.map (fun ability ->
        `Assoc [ "id", `String ability.id; "name", said_json ability.name; "short", said_json ability.short ]) abilities);
    "score", range_json numbers.score;
    "deal", `Assoc [ "count", `Int numbers.deal_count; "sides", `Int numbers.deal_sides; "dropped", `Int numbers.dropped ];
    "modifiers", `Assoc (List.mapi (fun index modifier -> string_of_int (numbers.score.low + index), `Int modifier)
                           numbers.modifiers);
    "dice", `Assoc [ "count", `Int numbers.dice_count; "sides", `Int numbers.dice_sides ];
    "hp", `Assoc [ "base", `Int numbers.hp_base; "ability", name_of numbers.hp_ability; "floor", `Int numbers.hp_floor ];
    "dc", range_json difficulty;
    "scene_hp", range_json numbers.scene_hp;
    "tracks", tracks_json numbers.goal_track numbers.danger_track numbers.idle_track;
    "option", stakes_json numbers.option_gain numbers.option_danger;
    "points", `Assoc [ "goal", `Int points.goal; "success", `Int points.success; "survivor", `Int points.survivor ];
    "rules", `List (List.map (fun rule -> `String rule) rules);
  ]

(* -- The package's rulesets. -- *)

type catalog = { all : t list; default : t }

let find catalog called = List.find_opt (fun ruleset -> String.equal ruleset.called called) catalog.all

let catalog ~files ~default =
  let* all = Masc_result_list.map (fun (called, source) ->
      match Addon_records.Json.of_string source with
      | Ok value -> of_json called value
      | Error problem -> refuse "%s is not JSON: %s" called problem)
      (List.sort (fun (a, _) (b, _) -> String.compare a b) files) in
  match List.find_opt (fun ruleset -> String.equal ruleset.called default) all with
  | Some default -> Ok { all; default }
  | None -> refuse "the default ruleset must be one of %s, not %s"
              (String.concat ", " (List.map (fun ruleset -> ruleset.called) all)) default

(* -- Scores and rolls. -- *)

type scores = { named : (string * int) list; placed : (int * int) list; most_hp : int }

let scores ruleset named =
  let placed = List.filter_map (fun (id, score) -> Option.map (fun place -> place, score) (place ruleset id)) named in
  let known = List.compare_lengths placed named = 0 in
  match known && Laws.seated ruleset.numbers placed, Laws.max_hp ruleset.numbers placed with
  | true, Some most_hp -> Ok { named; placed; most_hp }
  | true, None | false, (Some _ | None) ->
    Error (Printf.sprintf "%s scores %s, each from %d to %d" ruleset.called
             (String.concat ", " (List.map (fun ability -> ability.id) ruleset.abilities))
             ruleset.numbers.score.low ruleset.numbers.score.high)

let score_on ruleset scores ability =
  Option.bind (place ruleset ability) (fun place -> List.assoc_opt place scores.placed)

let modifier ruleset scores ability =
  Option.bind (score_on ruleset scores ability) (Laws.modifier ruleset.numbers)

type outcome = { total : int; success : bool }

let outcome ruleset scores ~ability ~dice ~dc =
  if Laws.dice_fit ruleset.numbers dice then
    Option.bind (score_on ruleset scores ability) (fun score ->
        Option.map (fun (total, success) -> { total; success }) (Laws.check ruleset.numbers dice score dc))
  else None

(* -- A designer's narrowing. -- *)

type difficulty = { narrowed : Laws.design; checks : Laws.range }

let difficulty_of_json value label =
  let at field = label ^ "." ^ field in
  let* get = exact value [ "tracks"; "dc"; "option"; "scene_hp" ] label in
  let* tracks = exact (get "tracks") [ "goal"; "danger"; "idle" ] (at "tracks") in
  let* design_goal_track = integer (tracks "goal") (at "tracks.goal") in
  let* design_danger_track = integer (tracks "danger") (at "tracks.danger") in
  let* design_idle_track = integer (tracks "idle") (at "tracks.idle") in
  let* checks = range_of (get "dc") (at "dc") in
  let* stakes = exact (get "option") [ "gain"; "danger" ] (at "option") in
  let* design_option_gain = range_of (stakes "gain") (at "option.gain") in
  let* design_option_danger = range_of (stakes "danger") (at "option.danger") in
  let* design_scene_hp = range_of (get "scene_hp") (at "scene_hp") in
  Ok { narrowed = { Laws.design_goal_track; design_danger_track; design_idle_track; design_option_gain;
                    design_option_danger; design_scene_hp }; checks }

let difficulty_to_json { narrowed; checks } : Yojson.Safe.t =
  `Assoc [
    "tracks", tracks_json narrowed.design_goal_track narrowed.design_danger_track narrowed.design_idle_track;
    "dc", range_json checks;
    "option", stakes_json narrowed.design_option_gain narrowed.design_option_danger;
    "scene_hp", range_json narrowed.design_scene_hp;
  ]

let widest ruleset =
  let numbers = ruleset.numbers in
  { checks = ruleset.difficulty;
    narrowed = { Laws.design_goal_track = numbers.goal_track; design_danger_track = numbers.danger_track;
                 design_idle_track = numbers.idle_track; design_option_gain = numbers.option_gain;
                 design_option_danger = numbers.option_danger; design_scene_hp = numbers.scene_hp } }

let narrow ruleset { narrowed; checks } =
  let numbers = ruleset.numbers in
  let fits (range : Laws.range) bounds = Laws.upright range && Laws.within range bounds in
  if Laws.design_within narrowed numbers && fits checks ruleset.difficulty then
    Ok { ruleset with numbers = Laws.apply_design narrowed numbers; difficulty = checks }
  else
    let track name steps most = name, Laws.track_within steps most, Printf.sprintf "%d must lie in 1..%d" steps most in
    let range name found bounds =
      name, fits found bounds, Printf.sprintf "%s must lie in %s" (range_text found) (range_text bounds) in
    let fields = [
      track "tracks.goal" narrowed.design_goal_track numbers.goal_track;
      track "tracks.danger" narrowed.design_danger_track numbers.danger_track;
      track "tracks.idle" narrowed.design_idle_track numbers.idle_track;
      range "dc" checks ruleset.difficulty;
      range "option.gain" narrowed.design_option_gain numbers.option_gain;
      range "option.danger" narrowed.design_option_danger numbers.option_danger;
      range "scene_hp" narrowed.design_scene_hp numbers.scene_hp;
    ] in
    match List.find_opt (fun (_, fits, _) -> not fits) fields with
    | Some (name, _, why) -> Error (Printf.sprintf "difficulty.%s %s of %s" name why ruleset.called)
    | None -> Error (Printf.sprintf "the difficulty reaches past %s" ruleset.called)
