(* See the interface. *)

let is_line_break uchar =
  match Uchar.to_int uchar with
  | 0x0A | 0x0B | 0x0C | 0x0D | 0x85 | 0x2028 | 0x2029 -> true
  | _ -> false
;;

let replace ~replacement text =
  let length = String.length text in
  let buffer = Buffer.create length in
  let rec scan index =
    if index < length then (
      let decoded = String.get_utf_8_uchar text index in
      let width = Uchar.utf_decode_length decoded in
      let crlf = text.[index] = '\r' && index + 1 < length && text.[index + 1] = '\n' in
      if not crlf then (
        if Uchar.utf_decode_is_valid decoded && is_line_break (Uchar.utf_decode_uchar decoded)
        then Buffer.add_string buffer replacement
        else Buffer.add_substring buffer text index width);
      scan (index + width))
  in
  scan 0;
  Buffer.contents buffer
;;

let lines text = String.split_on_char '\n' (replace ~replacement:"\n" text)
