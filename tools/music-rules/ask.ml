(* Prints random songs, one per line, with what the extracted functions answer.
   compare.mjs asks the JavaScript file the same. *)

module Rules = Music_timeline_laws

let longest = 1 lsl 30
let songs = 4000
let state = Random.State.make [| 20261223 |]
let below n = Random.State.int state n
let ints values = String.concat "," (List.map string_of_int values)

(* Short songs meet every edge often. One in four lies at the far end, where the
   numbers are largest. *)
let random_song () =
  let far = below 4 = 0 in
  let length = 1 + below (if below 2 = 0 then 40 else 5000) in
  let start = if far then longest - length - below 3 else 0 in
  let time =
    List.init (below 12) (fun _ -> start + below length)
    |> List.sort Int.compare
  in
  (time, start + length)

let line (time, line_end) =
  let time = Array.of_list time in
  {
    Rules.line_time = (fun i -> time.(i));
    line_count = Array.length time;
    line_end;
  }

let lane = function Rules.Count_in -> 0 | Rules.Song -> 1

let line_json (time, line_end) =
  Printf.sprintf {|{"time":[%s],"end":%d}|} (ints time) line_end

(* How a song is played, and the same for JavaScript. Some parts are empty or
   reach beyond the song, so some songs are refused. *)
let request ((_, song_end) as song) =
  let counted =
    if below 3 = 0 then
      let length = 1 + below 60 in
      (List.init (below 5) (fun _ -> below length) |> List.sort Int.compare, length)
    else ([], 0)
  in
  let from = max 0 (song_end - below 60) in
  let upto = min longest (from + below 50) in
  let repeats = below 2 = 0 in
  let speed = below 102 in
  ( {
      Rules.song = line song;
      count_in = line counted;
      loop = (if repeats then Some (from, upto) else None);
      asked_speed = speed;
    },
    Printf.sprintf
      {|{"song":%s,"countIn":%s,"repeats":%b,"from":%d,"upto":%d,"speed":%d}|}
      (line_json song) (line_json counted) repeats from upto speed )

let place request start = function
  | None -> "[]"
  | Some s ->
      Printf.sprintf "[%s]"
        (ints
           [
             lane s.Rules.on;
             s.Rules.whole;
             s.Rules.part;
             Rules.behind request start s;
           ])

let piece (p : Rules.lane Rules.piece) =
  Printf.sprintf "[%s]"
    (ints [ p.Rules.offset; lane p.Rules.from_lane; p.Rules.first; p.Rules.last ])

(* The song that plays, and at times another one in its place: the same with
   other events near its end, or one that ends before the place. *)
let rec go left song start asked at answers =
  match at with
  | Some s when left > 0 ->
      if below 4 = 0 then
        let _, song_end = song in
        let other =
          if below 3 = 0 then random_song ()
          else
            let first = max 0 (song_end - 60) in
            (List.init (below 12) (fun _ -> first + below (song_end - first))
             |> List.sort Int.compare,
              song_end )
        in
        let next, json = request other in
        if Rules.request_ok longest next then
          let at = Rules.resume (Rules.plan_of next start) s in
          let answer = Printf.sprintf {|{"asked":%s,"place":%s}|} json (place next start at) in
          go (left - 1) other start next at (answer :: answers)
        else
          let answer = Printf.sprintf {|{"asked":%s,"place":null}|} json in
          go (left - 1) song start asked at (answer :: answers)
      else
        let frames = below (if below 8 = 0 then 4097 else 129) in
        let pieces, at = Rules.play (Rules.plan_of asked start) frames s in
        let answer =
          Printf.sprintf "[%d,[%s],%s]" frames
            (String.concat "," (List.map piece pieces))
            (place asked start at)
        in
        go (left - 1) song start asked at (answer :: answers)
  | _ -> List.rev answers

let () =
  for _ = 1 to songs do
    let song = random_song () in
    let asked, json = request song in
    let start = max 0 (snd song - below 80) in
    let answers =
      if Rules.request_ok longest asked then
        let at = Some (Rules.opening asked start) in
        Printf.sprintf "[%s]" (String.concat "," (go 16 song start asked at []))
      else "null"
    in
    Printf.printf {|{"asked":%s,"start":%d,"answers":%s}|} json start answers;
    print_newline ()
  done
