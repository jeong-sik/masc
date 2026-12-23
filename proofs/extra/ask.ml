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
let song () =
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

let () =
  for _ = 1 to songs do
    let time, song_end = song () in
    let counted =
      if below 3 = 0 then
        let length = 1 + below 60 in
        (List.init (below 5) (fun _ -> below length) |> List.sort Int.compare, length)
      else ([], 0)
    in
    (* Some parts are empty or reach beyond the song, so some songs are refused. *)
    let from = max 0 (song_end - below 60) in
    let upto = min longest (from + below 50) in
    let repeats = below 2 = 0 in
    let speed = below 102 in
    let start = max 0 (song_end - below 80) in
    let request =
      {
        Rules.song = line (time, song_end);
        count_in = line counted;
        loop = (if repeats then Some (from, upto) else None);
        asked_speed = speed;
      }
    in
    let answers =
      if not (Rules.request_ok longest request) then "null"
      else begin
        let plan = Rules.plan_of request start in
        let rec go left place answers =
          if left = 0 then List.rev answers
          else
            let frames = below (if below 8 = 0 then 4097 else 129) in
            let pieces, next = Rules.play plan frames place in
            let pieces =
              List.map
                (fun (p : Rules.lane Rules.piece) ->
                  Printf.sprintf "[%s]"
                    (ints
                       [
                         p.Rules.offset;
                         lane p.Rules.from_lane;
                         p.Rules.first;
                         p.Rules.last;
                       ]))
                pieces
              |> String.concat ","
            in
            let where =
              match next with
              | None -> ""
              | Some s -> ints [ lane s.Rules.on; s.Rules.whole; s.Rules.part ]
            in
            let answer =
              Printf.sprintf "[%d,[%s],[%s]]" frames pieces where
            in
            match next with
            | None -> List.rev (answer :: answers)
            | Some place -> go (left - 1) place (answer :: answers)
        in
        Printf.sprintf "[%s]"
          (String.concat "," (go 12 (Rules.opening request start) []))
      end
    in
    Printf.printf
      {|{"asked":{"song":{"time":[%s],"end":%d},"countIn":{"time":[%s],"end":%d},"repeats":%b,"from":%d,"upto":%d,"speed":%d},"start":%d,"answers":%s}|}
      (ints time) song_end (ints (fst counted)) (snd counted) repeats from upto
      speed start answers;
    print_newline ()
  done
