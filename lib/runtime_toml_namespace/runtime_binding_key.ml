let separator = "."
let make ~provider_id ~model_id = provider_id ^ separator ^ model_id

let id_character decoded =
  let character = Uchar.utf_decode_uchar decoded in
  if not (Uchar.is_char character)
  then '-'
  else (
    match Uchar.to_char character with
    | ('a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | '-') as kept -> kept
    | _ -> '-')
;;

let model_id_of_name name =
  let id = Buffer.create (String.length name) in
  let rec copy index =
    if index < String.length name
    then (
      let decoded = String.get_utf_8_uchar name index in
      Buffer.add_char id (id_character decoded);
      copy (index + Uchar.utf_decode_length decoded))
  in
  copy 0;
  Buffer.contents id
;;
