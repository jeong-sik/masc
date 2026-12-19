module Json = Addon_records_json
module Material = Addon_records_material

type fields = (string * Yojson.Safe.t) list

let ( let* ) = Result.bind
let refuse text = Error (`Invalid_result text)

let all parse items =
  let rec go read = function
    | [] -> Ok (List.rev read)
    | item :: rest -> let* value = parse item in go (value :: read) rest in
  go [] items

let obj value label =
  match value with
  | `Assoc fields ->
    (match Json.repeated (List.map fst fields) with
     | Some key -> refuse (label ^ " names " ^ key ^ " twice")
     | None -> Ok fields)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " is not an object")

let get fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let string fields key label =
  match get fields key with
  | `String text -> Ok text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> refuse (label ^ " has no string " ^ key)

let nullable_string fields key label =
  match List.assoc_opt key fields with
  | None -> refuse (label ^ " has no " ^ key)
  | Some `Null -> Ok None
  | Some (`String text) -> Ok (Some text)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) ->
    refuse (label ^ " has a " ^ key ^ " that is neither a string nor null")

(* An integer past 63 bits is refused, where Python took any size. *)
let integer fields key label =
  match get fields key with
  | `Int n -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " has no integer " ^ key)

let number fields key label =
  match get fields key with
  | `Int n -> Ok (Material.Int n)
  | `Float x -> Ok (Material.Float x)
  | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " has no number " ^ key)

let flag fields key label =
  match get fields key with
  | `Bool value -> Ok value
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " has no boolean " ^ key)

let array fields key label =
  match get fields key with
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refuse (label ^ " has no array " ^ key)

let strings fields key label =
  let* items = array fields key label in
  all (function
    | `String text -> Ok text
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
      refuse (label ^ " has a " ^ key ^ " entry that is not a string")) items

let base64_value = function
  | 'A' .. 'Z' as c -> Some (Char.code c - Char.code 'A')
  | 'a' .. 'z' as c -> Some (Char.code c - Char.code 'a' + 26)
  | '0' .. '9' as c -> Some (Char.code c - Char.code '0' + 52)
  | '+' -> Some 62
  | '/' -> Some 63
  | _ -> None

(* Python's base64.b64decode(validate=True): the alphabet only, a length
   that is a multiple of 4, and at most two = at the end. Bits past the
   last byte are dropped, as Python drops them. *)
let base64_decode text =
  let length = String.length text in
  let padded at = at >= 0 && Char.equal text.[at] '=' in
  let padding = if padded (length - 1) then (if padded (length - 2) then 2 else 1) else 0 in
  let data = length - padding in
  let buffer = Buffer.create (data * 3 / 4) in
  let rec go index bits held =
    if index >= data then Some (Buffer.contents buffer)
    else
      match base64_value text.[index] with
      | None -> None
      | Some value ->
        let held = (held lsl 6) lor value and bits = bits + 6 in
        if bits >= 8 then begin
          Buffer.add_char buffer (Char.chr ((held lsr (bits - 8)) land 0xff));
          go (index + 1) (bits - 8) (held land ((1 lsl (bits - 8)) - 1))
        end
        else go (index + 1) bits held in
  if length mod 4 <> 0 then None else go 0 0 0
