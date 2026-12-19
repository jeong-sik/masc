(* Answers questions about one ruleset with the extracted rules
   (trpg_rules_laws.ml). scripts/ci/tests/test_rocq_trpg_rules.py asks
   rules.py the same questions and compares the answers line by line.

   Standard input holds whole numbers only, because the verifier image has
   no JSON library. The first line is "R" and a ruleset; every other line is
   a question, and the answer repeats the question before its result:

     M score                     -> the modifier, or none
     S n (ability score)*n       -> whether the scores seat a character
     H n (ability score)*n       -> the most hit points, or none
     C n die*n score dc          -> the total and whether it succeeds, or none
     F n die*n                   -> whether the dice fit a check
     K n die*n                   -> the score dealt dice give
     A hp delta most             -> the hit points after one change of delta
     L                           -> which assumptions the ruleset keeps
     O n (gain danger hp)*n m (kind seat pick ok)*m k (seat hp most)*k
                                 -> a round of choices: the goal and danger
                                    tracks' rise, whether it is fair, each
                                    character's wounds (a count, then each)
                                    and whether it stands, and the seat that
                                    takes each choice's item, or none. A
                                    declaration of kind 0 rolled on [pick]
                                    and [ok] is 1 when it succeeded; kind 1
                                    held back, its pick and ok 0.
     D k standing*k goal danger  -> the ending the tracks decide, or none;
                                    standing is 1 for a character standing
     N goal danger idle gain_low gain_high danger_low danger_high hp_low hp_high
                                 -> whether the design is within the ruleset,
                                    and the ruleset it narrows to

   The single line "B" prints instead the rulesets the proof uses to show
   that each assumption is needed, one per line, by name. *)

open Trpg_rules_laws

let rec take n words =
  if n = 0 then ([], words)
  else
    match words with
    | word :: rest ->
        let taken, left = take (n - 1) rest in
        (word :: taken, left)
    | [] -> failwith "a line ends too soon"

let rec pairs = function
  | ability :: score :: rest -> (ability, score) :: pairs rest
  | [] -> []
  | [ _ ] -> failwith "a score without its ability"

let ruleset_of words =
  match words with
  | [] -> failwith "a ruleset line is empty"
  | count :: rest -> (
      let abilities, rest = take count rest in
      match rest with
      | low :: high :: deal_count :: deal_sides :: dropped :: count :: rest -> (
          let modifiers, rest = take count rest in
          match rest with
          | [
           dice_count;
           dice_sides;
           hp_base;
           hp_ability;
           hp_floor;
           scene_low;
           scene_high;
           goal_track;
           danger_track;
           idle_track;
           gain_low;
           gain_high;
           danger_low;
           danger_high;
          ] ->
              {
                abilities;
                score = { low; high };
                deal_count;
                deal_sides;
                dropped;
                modifiers;
                dice_count;
                dice_sides;
                hp_base;
                hp_ability;
                hp_floor;
                scene_hp = { low = scene_low; high = scene_high };
                goal_track;
                danger_track;
                idle_track;
                option_gain = { low = gain_low; high = gain_high };
                option_danger = { low = danger_low; high = danger_high };
              }
          | _ -> failwith "a ruleset line ends with fourteen numbers")
      | _ -> failwith "a ruleset line is too short")

let words_of rs =
  (List.length rs.abilities :: rs.abilities)
  @ [ rs.score.low; rs.score.high; rs.deal_count; rs.deal_sides; rs.dropped; List.length rs.modifiers ]
  @ rs.modifiers
  @ [ rs.dice_count; rs.dice_sides; rs.hp_base; rs.hp_ability; rs.hp_floor; rs.scene_hp.low; rs.scene_hp.high ]
  @ [
      rs.goal_track;
      rs.danger_track;
      rs.idle_track;
      rs.option_gain.low;
      rs.option_gain.high;
      rs.option_danger.low;
      rs.option_danger.high;
    ]

let flag b = if b then "true" else "false"
let maybe = function Some v -> string_of_int v | None -> "none"

let counted = function
  | count :: rest -> take count rest
  | [] -> failwith "a count is missing"

let dice numbers =
  match counted numbers with
  | dice, [] -> dice
  | _ -> failwith "more numbers than dice"

let scores = function
  | count :: rest -> (
      match take (2 * count) rest with
      | numbers, [] -> pairs numbers
      | _ -> failwith "more numbers than scores")
  | [] -> failwith "a count is missing"

let rec offers_of = function
  | gain :: danger :: hp :: rest -> { offer_gain = gain; offer_danger = danger; offer_hp = hp } :: offers_of rest
  | [] -> []
  | _ -> failwith "a choice holds three numbers"

let rec declarations_of = function
  | 0 :: seat :: pick :: ok :: rest -> Rolled (seat, pick, ok = 1) :: declarations_of rest
  | 1 :: seat :: 0 :: 0 :: rest -> HeldBack seat :: declarations_of rest
  | [] -> []
  | _ -> failwith "a declaration is a kind, a seat, a pick and whether it succeeded"

let rec party_of = function
  | seat :: hp :: most :: rest -> ((seat, hp), most) :: party_of rest
  | [] -> []
  | _ -> failwith "a character holds three numbers"

let decision_name = function
  | Some GoalMet -> "goal_met"
  | Some GoalMissed -> "goal_missed"
  | Some PartyDown -> "party_down"
  | None -> "none"

let round_answer rs numbers =
  let offers, rest = match numbers with count :: rest -> take (3 * count) rest | [] -> failwith "a count is missing" in
  let offers = offers_of offers in
  let ds, rest = match rest with count :: rest -> take (4 * count) rest | [] -> failwith "a count is missing" in
  let ds = declarations_of ds in
  let party, rest = match rest with count :: rest -> take (3 * count) rest | [] -> failwith "a count is missing" in
  if rest <> [] then failwith "more numbers than the round holds";
  let party = party_of party in
  let wounded =
    List.concat_map
      (fun ((seat, _), _) ->
        let taken = wounds offers seat ds in
        string_of_int (List.length taken) :: List.map string_of_int taken)
      party
  in
  [ string_of_int (goal_rise offers ds); string_of_int (danger_rise rs offers ds); flag (fair rs offers ds) ]
  @ wounded
  @ List.map flag (standing_after offers ds party)
  @ List.mapi (fun i _ -> maybe (finder i ds)) offers

let answer rs kind numbers =
  match (kind, numbers) with
  | "M", [ score ] -> [ maybe (modifier rs score) ]
  | "S", _ -> [ flag (seated rs (scores numbers)) ]
  | "H", _ -> [ maybe (max_hp rs (scores numbers)) ]
  | "C", _ -> (
      match counted numbers with
      | dice, [ score; dc ] -> (
          match check rs dice score dc with
          | Some (total, ok) -> [ string_of_int total; flag ok ]
          | None -> [ "none" ])
      | _ -> failwith "a check names its dice, a score and a difficulty")
  | "F", _ -> [ flag (dice_fit rs (dice numbers)) ]
  | "K", _ -> [ string_of_int (kept rs (dice numbers)) ]
  | "A", [ hp; delta; most ] -> [ string_of_int (affected hp delta most) ]
  | "L", [] -> List.map flag (kept_assumptions rs)
  | "O", _ -> round_answer rs numbers
  | "D", count :: rest -> (
      match take count rest with
      | standing, [ goal; danger ] -> [ decision_name (decided rs (List.map (fun s -> s = 1) standing) goal danger) ]
      | _ -> failwith "an ending names whether each character stands and the two tracks")
  | "N", [ goal; danger; idle; gain_low; gain_high; danger_low; danger_high; hp_low; hp_high ] ->
      let d =
        {
          design_goal_track = goal;
          design_danger_track = danger;
          design_idle_track = idle;
          design_option_gain = { low = gain_low; high = gain_high };
          design_option_danger = { low = danger_low; high = danger_high };
          design_scene_hp = { low = hp_low; high = hp_high };
        }
      in
      flag (design_within d rs) :: List.map string_of_int (words_of (apply_design d rs))
  | _ -> failwith ("not a question: " ^ kind)

let fixtures =
  [
    ("sound", sound);
    ("short_table", short_table);
    ("falling_table", falling_table);
    ("unnamed_hp", unnamed_hp);
    ("low_floor", low_floor);
    ("healing_scene", healing_scene);
    ("wide_deal", wide_deal);
    ("free_gain", free_gain);
    ("free_danger", free_danger);
    ("idle_free", idle_free);
    ("goalless", goalless);
    ("dangerless", dangerless);
  ]

let print words = print_endline (String.concat " " words)

let () =
  let lines =
    In_channel.input_all stdin |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
  in
  match List.map (String.split_on_char ' ') lines with
  | [ [ "B" ] ] ->
      List.iter
        (fun (name, rs) -> print ("B" :: name :: List.map string_of_int (words_of rs)))
        fixtures
  | ("R" :: ruleset) :: questions ->
      let rs = ruleset_of (List.map int_of_string ruleset) in
      List.iter
        (fun question ->
          match question with
          | kind :: numbers -> print (question @ answer rs kind (List.map int_of_string numbers))
          | [] -> failwith "an empty question")
        questions
  | _ -> failwith "the first line is a ruleset or B"
