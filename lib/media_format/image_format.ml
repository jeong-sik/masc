type t =
  | Png
  | Jpeg
  | Gif
  | Webp
[@@deriving enumerate]

let wire_mime = function
  | Png -> "image/png"
  | Jpeg -> "image/jpeg"
  | Gif -> "image/gif"
  | Webp -> "image/webp"
;;

let of_wire_mime mime = List.find_opt (fun t -> String.equal (wire_mime t) mime) all

let of_bytes bytes =
  let starts prefix = String.starts_with ~prefix bytes in
  if starts "\x89PNG\r\n\x1a\n"
  then Some Png
  else if starts "\xff\xd8\xff"
  then Some Jpeg
  else if starts "GIF87a" || starts "GIF89a"
  then Some Gif
  else if String.length bytes >= 12 && starts "RIFF" && String.sub bytes 8 4 = "WEBP"
  then Some Webp
  else None
;;
