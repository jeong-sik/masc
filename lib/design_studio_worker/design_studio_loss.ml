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

let to_json { place; what; outcome; say } : Yojson.Safe.t =
  `Assoc [ "in", `String place; "what", `String what; "outcome", `String (outcome_text outcome); "say", `String say ]

let told names lost =
  let kind_of { place; outcome; say; what = _ } = place ^ ", " ^ outcome_text outcome, say in
  let kinds = List.fold_left (fun kinds loss ->
      if List.mem (kind_of loss) kinds then kinds else kind_of loss :: kinds) [] lost in
  List.rev_map (fun ((where, say) as kind) ->
      let what = List.filter_map (fun loss ->
          if kind_of loss = kind then Some (Address.one_line loss.what) else None) lost in
      Printf.sprintf "  %s: %s. %s" where (names what) (Address.one_line say)) kinds

let lines = told Reply.some
let whole = told (String.concat ", ")
