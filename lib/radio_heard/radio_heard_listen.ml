module Exit = Voice_transcription_exit
module Laws = Radio_heard_laws
module Podcast = Radio_heard_podcast
module Programmes = Radio_heard_programmes
module Records = Radio_heard_records

open Result.Syntax

type tools = {
  now : unit -> int;
  newest : string -> (Podcast.episode, string) result;
  sound : minutes:int -> string -> (string, string) result;
  transcribe : Voice_transcription_hints.t -> string -> (string, Exit.t * string) result;
}

let seconds_in_an_hour = 3_600

let words_of tools (programme : Programmes.programme) ~hand_over address =
  match tools.sound ~minutes:programme.minutes address with
  | Error why -> Ok (Error (Exit.Not_sent, why))
  | Ok sound ->
    let+ () = hand_over () in
    (match tools.transcribe programme.hints sound with
     | Ok words when Addon_records.Json.is_blank words -> Error (Exit.May_have_been_sent, "nobody speaks in it")
     | (Ok _ | Error _) as answered -> answered)

let podcast tools records ~chosen ~keep_hours (programme : Programmes.programme) =
  let* episode = tools.newest programme.feed in
  let key = { Records.programme = programme.id; episode = episode.guid } in
  let* known = Records.known records key in
  if not (Laws.may_start Laws.Podcast known) then Ok None
  else
    let about =
      { Records.source = Laws.Podcast; publisher = programme.publisher; title = programme.title;
        episode_title = episode.title; aired_at = episode.aired_at; page = programme.page } in
    let* () = Records.start records ~now:(tools.now ()) key about in
    let hand_over () = Records.hand_over records ~now:(tools.now ()) key in
    let* heard = words_of tools programme ~hand_over episode.sound in
    let now = tools.now () in
    let answer = Records.answer records ~now ~chosen:(chosen ()) key in
    match heard with
    | Ok words ->
      let+ () = answer (Records.Words { words; until = now + (keep_hours * seconds_in_an_hour) }) in
      Some key
    | Error (Exit.Not_sent, why) ->
      let* () = answer (Records.Not_sent why) in
      Error why
    | Error (Exit.May_have_been_sent, why) ->
      let* () = answer (Records.No_words why) in
      Error why
