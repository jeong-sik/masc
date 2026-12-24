(* Prints small random fonts and what the rules do with them: whether they are
   taken, and the orders for random messages. compare_sounding.mjs asks the
   JavaScript file the same. *)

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

let hear player = function
  | [ port; status; first; second ] -> Sounder.hear player port status first second
  | _ -> assert false

let hear_silently state = function
  | [ port; status; first; second ] -> Sounder.hear_silently state port status first second
  | _ -> assert false

let step player =
  match below 40 with
  | 0 -> ({|"stop"|}, Sounder.stop player)
  | 1 | 2 | 3 | 4 | 5 | 6 ->
      let frames = among [ 0; 64; 128; below 5000; below 400000 ] in
      (Printf.sprintf {|"pass",%d|} frames, Sounder.pass player frames)
  | 7 | 8 ->
      let messages = List.init (below 12) (fun _ -> message ()) in
      let sounding = one_in 2 in
      let moment = List.fold_left hear_silently Sounder.Notes.silence messages in
      let moment = if sounding then moment else Sounder.Notes.without_notes moment in
      ( Printf.sprintf {|"takeUp",[%s],%b|} (String.concat "," (List.map ints messages)) sounding,
        Sounder.take_up player moment )
  | 9 ->
      let bank = among [ 0; 3; 128 ] and program = among [ 0; 5; 25 ] in
      (Printf.sprintf {|"prepare",%d,%d|} bank program, Sounder.prepare player bank program)
  | _ ->
      let m = message () in
      (Printf.sprintf {|"hear",%s|} (ints m), hear player m)

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

let answers bytes steps =
  let byte i = if i < String.length bytes then Some (Char.code bytes.[i]) else None in
  match Sounder.read byte (String.length bytes) with
  | Error why -> Printf.sprintf {|"refused":"%s"|} why
  | Ok font ->
      let rate = among [ 8000; 44100; 48000; 96000 ] in
      let player = Sounder.make font rate in
      let asked =
        List.init steps (fun _ ->
            let what, orders = step player in
            Printf.sprintf "[%s,%s]" what (ints orders))
      in
      Printf.sprintf {|"soundAt":%d,"soundSize":%d,"rate":%d,"steps":[%s]|} font.sound_at
        font.sound_size rate (String.concat "," asked)

let () =
  for i = 1 to whole_fonts + damaged_fonts do
    let whole = i <= whole_fonts in
    let bytes = if whole then font () else damage (font ()) in
    Printf.printf {|{"whole":%b,"font":"%s",%s}|} whole (hex bytes)
      (answers bytes (if whole then steps else 6));
    print_newline ()
  done
