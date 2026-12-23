(* The page's door to the proved rules. It reads numbers from JavaScript, calls
   the extracted functions, and hands their answers back. It decides nothing. *)

module Js = Jsoo_runtime.Js
module Rules = Music_timeline_laws

(* Frames of the longest song that is taken: 6.7 hours at 44.1 kHz. Far enough
   under 2^31 that no sum in the rules leaves a 32-bit integer. *)
let longest = 1 lsl 30

exception Not_a_number of string

let field o name = Js.get o (Js.string name)

let whole name v =
  let f = Js.float_of_number v in
  if Float.is_integer f && f >= 0. && f <= float_of_int longest then
    int_of_float f
  else raise (Not_a_number name)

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

let number n = Js.number_of_float (float_of_int n)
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

let refuse reason = Js.obj [| ("refused", Js.string reason) |]

let handle playing =
  let play n =
    match playing.at with
    | None -> Js.array [||]
    | Some place ->
        let pieces, next = Rules.play playing.plan (whole "frames" n) place in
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
  | exception Not_a_number name -> refuse (name ^ " is not a whole number in range")

let () =
  Js.set (Js.pure_js_expr "globalThis") (Js.string "musicRules")
    (Js.obj [| ("start", Js.callback_with_arity 2 start) |])
