module Judge = Design_studio_judge
module Protocol = Design_studio_protocol

type detail = Short | Whole

let most_places = 4
let most_changes = 12

(* A list with what is left out told, so that a short one is not read as all. *)
let some detail most lines =
  let more = List.length lines - most in
  match detail with
  | Short when more > 0 -> List.take most lines @ [ Printf.sprintf "and %d more" more ]
  | Short | Whole -> lines

let group title = function
  | [] -> []
  | lines -> title :: List.map (fun line -> "  " ^ line) lines

let says = List.map (fun (reading : Protocol.reading) -> reading.say)

let of_a_promise ({ bound; _ } : Judge.judged) more =
  "keep " ^ bound.promise ^ (match more with [] -> "" | _ :: _ -> ": " ^ String.concat "; " more)

let own judged = List.filter (fun ({ bound; _ } : Judge.judged) -> not bound.house) judged

(* What every design promises needs no name: its readings say what is wrong. *)
let broken detail (judged : Judge.judged) = match judged.verdict with
  | Broken by ->
    let places = some detail most_places (says by) in
    if judged.bound.house then places else [ of_a_promise judged places ]
  | Kept | Not_measured | Not_comparable -> []

(* Here the promise has a name, since one of its places can be new. *)
let broken_still detail ((judged : Judge.judged), before) = match judged.verdict with
  | Broken by when judged.bound.house ->
    Printf.sprintf "%s (%d now, %d before)" judged.bound.promise (List.length by) before
    :: List.map (fun line -> "  " ^ line) (some detail most_places (says by))
  | Broken _ | Kept | Not_measured | Not_comparable -> broken detail judged

let counted (judged : Judge.judged list) =
  let own = own judged in
  let with_verdict verdict = List.filter (fun (judged : Judge.judged) -> judged.verdict = verdict) own in
  let kept = match List.length (with_verdict Judge.Kept) with
    | 0 -> []
    | all when all = List.length own -> [ Printf.sprintf "promises: all %d kept" all ]
    | some -> [ Printf.sprintf "promises: %d kept" some ] in
  let named verdict = List.map (fun judged -> of_a_promise judged []) (with_verdict verdict) in
  kept
  @ group "nothing in the drawing to hold these against" (named Judge.Not_measured)
  @ group "measured in a way that cannot be compared, which is a mistake of the engine" (named Judge.Not_comparable)

let sizes (drawn : Protocol.drawn) =
  let one (shown : Protocol.shown) = Printf.sprintf "%s (%dx%dpx)" shown.frame shown.width shown.height in
  "drawn at " ^ String.concat ", " (List.map one drawn.shown)

let meant detail judged =
  let one (reading : Protocol.reading) = match reading.meant with
    | Some why -> Printf.sprintf "%s (%s)" reading.say why
    | None -> reading.say in
  group "meant by its author" (List.concat_map (fun (judged : Judge.judged) ->
      some detail most_places (List.map one judged.meant)) judged)

let of_drawing detail (drawn : Protocol.drawn) =
  let judged = Judge.promises drawn in
  let of_the_house = List.filter (fun (judged : Judge.judged) -> judged.bound.house) judged in
  let own = own judged in
  let broken = List.concat_map (broken detail) in
  let of_its_own = broken own in
  [ sizes drawn ]
  @ group (Printf.sprintf "promises: %d of %d broken" (List.length of_its_own) (List.length own)) of_its_own
  @ counted judged
  @ group "to fix" (broken of_the_house @ drawn.lacking)
  @ meant detail judged
  @ drawn.notes

let kept_again detail = function
  | [] -> []
  | _ :: _ as mended ->
    let promises = List.map (fun (judged : Judge.judged) -> judged.bound.promise) mended in
    [ "kept again: " ^ String.concat "; " (some detail most_changes promises) ]

let since detail ~parent (since : Judge.since) (drawn : Protocol.drawn) =
  let judged = Judge.promises drawn in
  let part title lines = group title (some detail most_changes lines) in
  group ("broken now, and not in " ^ parent) (List.concat_map (broken detail) since.newly)
  @ part "you changed" since.asked
  @ part "so" since.followed
  @ (match since.unasked with
      | [] -> [ "also, not asked for: nothing" ]
      | lines -> part "also, not asked for" lines)
  @ part "the same" since.same
  @ group ("still broken, as in " ^ parent) (List.concat_map (broken_still detail) since.still)
  @ kept_again detail since.mended
  @ [ sizes drawn ]
  @ counted judged
  @ group "to fix" drawn.lacking
  @ meant detail judged
  @ drawn.notes
