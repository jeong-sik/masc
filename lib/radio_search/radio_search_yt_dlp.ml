module Answers = Radio_search_answers
module Json = Addon_records.Json
module Track = Radio_station.Track

let ( let* ) = Result.bind

type run = string list -> seconds:float -> (string, string) result

(* A name comes after the "--", so that yt-dlp does not take it for an option. *)
let search run ~most name =
  let videos = max 4 (min (most * 2) 12) in
  let* lines =
    run
      [ "--ignore-config"; "--no-playlist"; "--dump-json"; "--flat-playlist"; "--no-warnings"; "--";
        Printf.sprintf "ytsearch%d:%s" videos name ]
      ~seconds:12. in
  Ok (Answers.videos lines)

let describe run (place : Track.place) =
  let* lines =
    run [ "--ignore-config"; "--no-playlist"; "--dump-json"; "--skip-download"; "--no-warnings"; "--"; place.address ]
      ~seconds:10. in
  Json.of_string (Option.value (List.nth_opt (String.split_on_char '\n' lines) 0) ~default:"")
