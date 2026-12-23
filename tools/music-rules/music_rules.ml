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
  plan : Rules.lane Rules.plan;
  mutable at : Rules.lane Rules.place option;
}

let handle playing =
  let play n =
    match playing.at with
    | None -> Js.array [||]
    | Some place ->
        let pieces, next = Rules.play playing.plan (whole ~most:most_frames "frames" n) place in
        playing.at <- next;
        Js.array (Array.of_list (List.map piece pieces))
  in
  let place () =
    match playing.at with
    | None -> Js.array [||]
    | Some s ->
        Js.array
          [| lane s.Rules.on; number s.Rules.whole; number s.Rules.part |]
  in
  Js.obj
    [|
      ("play", Js.callback_with_arity 1 play);
      ("place", Js.callback_with_arity 1 place);
    |]

let start asked from =
  match
    let r = request asked in
    let from = whole "start" from in
    if Rules.request_ok longest r then
      Some { plan = Rules.plan_of r from; at = Some (Rules.opening r from) }
    else None
  with
  | Some playing -> handle playing
  | None -> refuse "the rules do not take this song"
  | exception Not_a_number name -> not_a_number name

let () =
  Js.set (Js.pure_js_expr "globalThis") (Js.string "musicRules")
    (Js.obj
       [|
         ("start", Js.callback_with_arity 2 start);
         ("read", Js.callback_with_arity 1 Sounding.read);
       |])
