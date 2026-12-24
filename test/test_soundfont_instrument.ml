(* An instrument that is cut out of a random SoundFont plays the same as in it. The
   rules of the page's player read both files. *)

module Font = Soundfont_reading_laws
open Alcotest

let fonts = 3000
let asked = [ (0, 0); (0, 5); (128, 0); (3, 5); (128, 25); (7, 7); (128, 9) ]
let byte file i = if i < String.length file then Some (Char.code file.[i]) else None
let read file = Font.read (byte file) (String.length file)

let cut file (bank, program) =
  Soundfont_instrument.cut ~slice:(String.sub file) ~size:(String.length file) ~bank ~program

let recordings font (bank, program) =
  match Font.preset_for font bank program with
  | None -> []
  | Some preset -> Font.recordings font preset

let samples file (font : Font.font) from till =
  String.sub file (font.sound_at + (2 * from)) (2 * (till - from))

(* What a recording plays, wherever its samples lie. *)
let turns (r : Font.recording) =
  match r.around with
  | Font.Never -> None
  | Always (from, at) -> Some ("always", from, at)
  | While_held (from, at) -> Some ("while held", from, at)

let plays file font (r : Font.recording) =
  ( samples file font r.first r.last,
    Option.map
      (fun (way, from, at) -> (way, from - r.first, at - r.first, samples file font from at))
      (turns r) )

(* Its places say already how far it was moved, and in another file it has another
   number. *)
let of_the_file = [ 0; 1; 2; 3; 4; 12; 45; 50; Font.names_recording ]

let sounds (r : Font.recording) =
  let values = List.mapi (fun i v -> if List.mem i of_the_file then 0 else v) r.values in
  { r with first = 0; last = 0; around = Font.Never; values }

let taken what = function
  | Font.Takes font -> font
  | Refuses _ -> failf "the rules refuse the file of %s" what

let test_same () =
  let heard = ref 0 and shared = ref 0 in
  for _ = 1 to fonts do
    let file = Random_font.font () in
    match read file with
    | Font.Refuses why ->
        List.iter (fun called -> check bool "refused alike" true (cut file called = Error why)) asked
    | Takes font ->
        List.iter
          (fun ((bank, program) as called) ->
            let small =
              match cut file called with Ok small -> small | Error _ -> fail "a good font is refused"
            in
            let one = taken (Printf.sprintf "%d:%d" bank program) (read small) in
            check (list (pair int int)) "only what was asked" [ called ]
              (List.map (fun (p : Font.preset) -> (p.bank, p.program)) one.presets);
            let before = recordings font called and after = recordings one called in
            check int "as many recordings" (List.length before) (List.length after);
            List.iter2
              (fun b a ->
                check bool "the same settings" true (sounds b = sounds a);
                check bool "the same samples" true (plays file font b = plays small one a))
              before after;
            (* Nothing else is sent. *)
            let used = Array.make one.sound_size 0 in
            let use from till =
              for i = from to till - 1 do
                used.(i) <- used.(i) + 1
              done
            in
            let all = List.concat_map (fun (i : Font.zones) -> i.single) one.instruments in
            check int "a header for each zone" (List.length all) (List.length one.headers);
            (* A recording that turns is read on up to where it turns, and that can lie
               behind its end. *)
            List.iter (fun (h : Font.header) -> use h.begins (max h.ends h.turns_at)) one.headers;
            check bool "no sample that nothing plays" true (Array.for_all (fun n -> n > 0) used);
            heard := !heard + List.length after;
            if Array.exists (fun n -> n > 1) used then incr shared)
          asked
  done;
  check bool "enough was compared" true (!heard > 10_000 && !shared > 1000)

(* What goes wrong while the file is read is the caller's matter. *)
exception Gone

let test_gone () =
  let slice _ _ = raise Gone in
  check_raises "it goes on to the caller" Gone (fun () ->
      ignore (Soundfont_instrument.cut ~slice ~size:10 ~bank:0 ~program:0))

let () =
  run "soundfont_instrument"
    [
      ( "cut",
        [
          test_case "it plays the same as in the whole SoundFont" `Quick test_same;
          test_case "a file that cannot be read" `Quick test_gone;
        ] );
    ]
