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

let song_seconds (song : Copy.song) =
  if song.recording.seconds <= 0 then Error "The song needs a positive duration"
  else Ok (float_of_int song.recording.seconds)

let fits ~until ~tick need stop =
  let* ends = finish stop in
  match need with
  | Finish deadline ->
    let+ deadline = limit deadline in
    Laws.by_deadline ends until && Laws.by_deadline ends deadline
  | Conversation ->
    let+ next = finish (stop +. tick) in
    Laws.room_to_speak next ends until
  | Introduction { song; requested } ->
    let* length = song_seconds song in
    let* next = finish (stop +. tick) in
    let* heard = if requested then finish (stop +. length) else Ok ends in
    let* promised = match song.offer with
      | None -> Ok true
      | Some offer ->
        let* deadline = Instant.exact "end of selection" (float_of_int offer.deadline) in
        let+ last = finish (stop +. tick +. length) in
        Laws.by_deadline last (Some deadline) in
    Ok (promised && Laws.room_to_speak next heard until)

let check ~now ~start ~until ~tick ~seconds need =
  let* at = Instant.exact "recording clock" now in
  let* entry = Instant.exact "recording start" start in
  let* _ = Instant.duration "clock tick" tick in
  let* until = limit until in
  if entry < at then Error "The projected recording starts in the past"
  else
    let* length = match seconds with
      | None -> Ok minimum
      | Some actual ->
        let+ _ = Instant.duration "measured voice" actual in
        duration actual in
    let* immediately = fits ~until ~tick need (now +. length) in
    let+ projected = fits ~until ~tick need (start +. length) in
    Laws.capacity_for (Option.is_some seconds) immediately projected

let displaces ~until ~without ~with_reply =
  let* limit = limit until in
  let* earlier = finish without in
  let+ later = finish with_reply in
  Laws.displaces earlier later limit
