module Copy = Radio_store_copy
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws

open Result.Syntax

type need =
  | Finish of float option
  | Conversation
  | Introduction of { song : Copy.song; requested : bool }

let minimum = 1.
let duration seconds = Float.max minimum seconds

let limit = function
  | None -> Ok None
  | Some at -> Result.map Option.some (Instant.exact "recording limit" at)

let finish at = Instant.exact "end of recording" at

(* Instants are exact clock readings. A duration must cover even the
   last fraction of a frame before we add it to either start time. *)
let after at length =
  if at > max_int - length then Error "The recording overflows the station clock"
  else Ok (at + length)

let fits ~until ~tick need ends =
  match need with
  | Finish deadline ->
    let+ deadline = limit deadline in
    Laws.by_deadline ends until && Laws.by_deadline ends deadline
  | Conversation ->
    let+ next = after ends tick in
    Laws.room_to_speak next ends until
  | Introduction { song; requested } ->
    let* length = Instant.duration "song" (float_of_int song.recording.seconds) in
    let* next = after ends tick in
    let* heard = if requested then after ends length else Ok ends in
    let* promised = match song.offer with
      | None -> Ok true
      | Some offer ->
        let* deadline = Instant.exact "end of selection" (float_of_int offer.deadline) in
        let+ last = after next length in
        Laws.by_deadline last (Some deadline) in
    Ok (promised && Laws.room_to_speak next heard until)

let check ~now ~start ~until ~tick ~seconds need =
  let* at = Instant.exact "recording clock" now in
  let* entry = Instant.exact "recording start" start in
  let* tick = Instant.duration "clock tick" tick in
  let* until = limit until in
  if entry < at then Error "The projected recording starts in the past"
  else
    let* length = match seconds with
      | None -> Ok (Instant.parts minimum)
      | Some actual ->
        let+ measured = Instant.duration "measured voice" actual in
        Int.max (Instant.parts minimum) measured in
    let fits_at start = Result.bind (after start length) (fits ~until ~tick need) in
    let* immediately = fits_at at in
    let+ projected = fits_at entry in
    Laws.capacity_for (Option.is_some seconds) immediately projected

let displaces ~until ~without ~with_reply =
  let* limit = limit until in
  let* earlier = finish without in
  let+ later = finish with_reply in
  Laws.displaces earlier later limit
