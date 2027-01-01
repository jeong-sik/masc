type t = { before : string; expected : string }

(* NSString offsets are in UTF-16, while the worker holds UTF-8.
   Never round to the next scalar when the range splits one. *)
let advance value index units =
  let rec next at left =
    if left = 0 then Some at
    else if left < 0 || at >= String.length value then None
    else
      let decoded = String.get_utf_8_uchar value at in
      if not (Uchar.utf_decode_is_valid decoded) then None
      else
        let width = if Uchar.to_int (Uchar.utf_decode_uchar decoded) > 0xffff then 2 else 1 in
        next (at + Uchar.utf_decode_length decoded) (left - width)
  in
  next index units

let expect ~before ~selected ~range ~text =
  let open Option.Syntax in
  let whole = match selected with
    | Some chosen when chosen <> "" ->
      Words.same_text chosen before || Words.same_text (chosen ^ "\n") before
    | Some _ | None -> false in
  let from_start = Option.fold range ~none:true ~some:(fun (from, length) -> from = 0 && length >= 0) in
  let empty = before = "" && Option.value selected ~default:"" = ""
              && Option.value range ~default:(0, 0) = (0, 0) in
  if (whole && from_start) || empty then
    Some { before; expected = text }
  else
    let* from, length = range in
    let* first = advance before 0 from in
    let* last = advance before first length in
    let chosen = String.sub before first (last - first) in
    if not (Option.fold selected ~none:true ~some:(Words.same_text chosen)) then None
    else
      let prefix = String.sub before 0 first in
      let suffix = String.sub before last (String.length before - last) in
      Some { before; expected = prefix ^ text ^ suffix }

let confirmed { before; expected } now =
  not (Words.same_text before now)
  && (Words.same_text expected now || Words.same_text (expected ^ "\n") now)
