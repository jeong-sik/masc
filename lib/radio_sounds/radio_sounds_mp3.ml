open Result.Syntax

type version = Mpeg_1 | Mpeg_2 | Mpeg_2_5

type frame = {
  version : version; mono : bool; checked : bool;
  size : int; samples : int; rate : int; seconds : float;
}

let header_bytes = 4
let id3v2_bytes = 10
let id3v1_bytes = 128
let checksum_bytes = 2

(* By the numbers of the header. The first and the last number of a rate have no meaning. *)
let kbits_1 = [| 32; 40; 48; 56; 64; 80; 96; 112; 128; 160; 192; 224; 256; 320 |]
let kbits_2 = [| 8; 16; 24; 32; 40; 48; 56; 64; 80; 96; 112; 128; 144; 160 |]
let hertz = [| 44_100; 48_000; 32_000 |]

(* In MPEG 1. The other versions have half as many. *)
let samples_of_a_frame = 1152
let live_kbits = 128
let live_hertz = 44_100

let byte audio at = Char.code audio.[at]

(* [audio] may end before [at] and a word after it. *)
let has word audio at =
  at + String.length word <= String.length audio && String.equal word (String.sub audio at (String.length word))

let number audio at = Int32.to_int (String.get_int32_be audio at) land 0xFFFF_FFFF

let version = function
  | 3 -> Some Mpeg_1
  | 2 -> Some Mpeg_2
  | 0 -> Some Mpeg_2_5
  | _ -> None

let frame ~live audio at =
  if at + header_bytes > String.length audio || byte audio at <> 0xFF || byte audio (at + 1) land 0xE6 <> 0xE2 then
    Error "no MPEG frame of layer 3 where one has to begin"
  else
    let second, third = byte audio (at + 1), byte audio (at + 2) in
    let rate = (third lsr 4) - 1 and speed = (third lsr 2) land 3 and padding = (third lsr 1) land 1 in
    match version ((second lsr 3) land 3) with
    | Some version when 0 <= rate && rate < Array.length kbits_1 && speed < Array.length hertz ->
      let kbits, hertz, samples = match version with
        | Mpeg_1 -> kbits_1.(rate), hertz.(speed), samples_of_a_frame
        | Mpeg_2 -> kbits_2.(rate), hertz.(speed) / 2, 576
        | Mpeg_2_5 -> kbits_2.(rate), hertz.(speed) / 4, 576 in
      if live && not (kbits = live_kbits && hertz = live_hertz) then Error "a frame is not 44.1 kHz at 128 kbit/s"
      else
        Ok { version; mono = byte audio (at + 3) lsr 6 = 3; checked = second land 1 = 0;
             size = (samples / 8 * 1000 * kbits / hertz) + padding; samples; rate = hertz;
             seconds = float_of_int samples /. float_of_int hertz }
    | Some _ | None -> Error "a frame has an unknown version, rate or speed"

(* Where the frames begin, after a tag of ID3v2. *)
let start audio =
  if not (has "ID3" audio 0) then Ok 0
  else if String.length audio < id3v2_bytes then Error "the tag is cut off"
  else
    let sizes = List.map (byte audio) [ 6; 7; 8; 9 ] in
    if List.exists (fun part -> part land 0x80 <> 0) sizes then Error "the tag has no size"
    else
      let footer = if byte audio 3 = 4 && byte audio 5 land 0x10 <> 0 then id3v2_bytes else 0 in
      Ok (List.fold_left (fun size part -> (size lsl 7) lor part) 0 sizes + id3v2_bytes + footer)

type declared = { frames : int option; bytes : int option; padding : int option }

(* The encoder extension follows the fields selected by the four Xing
   flags. Its bytes 21..23 contain two 12-bit sample counts. The MP3
   demuxer in FFmpeg 8 recognises these three encoders. Never look past
   the info frame or interpret another encoder's private fields. *)
let padding audio ~last ~flags ~next =
  let after_toc = if flags land 4 <> 0 then next + 100 else next in
  let tag = if flags land 8 <> 0 then after_toc + 4 else after_toc in
  if flags land (lnot 15) <> 0 || tag + 24 > last
     || not (List.exists (fun name -> has name audio tag) [ "LAME"; "Lavf"; "Lavc" ]) then None
  else
    let pair = (byte audio (tag + 21) lsl 16) lor String.get_uint16_be audio (tag + 22) in
    Some ((pair lsr 12) + (pair land 0xfff))

(* Some encoders say in the first frame, which then has no sound, how much follows. *)
let declared audio at first =
  let side = match first.version, first.mono with
    | Mpeg_1, true -> 17
    | Mpeg_1, false -> 32
    | (Mpeg_2 | Mpeg_2_5), true -> 9
    | (Mpeg_2 | Mpeg_2_5), false -> 17 in
  let named at = has "Info" audio at || has "Xing" audio at in
  let plain = at + header_bytes + side in
  (* With a checksum it can come later, though not every encoder does that. *)
  let info = if first.checked && named (plain + checksum_bytes) then plain + checksum_bytes else plain in
  if not (named info) then Ok None
  else
    let last = at + first.size in
    let word at = if at + 4 > last then Error "what the file says of itself is cut off" else Ok (number audio at) in
    let* flags = word (info + 4) in
    let* frames = if flags land 1 = 0 then Ok None else Result.map Option.some (word (info + 8)) in
    let next = if Option.is_none frames then info + 8 else info + 12 in
    let+ bytes = if flags land 2 = 0 then Ok None else Result.map Option.some (word next) in
    let next = if Option.is_none bytes then next else next + 4 in
    let meant = function Some 0 | None -> None | Some count -> Some count in
    Some { frames = meant frames; bytes = meant bytes; padding = padding audio ~last ~flags ~next }

type durations = { encoded : float; gapless : float option }

let durations ~live audio =
  let length = String.length audio in
  let* start = start audio in
  let* first = frame ~live audio start in
  let rec rest at frames seconds uniform =
    if at > length then Error "the last frame is cut off"
    else if at = length || (length - at = id3v1_bytes && has "TAG" audio at) then
      Ok (at - start, frames, seconds, uniform)
    else
      let* next = frame ~live audio at in
      rest (at + next.size) (frames + 1) (seconds +. next.seconds)
        (uniform && next.rate = first.rate && next.samples = first.samples) in
  let after = start + first.size in
  if after > length then Error "the last frame is cut off"
  else
    let* declared = declared audio start first in
    let* bytes, frames, encoded, uniform = match declared with
      | None -> rest after 1 first.seconds true
      | Some _ -> rest after 0 0. true in
    let agrees said counted = Option.fold ~none:true ~some:(Int.equal counted) said in
    let said = Option.value declared ~default:{ frames = None; bytes = None; padding = None } in
    if frames = 0 || not (agrees said.frames frames && agrees said.bytes bytes) then
      Error "the file has not what it says"
    else
      let samples = frames * first.samples in
      let gapless = match said.frames, said.padding with
        | Some _, Some skip when uniform && skip < samples ->
          Some (float_of_int (samples - skip) /. float_of_int first.rate)
        | _ -> None in
      Ok { encoded; gapless }

let seconds ~live audio =
  let+ lengths = durations ~live audio in
  lengths.encoded

let fewest_frames = 2

let beginning audio ~seconds =
  let shortest = float_of_int (fewest_frames * samples_of_a_frame) /. float_of_int live_hertz in
  let enough = Float.max seconds shortest in
  let rec take at heard =
    if at >= String.length audio || heard >= enough then Ok (String.sub audio 0 (min at (String.length audio)), heard)
    else
      let* next = frame ~live:true audio at in
      take (at + next.size) (heard +. next.seconds) in
  take 0 0.
