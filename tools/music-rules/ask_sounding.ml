(* Prints small random fonts and what the rules do with them: whether they are
   taken, and the orders for random messages. compare_sounding.mjs asks the
   JavaScript file the same. *)

module Font = Sounder.Font

let whole_fonts = 160
let damaged_fonts = 640
let steps = 40
let state = Random.State.make [| 20261224 |]
let below n = Random.State.int state n
let one_in n = below n = 0
let among l = List.nth l (below (List.length l))

(* ---- A font ---- *)

let u16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 255))
let u32 v = u16 (v land 65535) ^ u16 (v lsr 16)

let chunk name body =
  name ^ u32 (String.length body) ^ body
  ^ if String.length body mod 2 = 1 then "\000" else ""

let chapter name chunks = chunk "LIST" (name ^ String.concat "" chunks)
let records size = String.make size '\000'
let name = records 20

(* Values at and beyond the limits of the format, and small ones. *)
let value () =
  match below 6 with
  | 0 -> below 65536
  | 1 -> among [ 0; 1; 32767; 32768; 65535 ]
  | 2 -> 65536 - 1 - below 12000
  | 3 -> below 8000
  | _ -> below 100

let ranged () =
  let low = below 100 in
  let high = if one_in 10 then below 128 else low + below (128 - low) in
  low + (256 * high)

(* What a zone says. The generator that names comes last, if there is one. *)
let settings named =
  (if one_in 2 then [ (43, ranged ()) ] else [])
  @ (if one_in 3 then [ (44, ranged ()) ] else [])
  @ List.init (below 8) (fun _ ->
        let g = below 63 in
        if List.mem g [ 41; 43; 44; 53 ] then (48, value ()) else (g, value ()))
  @ (if one_in 3 then [ (54, below 4) ] else [])
  @ (if one_in 2 then [ (57, 1 + below 2) ] else [])
  @ named

let mover () =
  let source = among [ 1282; 1415; 1419; 650; 13; 129; 0; 2; below 65536 ] in
  u16 source
  ^ u16 (among [ 48; 17; 6; 8; below 70 ])
  ^ u16 (value ())
  ^ u16 (among [ 0; 0; 129 ])
  ^ u16 (among [ 0; 0; 2 ])

let zone named = (settings named, List.init (if one_in 3 then below 4 else 0) (fun _ -> mover ()))

(* Zones for each thing, and the tables that hold them. *)
let zones names things =
  let own = List.init (1 + below 3) (fun _ -> zone [ (names, below things) ]) in
  (if one_in 2 then [ zone [] ] else []) @ own @ if one_in 8 then [ zone [] ] else []

let tables letter each =
  let all = List.concat each in
  let count f = List.fold_left (fun (at, l) z -> (at + List.length (f z), at :: l)) (0, []) all in
  let gens, gen_starts = count fst and mods, mod_starts = count snd in
  let bags =
    List.map2 (fun g m -> u16 g ^ u16 m) (List.rev (gens :: gen_starts)) (List.rev (mods :: mod_starts))
  in
  [
    chunk (letter ^ "bag") (String.concat "" bags);
    chunk (letter ^ "mod") (String.concat "" (List.concat_map snd all) ^ records 10);
    chunk (letter ^ "gen")
      (String.concat "" (List.concat_map (fun (s, _) -> List.map (fun (g, v) -> u16 g ^ u16 v) s) all)
      ^ records 4);
  ]

(* Where the zones of each thing begin, and where the last ones end. *)
let starts each =
  let at, l = List.fold_left (fun (at, l) z -> (at + List.length z, at :: l)) (0, []) each in
  List.rev (at :: l)

let font () =
  let samples = 40 + below 60 in
  let recordings = 1 + below 3 in
  let place () = if one_in 12 then below 200 else below (samples + 1) in
  let header _ =
    let a = place () and b = place () and c = place () and d = place () in
    let in_order = List.sort Int.compare [ a; b; c; d ] in
    let a, c, d, b =
      match in_order with
      | [ w; x; y; z ] when not (one_in 6) -> (w, x, y, z)
      | _ -> (a, c, d, b)
    in
    name ^ u32 a ^ u32 b ^ u32 c ^ u32 d
    ^ u32 (among [ 44100; 22050; 8000; 48000; if one_in 6 then 0 else 32000 ])
    ^ String.make 1 (Char.chr (below 128))
    ^ String.make 1 (Char.chr (below 256))
    ^ u16 0
    ^ u16 (if one_in 60 then 17 else 1)
  in
  let instruments = List.init (1 + below 3) (fun _ -> zones 53 recordings) in
  let called = [ (0, 0); (0, 5); (128, 0); (3, 5); (128, 25) ] in
  let called = List.filteri (fun i _ -> i = 0 || one_in 2) called in
  let presets = List.map (fun _ -> zones 41 (List.length instruments)) called in
  let inst = List.map (fun at -> name ^ u16 at) (starts instruments) in
  let phdr =
    List.map2
      (fun (bank, program) at -> name ^ u16 program ^ u16 bank ^ u16 at ^ records 12)
      (called @ [ (0, 0) ])
      (starts presets)
  in
  let body =
    "sfbk"
    ^ chapter "INFO" [ chunk "ifil" (u16 2 ^ u16 4) ]
    ^ chapter "sdta" [ chunk "smpl" (records (2 * samples)) ]
    ^ chapter "pdta"
        ([ chunk "phdr" (String.concat "" phdr) ]
        @ tables "p" presets
        @ [ chunk "inst" (String.concat "" inst) ]
        @ tables "i" instruments
        @ [ chunk "shdr" (String.concat "" (List.init recordings header) ^ records 46) ])
  in
  chunk "RIFF" body

let damage font =
  let size = String.length font in
  if one_in 3 then String.sub font 0 (below size)
  else
    let bytes = Bytes.of_string font in
    for _ = 0 to below 3 do
      Bytes.set bytes (below size) (Char.chr (if one_in 2 then below 256 else below 4))
    done;
    Bytes.to_string bytes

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
