let byte_count = 16

(* RFC 9562 §5.4: version 4 in the high nibble of byte 6, variant 10 in the
   two high bits of byte 8. *)
let of_random_bytes bytes =
  if String.length bytes <> byte_count then invalid_arg "Request_id.of_random_bytes: not 16 bytes";
  let byte index =
    let value = Char.code bytes.[index] in
    if index = 6 then (value land 0x0f) lor 0x40 else if index = 8 then (value land 0x3f) lor 0x80 else value
  in
  let hex first last = String.concat "" (List.init (last - first + 1) (fun offset -> Printf.sprintf "%02x" (byte (first + offset)))) in
  String.concat "-" [ hex 0 3; hex 4 5; hex 6 7; hex 8 9; hex 10 15 ]

let make source = of_random_bytes (Eio.Buf_read.take byte_count (Eio.Buf_read.of_flow ~max_size:byte_count source))
