let be16 bytes offset =
  (Char.code bytes.[offset] lsl 8) lor Char.code bytes.[offset + 1]
;;

let le16 bytes offset =
  Char.code bytes.[offset] lor (Char.code bytes.[offset + 1] lsl 8)
;;

let le24 bytes offset =
  Char.code bytes.[offset]
  lor (Char.code bytes.[offset + 1] lsl 8)
  lor (Char.code bytes.[offset + 2] lsl 16)
;;

let le32 bytes offset =
  Char.code bytes.[offset]
  lor (Char.code bytes.[offset + 1] lsl 8)
  lor (Char.code bytes.[offset + 2] lsl 16)
  lor (Char.code bytes.[offset + 3] lsl 24)
;;

(* Markers follow SOI in order, every non-standalone segment carries its own
   length, and every SOF carries the frame size. The walk stops at the first
   SOF, since encoders emit one, and at SOS, after which none comes. *)
let sof_marker code =
  code >= 0xc0 && code <= 0xcf && code <> 0xc4 && code <> 0xc8 && code <> 0xcc
;;

let rec jpeg_walk bytes offset =
  let length = String.length bytes in
  if offset + 4 > length || Char.code bytes.[offset] <> 0xff
  then None
  else (
    let code = Char.code bytes.[offset + 1] in
    (* Any number of 0xff bytes may fill the space before a marker. *)
    if code = 0xff
    then jpeg_walk bytes (offset + 1)
    else if code = 0x01 || (code >= 0xd0 && code <= 0xd7)
    then jpeg_walk bytes (offset + 2)
    else if sof_marker code
    then
      if offset + 9 > length
      then None
      else (
        let w = be16 bytes (offset + 7) in
        let h = be16 bytes (offset + 5) in
        if w > 0 && h > 0 then Some (w, h) else None)
    else if code = 0xda
    then None
    else (
      let segment = be16 bytes (offset + 2) in
      (* A segment shorter than its own length word would keep the walk on
         the same offset. *)
      if segment <= 1 then None else jpeg_walk bytes (offset + 2 + segment)))
;;

let jpeg_dimensions bytes = jpeg_walk bytes 2

(* The logical screen size sits right after the 6-byte versioned header. *)
let gif_dimensions bytes =
  if String.length bytes >= 10
  then (
    let w = le16 bytes 6 in
    let h = le16 bytes 8 in
    if w > 0 && h > 0 then Some (w, h) else None)
  else None
;;

let webp_dimensions bytes =
  let len = String.length bytes in
  if len >= 20
     && String.sub bytes 0 4 = "RIFF"
     && String.sub bytes 8 4 = "WEBP"
  then (
    let fourcc = String.sub bytes 12 4 in
    if String.equal fourcc "VP8 "
    then
      if len >= 30
         && Char.code bytes.[23] = 0x9d
         && Char.code bytes.[24] = 0x01
         && Char.code bytes.[25] = 0x2a
      then (
        let w = le16 bytes 26 land 0x3fff in
        let h = le16 bytes 28 land 0x3fff in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else if String.equal fourcc "VP8L"
    then
      if len >= 25 && Char.code bytes.[20] = 0x2f
      then (
        let b = le32 bytes 21 in
        let w = 1 + (b land 0x3fff) in
        let h = 1 + ((b lsr 14) land 0x3fff) in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else if String.equal fourcc "VP8X"
    then
      if len >= 30
      then (
        let w = 1 + le24 bytes 24 in
        let h = 1 + le24 bytes 27 in
        if w > 0 && h > 0 then Some (w, h) else None)
      else None
    else None)
  else None
;;

let dimensions bytes =
  match Image_format.of_bytes bytes with
  | Some Image_format.Png -> Rgb_png.header_dimensions bytes
  | Some Image_format.Jpeg -> jpeg_dimensions bytes
  | Some Image_format.Gif -> gif_dimensions bytes
  | Some Image_format.Webp -> webp_dimensions bytes
  | None -> None
;;
