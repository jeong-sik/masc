type t =
  | Mp3
  | Wav
  | Ogg
  | Midi
  | Mp4_audio
  | Webm_audio
  | Mp4_video
  | Webm_video
  | Quicktime

let wire_mime = function
  | Mp3 -> "audio/mpeg"
  | Wav -> "audio/wav"
  | Ogg -> "audio/ogg"
  | Midi -> "audio/midi"
  | Mp4_audio -> "audio/mp4"
  | Webm_audio -> "audio/webm"
  | Mp4_video -> "video/mp4"
  | Webm_video -> "video/webm"
  | Quicktime -> "video/quicktime"
;;

type source =
  { length : int
  ; read : pos:int -> len:int -> string
  }

(* A WebM names the codecs of its tracks within this much. *)
let head_bytes = 64 * 1024

let contains ~stop bytes needle =
  let length = String.length needle in
  let rec matches at i =
    i = length || (Char.equal bytes.[at + i] needle.[i] && matches at (i + 1))
  in
  let rec from at = at + length <= stop && (matches at 0 || from (at + 1)) in
  from 0
;;

(* --- ISO base media files: MP4, M4A, 3GP and QuickTime --- *)

let unsigned_32 bytes pos = Int32.to_int (String.get_int32_be bytes pos) land 0xffffffff

(* The boxes between two positions, each as its name and the positions its
   contents lie between. A size of 0 runs to the end, and 1 puts the size in the
   eight bytes behind the name. *)
let rec boxes source (start, stop) () =
  let room = stop - start in
  if room < 8
  then Seq.Nil
  else (
    let header = source.read ~pos:start ~len:(Int.min 16 room) in
    let size, header_bytes =
      match unsigned_32 header 0 with
      | 0 -> room, 8
      | 1 when String.length header = 16 -> Int64.to_int (String.get_int64_be header 8), 16
      | size -> size, 8
    in
    if size < header_bytes
    then Seq.Nil
    else (
      let next = start + Int.min size room in
      Seq.Cons
        ((String.sub header 4 4, (start + header_bytes, next)), boxes source (next, stop))))
;;

(* Each track says what it is at moov/trak/mdia/hdlr. The movie header comes
   behind the media unless the writer moved it, and that of a half-hour recording
   is over a megabyte, so no fixed piece of the file is sure to hold the answer.
   There is one movie header: a fragmented file goes on with thousands of other
   boxes, which are not read. *)
let has_video_track source =
  let inside name span =
    Seq.filter_map
      (fun (found, contents) -> if String.equal found name then Some contents else None)
      (boxes source span)
  in
  let is_video (start, stop) =
    stop - start >= 12 && String.equal (source.read ~pos:(start + 8) ~len:4) "vide"
  in
  inside "moov" (0, source.length)
  |> Seq.take 1
  |> Seq.concat_map (inside "trak")
  |> Seq.concat_map (inside "mdia")
  |> Seq.concat_map (inside "hdlr")
  |> Seq.exists is_video
;;

type brand =
  | Quicktime_brand
  | Video_brand
  | Either_brand  (** Sound alone, or with a picture. *)

let brand = function
  | "qt  " -> Some Quicktime_brand
  | "M4V " | "m4v " | "3gp4" | "3gp5" | "3gp6" | "3g2a" | "avc1" | "hev1" | "hvc1" ->
    Some Video_brand
  | "isom" | "iso2" | "mp41" | "mp42" | "dash" | "M4A " | "M4B " -> Some Either_brand
  | _ -> None
;;

let of_iso_media source head =
  if String.length head < 12 || not (String.equal (String.sub head 4 4) "ftyp")
  then None
  else (
    let size = unsigned_32 head 0 in
    if size < 12 || size > source.length || size mod 4 <> 0
    then None
    else (
      let at pos = brand (String.sub head pos 4) in
      let major = at 8 in
      (* Behind the major brand comes its version, then the compatible brands. *)
      let compatible = Int.max 0 ((Int.min size 128 / 4) - 4) in
      let brands = major :: List.init compatible (fun i -> at (16 + (4 * i))) in
      let has wanted = List.mem (Some wanted) brands in
      if major = Some Quicktime_brand
      then Some Quicktime
      else if has Video_brand
      then Some Mp4_video
      else if has Either_brand
      then Some (if has_video_track source then Mp4_video else Mp4_audio)
      else if has Quicktime_brand
      then Some Quicktime
      else None))
;;

(* --- The others --- *)

let of_webm head =
  let length = String.length head in
  if length < 16
     || (not (String.starts_with ~prefix:"\x1a\x45\xdf\xa3" head))
     || not (contains ~stop:(Int.min length 128) head "\x42\x82\x84webm")
  then None
  else if List.exists
            (contains ~stop:length head)
            [ "V_VP8"; "V_VP9"; "V_AV1"; "\x83\x81\x01" ]
  then Some Webm_video
  else Some Webm_audio
;;

(* Layer III and a stated bit rate. The other layers would also take a UTF-16LE
   byte order mark ([\xff\xfe]) in front of ASCII spaces. *)
let is_mp3_frame bytes =
  String.length bytes >= 4
  &&
  let byte i = Char.code bytes.[i] in
  let version = (byte 1 lsr 3) land 0x03 in
  let layer = (byte 1 lsr 1) land 0x03 in
  let bit_rate = (byte 2 lsr 4) land 0x0f in
  let sample_rate = (byte 2 lsr 2) land 0x03 in
  byte 0 = 0xff
  && byte 1 land 0xe0 = 0xe0
  && version <> 0x01
  && layer = 0x01
  && bit_rate <> 0x00
  && bit_rate <> 0x0f
  && sample_rate <> 0x03
;;

let of_source source =
  let head = source.read ~pos:0 ~len:(Int.min source.length head_bytes) in
  let starts prefix = String.starts_with ~prefix head in
  if starts "RIFF" && String.length head >= 12 && String.equal (String.sub head 8 4) "WAVE"
  then Some Wav
  else if starts "OggS"
  then Some Ogg
  else if starts "MThd"
  then Some Midi
  else (
    match of_iso_media source head with
    | Some _ as format -> format
    | None ->
      (match of_webm head with
       | Some _ as format -> format
       | None -> if starts "ID3" || is_mp3_frame head then Some Mp3 else None))
;;

let of_bytes bytes =
  of_source
    { length = String.length bytes; read = (fun ~pos ~len -> String.sub bytes pos len) }
;;
