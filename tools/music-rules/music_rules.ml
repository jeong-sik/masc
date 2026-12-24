(* The page's door to the proved rules. It reads numbers from JavaScript, calls
   the extracted functions, and hands their answers back. It decides nothing.
   The place in a song is here, and fonts and notes are in sounding.ml. *)

open Door
module Rules = Music_timeline_laws

(* A page has 32-bit integers. The longest song that is taken has [longest]
   frames, 6.7 hours at 44.1 kHz, and one call asks for [most_frames] at most.
   By [numbers_stay_small] every number in the rules then stays under
   [longest + most_frames + 1] or [(most_frames + 1) * full_speed], and both are
   under 2^31. *)
let longest = 1 lsl 30
let most_frames = 1 lsl 20

let whole ?(most = longest) name v = whole ~most name v

let line o name =
  let o = field o name in
  let time = Array.map (whole (name ^ ".time")) (Js.to_array (field o "time")) in
  {
    Rules.line_time = (fun i -> time.(i));
    line_count = Array.length time;
    line_end = whole (name ^ ".end") (field o "end");
  }

let request o =
  let repeat =
    if Js.to_bool (field o "repeats") then
      Some (whole "from" (field o "from"), whole "upto" (field o "upto"))
    else None
  in
  {
    Rules.song = line o "song";
    count_in = line o "countIn";
    loop = repeat;
    asked_speed = whole "speed" (field o "speed");
  }

let lane = function Rules.Count_in -> number 0 | Rules.Song -> number 1

let piece (p : Rules.lane Rules.piece) =
  Js.array
    [|
      number p.Rules.offset;
      lane p.Rules.from_lane;
      number p.Rules.first;
      number p.Rules.last;
    |]

type playing = {
  from : int;
  mutable request : Rules.request;
  mutable plan : Rules.lane Rules.plan;
  mutable at : Rules.lane Rules.place option;
}

let taken o =
  let r = request o in
  if Rules.request_ok longest r then Ok r
  else Error (refuse "the rules do not take this song")

(* Where the music is, and how many events of the song lie behind that. Nothing
   is left once the song has ended. *)
let where request from = function
  | None -> Js.array [||]
  | Some s ->
      Js.array
        [|
          lane s.Rules.on;
          number s.Rules.whole;
          number s.Rules.part;
          number (Rules.behind request from s);
        |]

(* Another song, speed or repeat for the music that plays. [place] is where that
   would go on now, and [follow] goes on there. The music can play in between. *)
let change playing o =
  match taken o with
  | Error refused -> refused
  | Ok request ->
      let plan = Rules.plan_of request playing.from in
      let there () = Option.bind playing.at (Rules.resume plan) in
      let place () = where request playing.from (there ()) in
      let follow () =
        playing.at <- there ();
        playing.request <- request;
        playing.plan <- plan;
        where request playing.from playing.at
      in
      Js.obj [| ("place", method0 place); ("follow", method0 follow) |]

let handle playing =
  let play n =
    match playing.at with
    | None -> Js.array [||]
    | Some place ->
        let pieces, next =
          Rules.play playing.plan (whole ~most:most_frames "frames" n) place
        in
        playing.at <- next;
        Js.array (Array.of_list (List.map piece pieces))
  in
  let place () = where playing.request playing.from playing.at in
  Js.obj
    [|
      ("play", method1 play);
      ("place", method0 place);
      ("change", method1 (change playing));
    |]

let start asked from =
  match
    let request = taken asked in
    (request, whole "start" from)
  with
  | Error refused, _ -> refused
  | Ok request, from ->
      handle
        {
          from;
          request;
          plan = Rules.plan_of request from;
          at = Some (Rules.opening request from);
        }
  | exception Not_a_number name -> not_a_number name

let () =
  Js.set (Js.pure_js_expr "globalThis") (Js.string "musicRules")
    (Js.obj
       [|
         ("start", method2 start);
         ("player", method1 Sounding.player);
         ("uses", method0 Sounding.uses);
       |])
