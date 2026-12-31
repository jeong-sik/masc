module Laws = Trpg_rules_laws
module Ruleset = Trpg_ruleset

(* 62 bits of a digest, so a side comes up no more often than another by
   less than 1 in 2^50. *)
let number_from parts =
  let digest = Digestif.SHA256.(to_raw_string (digest_string (String.concat ":" parts))) in
  Int64.to_int (Int64.shift_right_logical (String.get_int64_be digest 0) 2)

let die ~sides thrown_for place = 1 + (number_from (thrown_for @ [ string_of_int place ]) mod sides)
let next_seed ~seed request_id = number_from [ string_of_int seed; "next"; request_id ]

let throw ~count ~sides thrown_for = List.init count (die ~sides thrown_for)

let dealt (ruleset : Ruleset.t) ~seed seat =
  let numbers = ruleset.numbers in
  List.map (fun (ability : Ruleset.ability) ->
      let dice = throw ~count:numbers.deal_count ~sides:numbers.deal_sides
          [ string_of_int seed; "scores"; seat; ability.id ] in
      ability.id, Laws.kept numbers dice) ruleset.abilities

let rolled (table : Trpg_state.t) (member : Trpg_state.character) (choice : Trpg_event.choice) =
  let ruleset = table.opened.ruleset in
  match Ruleset.modifier ruleset member.scores choice.ability with
  | None -> Error (Printf.sprintf "%s has no %s to roll" member.seat choice.ability)
  | Some modifier ->
    let dice = throw ~count:ruleset.numbers.dice_count ~sides:ruleset.numbers.dice_sides
        [ string_of_int table.opened.seed; string_of_int table.turns.round; member.seat ] in
    Ok { Trpg_event.dice; modifier; against = choice.difficulty }
