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

let in_a_line title detail = function
  | [] -> []
  | items -> [ title ^ ": " ^ String.concat " · " (some detail most_changes items) ]

let says = List.map (fun (reading : Protocol.reading) -> reading.say)

(* What every design promises is no line of its foundation. *)
let of_a_promise ({ bound; _ } : Judge.judged) more =
  (if Option.is_some bound.house then "" else "keep ") ^ bound.promise
  ^ (match more with [] -> "" | _ :: _ -> ": " ^ String.concat "; " more)

let own judged = List.filter (fun ({ bound; _ } : Judge.judged) -> Option.is_none bound.house) judged

(* What every design promises needs no name: its readings say what is wrong. *)
let broken detail (judged : Judge.judged) = match judged.verdict with
  | Broken by ->
    let places = some detail most_places (says by) in
    if Option.is_some judged.bound.house then places else [ of_a_promise judged places ]
  | Kept | Not_measured | Not_comparable -> []

(* Here the promise has a name, since one of its places can be new. *)
let broken_still detail ((judged : Judge.judged), before) = match judged.verdict with
  | Broken by when Option.is_some judged.bound.house ->
    Printf.sprintf "%s (%d now, %d before)" judged.bound.promise (List.length by) before
    :: List.map (fun line -> "  " ^ line) (some detail most_places (says by))
  | Broken _ | Kept | Not_measured | Not_comparable -> broken detail judged

(* The first reading is the one nearest to its bound. Those that lie outside on
   purpose are told on their own. *)
let with_its_measure ({ bound; _ } : Judge.judged) =
  match List.find_opt (fun (reading : Protocol.reading) -> Option.is_none reading.meant) bound.readings with
  | Some nearest -> Printf.sprintf "%s (%s)" bound.promise nearest.say
  | None -> bound.promise

let unbroken detail (judged : Judge.judged list) =
  let with_verdict verdict = List.filter (fun (judged : Judge.judged) -> judged.verdict = verdict) in
  let own = own judged in
  let said (judged : Judge.judged) = of_a_promise judged (some detail most_places (says judged.bound.readings)) in
  in_a_line "promises kept" detail (List.map with_its_measure (with_verdict Judge.Kept own))
  @ group "nothing in the drawing to hold these against" (List.map said (with_verdict Judge.Not_measured own))
  (* One such number leaves the whole promise undecided, so its places are told. *)
  @ group "measured in a way that cannot be compared, which is a mistake of the engine"
    (List.map said (with_verdict Judge.Not_comparable judged))

(* The name of a poster says how large it is, unless the drawing was cut. *)
let sizes (drawn : Protocol.drawn) =
  let one ({ frame; width; height; _ } : Protocol.shown) =
    let size = Printf.sprintf "%dx%d" width height in
    if List.mem size (String.split_on_char ' ' frame) then frame else Printf.sprintf "%s (%spx)" frame size in
  "drawn at " ^ String.concat ", " (List.map one drawn.shown)

let meant detail judged =
  let one (reading : Protocol.reading) = match reading.meant with
    | Some why -> Printf.sprintf "%s (%s)" reading.say why
    | None -> reading.say in
  group "meant by its author" (List.concat_map (fun (judged : Judge.judged) ->
      some detail most_places (List.map one judged.meant)) judged)

(* What the engine noted breaks nothing, and still it stands before what is in
   order: that a page has a large empty place is seen here or in the picture. *)
let of_drawing detail (drawn : Protocol.drawn) =
  let judged = Judge.promises drawn in
  let of_the_house = List.filter (fun (judged : Judge.judged) -> Option.is_some judged.bound.house) judged in
  let own = own judged in
  let broken = List.concat_map (broken detail) in
  let of_its_own = broken own in
  [ sizes drawn ]
  @ group (Printf.sprintf "promises: %d of %d broken" (List.length of_its_own) (List.length own)) of_its_own
  (* What is not there can be why something else looks wrong. *)
  @ group "to fix" (drawn.lacking @ broken of_the_house)
  @ drawn.notes
  @ unbroken detail judged
  @ meant detail judged

(* What came out as it was meant to stands behind what somebody has to act on. *)
let since detail ~parent (since : Judge.since) (drawn : Protocol.drawn) =
  let judged = Judge.promises drawn in
  let part title lines = group title (some detail most_changes lines) in
  let words = List.map (fun (changed : Protocol.changed) -> changed.line) in
  group ("broken now, and not in " ^ parent) (List.concat_map (broken detail) since.newly)
  @ group ("still broken, as in " ^ parent) (List.concat_map (broken_still detail) since.still)
  @ group "to fix" drawn.lacking
  @ (match since.unasked with
      | [] -> [ "also, not asked for: nothing" ]
      | _ :: _ as changes -> part "also, not asked for" (words changes))
  @ drawn.notes
  @ in_a_line "kept again" detail (List.map (fun (judged : Judge.judged) -> judged.bound.promise) since.mended)
  @ part "so" (words since.followed)
  @ part "you changed" (words since.asked)
  @ part "the same" since.same
  @ [ sizes drawn ]
  @ unbroken detail judged
  @ meant detail judged
