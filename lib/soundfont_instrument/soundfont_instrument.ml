module Font = Soundfont_reading_laws

(* ---- Reading ---- *)

let block_size = 1 lsl 16

(* The rules ask for single bytes. All tables of a font lie together, so that
   takes a few blocks of the file. *)
let bytes_of slice size =
  let blocks = Array.make ((size + block_size - 1) / block_size) None in
  let block n =
    match blocks.(n) with
    | Some bytes -> bytes
    | None ->
        let at = n * block_size in
        let bytes = slice at (min block_size (size - at)) in
        blocks.(n) <- Some bytes;
        bytes
  in
  fun i ->
    if i < size then Some (Char.code (block (i / block_size)).[i mod block_size]) else None

(* ---- What an instrument plays ---- *)

let anything = { Font.settings = []; movers = [] }

(* The zones of an instrument that can sound, each with its header and with the
   recording that the rules find there. *)
let sounding (font : Font.font) headers (instrument : Font.zones) =
  List.filter_map
    (fun (which, zone) ->
      if which >= Array.length headers then None
      else
        let header = headers.(which) in
        let whole = Font.with_all instrument.for_all zone in
        match Font.recording_of font.sound_size header whole anything with
        | [] -> None
        | recording :: _ -> Some (zone, header, recording))
    instrument.single

let turns (r : Font.recording) =
  match r.around with
  | Font.Never -> None
  | Always (from, at) | While_held (from, at) -> Some (from, at)

(* All samples that a recording can play. The part that turns can begin before the
   recording and end behind it. *)
let reach (r : Font.recording) =
  match turns r with
  | Some (from, at) -> (min r.first from, max r.last at)
  | None -> (r.first, r.last)

(* Samples from [from] up to [till], which begin at [put] in the new file. *)
type piece = { from : int; till : int; put : int }

(* Recordings share samples, so pieces that meet are one. *)
let pieces recordings =
  let spans = List.map reach recordings |> List.sort compare in
  let joined =
    List.fold_left
      (fun joined (from, till) ->
        match joined with
        | (first, last) :: rest when from <= last -> (first, max last till) :: rest
        | _ -> (from, till) :: joined)
      [] spans
  in
  List.fold_left
    (fun (put, all) (from, till) -> (put + till - from, { from; till; put } :: all))
    (0, []) (List.rev joined)

let moved pieces at =
  let piece = List.find (fun p -> p.from <= at && at <= p.till) pieces in
  at - piece.from + piece.put

(* ---- Writing ---- *)

let u16 b v = Buffer.add_uint16_le b (v land 0xffff)
let u32 b v = Buffer.add_int32_le b (Int32.of_int v)
let zeros b n = Buffer.add_string b (String.make n '\000')

let written write =
  let b = Buffer.create 4096 in
  write b;
  Buffer.contents b

let chunk b name body =
  Buffer.add_string b name;
  u32 b (String.length body);
  Buffer.add_string b body;
  if String.length body mod 2 = 1 then zeros b 1

let chapter name chunks =
  written (fun b ->
      chunk b "LIST"
        (written (fun b ->
             Buffer.add_string b name;
             List.iter (fun (name, body) -> chunk b name body) chunks)))

(* Every table ends with a record that only says where the last one ends. *)

let zone_tables letter things =
  let zones = List.concat things in
  let bags =
    written (fun b ->
        let ends =
          List.fold_left
            (fun (settings, movers) (z : Font.zone) ->
              u16 b settings;
              u16 b movers;
              (settings + List.length z.settings, movers + List.length z.movers))
            (0, 0) zones
        in
        u16 b (fst ends);
        u16 b (snd ends))
  in
  let mover b (m : Font.mover) =
    List.iter (u16 b) [ m.source; m.target; m.amount; m.scaled_by; m.transform ]
  in
  let setting b (which, value) =
    u16 b which;
    u16 b value
  in
  let movers =
    written (fun b ->
        List.iter (fun (z : Font.zone) -> List.iter (mover b) z.movers) zones;
        zeros b 10)
  in
  let settings =
    written (fun b ->
        List.iter (fun (z : Font.zone) -> List.iter (setting b) z.settings) zones;
        zeros b 4)
  in
  [ (letter ^ "bag", bags); (letter ^ "mod", movers); (letter ^ "gen", settings) ]

let no_name b = zeros b 20

let instrument_table instruments =
  written (fun b ->
      let last =
        List.fold_left
          (fun at zones ->
            no_name b;
            u16 b at;
            at + List.length zones)
          0 instruments
      in
      no_name b;
      u16 b last)

let preset_table bank program zones =
  let record b bank program at =
    no_name b;
    List.iter (u16 b) [ program; bank; at ];
    zeros b 12
  in
  written (fun b ->
      record b bank program 0;
      record b 0 0 (List.length zones))

let header b pieces ((h : Font.header), (r : Font.recording)) =
  let begins, ends = reach r in
  (* What names no samples does not turn. *)
  let from, at = Option.value (turns r) ~default:(begins, begins) in
  no_name b;
  List.iter (fun at -> u32 b (moved pieces at)) [ begins; ends; from; at ];
  u32 b h.speed;
  Buffer.add_uint8 b h.root;
  Buffer.add_int8 b h.tuning;
  u16 b 0;
  u16 b h.kind

(* ---- One instrument ---- *)

(* The new headers say where a recording turns, and with [reach] where it lies. *)
let offsets =
  Font.
    [
      start_fine; start_coarse; end_fine; end_coarse;
      turn_from_fine; turn_from_coarse; turn_at_fine; turn_at_coarse;
    ]

let without_offsets (z : Font.zone) =
  { z with settings = List.filter (fun (which, _) -> not (List.mem which offsets)) z.settings }

(* How far a place is moved, as a zone says it: in steps of 32,768 samples and
   what is left. *)
let coarse_bits = 15

let by fine coarse samples =
  if samples = 0 then []
  else [ (fine, samples land ((1 lsl coarse_bits) - 1)); (coarse, samples asr coarse_bits) ]

(* The zone says where in its samples a recording begins and ends. The setting that
   names the recording stays the last. *)
let within_reach (r : Font.recording) (z : Font.zone) =
  let begins, ends = reach r in
  let moves =
    by Font.start_fine Font.start_coarse (r.first - begins)
    @ by Font.end_fine Font.end_coarse (r.last - ends)
  in
  let put ((which, _) as setting) =
    if which = Font.names_recording then moves @ [ setting ] else [ setting ]
  in
  { z with settings = List.concat_map put z.settings }

(* The zone names another thing now. *)
let naming names index (z : Font.zone) =
  let name (which, value) = (which, if which = names then index else value) in
  { z with settings = List.map name z.settings }

let index_of thing things =
  let rec look n = function
    | [] -> invalid_arg "a zone names an instrument that was not taken"
    | other :: rest -> if other = thing then n else look (n + 1) rest
  in
  look 0 things

let of_font (font : Font.font) slice bank program =
  let for_all, single =
    match Font.preset_for font bank program with
    | None -> ([], [])
    | Some preset -> (preset.parts.for_all, preset.parts.single)
  in
  let called = List.sort_uniq Int.compare (List.map fst single) in
  let preset_zones =
    for_all
    @ List.map (fun (i, z) -> naming Font.names_instrument (index_of i called) z) single
  in
  let headers = Array.of_list font.headers and instruments = Array.of_list font.instruments in
  let taken = List.map (fun i -> (instruments.(i), sounding font headers instruments.(i))) called in
  let recordings = List.concat_map snd taken in
  let _, instrument_zones =
    List.fold_left_map
      (fun first ((instrument : Font.zones), zones) ->
        let single =
          List.mapi
            (fun i (z, _, r) ->
              naming Font.names_recording (first + i) (within_reach r (without_offsets z)))
            zones
        in
        (first + List.length zones, List.map without_offsets instrument.for_all @ single))
      0 taken
  in
  let samples, pieces = pieces (List.map (fun (_, _, r) -> r) recordings) in
  let headers =
    written (fun b ->
        List.iter (fun (_, h, r) -> header b pieces (h, r)) recordings;
        zeros b 46)
  in
  let about = chapter "INFO" [ ("ifil", written (fun b -> List.iter (u16 b) [ 2; 4 ])) ] in
  let tables =
    chapter "pdta"
      ((("phdr", preset_table bank program preset_zones) :: zone_tables "p" [ preset_zones ])
      @ (("inst", instrument_table instrument_zones) :: zone_tables "i" instrument_zones)
      @ [ ("shdr", headers) ])
  in
  let sound = 2 * samples in
  let size = 4 + String.length about + 20 + sound + String.length tables in
  let b = Buffer.create (size + 8) in
  let head name size =
    Buffer.add_string b name;
    u32 b size
  in
  head "RIFF" size;
  Buffer.add_string b "sfbk";
  Buffer.add_string b about;
  head "LIST" (sound + 12);
  Buffer.add_string b "sdta";
  head "smpl" sound;
  List.iter
    (fun p -> Buffer.add_string b (slice (font.sound_at + (2 * p.from)) (2 * (p.till - p.from))))
    (List.rev pieces);
  Buffer.add_string b tables;
  Buffer.contents b

let cut ~slice ~size ~bank ~program =
  match Font.read (bytes_of slice size) size with
  | Font.Takes font -> Ok (of_font font slice bank program)
  | Refuses why -> Error why
