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

let span actual =
  let+ measured = Instant.duration "measured piece" actual in
  Int.max (Instant.parts minimum) measured

let within_offer (song : Copy.song) ~tick ~finish =
  match song.offer with
  | None -> Ok true
  | Some offer ->
    let* deadline = Instant.exact "end of selection" (float_of_int offer.deadline) in
    let+ last = Instant.advance finish tick in
    Laws.by_deadline last (Some deadline)

let song_fits (song : Copy.song) ~requested ~start ~finish ~until ~tick =
  let* tick = Instant.duration "clock tick" tick in
  let+ promised = within_offer song ~tick ~finish in
  promised && Laws.song_fits requested start finish until

let fits ~until ~tick need ends =
  match need with
  | Finish deadline ->
    let+ deadline = limit deadline in
    Laws.by_deadline ends until && Laws.by_deadline ends deadline
  | Conversation ->
    let+ next = Instant.advance ends tick in
    Laws.room_to_speak next ends until
  | Introduction { song; requested } ->
    let* length = Instant.duration "song" (float_of_int song.recording.seconds) in
    let* next = Instant.advance ends tick in
    let* finish = Instant.advance ends length in
    let+ promised = within_offer song ~tick ~finish in
    promised && Laws.room_to_speak next (if requested then finish else ends) until

let at_position ~now ~start ~until ~tick ~seconds need =
  let* tick = Instant.duration "clock tick" tick in
  if Option.fold ~none:false ~some:(fun t -> t < 0) until then Error "Invalid programme deadline"
  else if now < 0 || start < now then Error "The projected recording starts in the past"
  else
    let* length = match seconds with
      | None -> Ok (Instant.parts minimum)
      | Some actual -> span actual in
    let fits_at at = Result.bind (Instant.advance at length) (fits ~until ~tick need) in
    let* immediately = fits_at now in
    let+ projected = fits_at start in
    Laws.capacity_for (Option.is_some seconds) immediately projected

let check ~now ~start ~until ~tick ~seconds need =
  let* now = Instant.exact "recording clock" now in
  let* start = Instant.exact "recording start" start in
  let* until = limit until in
  at_position ~now ~start ~until ~tick ~seconds need

let displaces ~until ~without ~with_reply =
  let* limit = limit until in
  let* earlier = finish without in
  let+ later = finish with_reply in
  Laws.displaces earlier later limit
