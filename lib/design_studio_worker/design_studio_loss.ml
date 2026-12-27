module Address = Design_studio_address
module Reply = Design_studio_reply
module Shape = Argument_shape

type outcome = Approximated | Dropped | Frozen
type t = { place : string; what : string; outcome : outcome; say : string }

let outcome_text = function
  | Approximated -> "approximated"
  | Dropped -> "dropped"
  | Frozen -> "frozen"

let shape = Shape.(closed (
    let outcomes = List.map (fun outcome -> outcome_text outcome, outcome) [ Approximated; Dropped; Frozen ] in
    let+ place = need "in" text and+ what = need "what" any_text and+ outcome = need "outcome" (one_of outcomes)
    and+ say = need "say" any_text in
    { place; what; outcome; say }))

let lines lost =
  let told { place; outcome; say; what = _ } = place ^ ", " ^ outcome_text outcome, say in
  let kinds = List.fold_left (fun kinds loss ->
      if List.mem (told loss) kinds then kinds else told loss :: kinds) [] lost in
  List.rev_map (fun ((where, say) as kind) ->
      let what = List.filter_map (fun loss ->
          if told loss = kind then Some (Address.one_line loss.what) else None) lost in
      Printf.sprintf "  %s: %s. %s" where (Reply.some what) (Address.one_line say)) kinds
