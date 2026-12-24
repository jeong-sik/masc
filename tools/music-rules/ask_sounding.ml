(* Prints small random fonts and what the rules do with them: whether they are
   taken, and the orders for random messages. compare_sounding.mjs asks the
   JavaScript file the same. *)

module Font = Sounder.Font

let whole_fonts = 160
let damaged_fonts = 640
let steps = 40
open Random_font

(* ---- What is asked of it ---- *)

let message () =
  let port = if one_in 6 then 1 else 0 in
  let channel = among [ 0; 0; 1; 9 ] in
  let key = if one_in 4 then below 128 else 40 + below 20 in
  let kind, first, second =
    match below 16 with
    | 0 | 1 | 2 | 3 | 4 | 5 -> (9, key, below 128)
    | 6 | 7 | 8 -> (8, key, 64)
    | 9 -> (11, 64, below 128)
    | 10 -> (11, among [ 100; 101; 6; 38; 98; 99 ], among [ 0; 0; 1; 2; below 128 ])
    | 11 -> (11, among [ 0; 1; 7; 10; 11; 120; 121; 123 ], below 128)
    | 12 -> (12, among [ 0; 5; 25; below 128 ], 0)
    | 13 -> (14, below 128, below 128)
    | 14 -> (13, below 128, 0)
    | _ -> (below 16, below 128, below 128)
  in
  [ port; (kind * 16) + channel; first; second ]

let ints l = "[" ^ String.concat "," (List.map string_of_int l) ^ "]"

let messages () = List.init (below 12) (fun _ -> message ())

let told f = function
  | [ port; status; first; second ] -> f port status first second
  | _ -> assert false

(* A question for JavaScript, with its answer. *)
let asked what orders = Printf.sprintf "[%s,%s]" what (ints orders)

let prepare (player : Sounder.t) font bank program =
  let sound = below 4 in
  let first = Hashtbl.length player.recordings in
  let orders =
    List.concat_map (fun step -> step ()) (Sounder.prepare player font sound bank program)
  in
  (* One by one they are the same as all at once. *)
  let whole =
    match Font.preset_for font bank program with
    | None -> []
    | Some preset -> Font.numbered first (Font.recordings font preset)
  in
  assert (Hashtbl.find player.presets (bank, program) = whole);
  assert (List.concat_map (Sounder.learn sound) whole = orders);
  asked (Printf.sprintf {|"prepare",%d,%d,%d|} sound bank program) orders

(* The first note of an instrument that is not there is refused. It is asked
   again once the instrument is prepared. *)
let rec hear player font m =
  match told (Sounder.hear player) m with
  | orders -> [ asked (Printf.sprintf {|"hear",%s|} (ints m)) orders ]
  | exception Sounder.Not_prepared (bank, program) ->
      let refused = asked (Printf.sprintf {|"lacks",%s|} (ints m)) [ bank; program ] in
      let there = prepare player font bank program in
      refused :: there :: hear player font m

let step player font =
  match below 40 with
  | 0 when one_in 2 -> [ asked {|"stop"|} (Sounder.stop player) ]
  | 0 -> [ asked {|"release"|} (Sounder.release player) ]
  | 1 | 2 | 3 | 4 | 5 | 6 ->
      let frames = among [ 0; 64; 128; below 5000; below 400000 ] in
      [ asked (Printf.sprintf {|"pass",%d|} frames) (Sounder.pass player frames) ]
  | 7 | 8 ->
      let messages = messages () in
      let sounding = one_in 2 in
      let hear state = told (Sounder.hear_silently state) in
      let moment = List.fold_left hear Sounder.Notes.silence messages in
      let moment = if sounding then moment else Sounder.Notes.without_notes moment in
      let what =
        Printf.sprintf {|"takeUp",[%s],%b|}
          (String.concat "," (List.map ints messages))
          sounding
      in
      [ asked what (Sounder.take_up player moment) ]
  | 9 -> [ prepare player font (among [ 0; 3; 128 ]) (among [ 0; 5; 25 ]) ]
  | 10 ->
      let messages = messages () @ messages () in
      let seen = Hashtbl.create 4 in
      let _ =
        List.fold_left
          (fun state -> told (Sounder.uses seen state))
          Sounder.Notes.silence messages
      in
      let all = Hashtbl.fold (fun (bank, program) () l -> [ bank; program ] :: l) seen [] in
      [
        Printf.sprintf {|["uses",[%s],[%s]]|}
          (String.concat "," (List.map ints messages))
          (String.concat "," (List.map ints (List.sort compare all)));
      ]
  | _ -> hear player font (message ())

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

let answers bytes steps =
  let byte i = if i < String.length bytes then Some (Char.code bytes.[i]) else None in
  match Sounder.read byte (String.length bytes) with
  | Error why -> Printf.sprintf {|"refused":"%s"|} why
  | Ok font ->
      let rate = among [ 8000; 44100; 48000; 96000 ] in
      let player = Sounder.make rate in
      let steps = List.concat (List.init steps (fun _ -> step player font)) in
      Printf.sprintf {|"soundAt":%d,"soundSize":%d,"rate":%d,"steps":[%s]|} font.sound_at
        font.sound_size rate (String.concat "," steps)

let () =
  for i = 1 to whole_fonts + damaged_fonts do
    let whole = i <= whole_fonts in
    let bytes = if whole then font () else damage (font ()) in
    Printf.printf {|{"whole":%b,"font":"%s",%s}|} whole (hex bytes)
      (answers bytes (if whole then steps else 6));
    print_newline ()
  done
