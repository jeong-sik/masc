module Field = Addon_records.Field
module Json = Addon_records.Json

type log_error = Addon_records.Errors.log_error

let ( let* ) = Result.bind
let refuse format = Printf.ksprintf (fun text -> Error (`Log_error text)) format

let exact value keys label =
  let* fields = Field.exact value keys label in
  Ok (Field.get fields)

let rec named_once label value =
  let rec all = function [] -> Ok () | item :: rest -> let* () = named_once label item in all rest in
  match value with
  | `Assoc fields ->
    (match Json.repeated (List.map fst fields) with
     | Some key -> refuse "%s names %s twice" label key
     | None -> all (List.map snd fields))
  | `List items -> all items
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Ok ()

let obj value label = match value with
  | `Assoc fields -> let* () = named_once label value in Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse "%s must be an object" label

let array value label = match value with
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refuse "%s must be an array" label

let each value label read =
  let* items = array value label in
  Masc_result_list.mapi (fun index item -> read (Printf.sprintf "%s[%d]" label index) item) items

let text value label = match value with
  | `String "" | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    refuse "%s must be a nonempty string" label
  | `String text -> Ok text

let words value label =
  let* text = text value label in
  if Json.is_blank text then refuse "%s must not be blank" label else Ok text

let integer value label = match value with
  | `Int number -> Ok number
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> refuse "%s must be an integer" label

let whole value label =
  let* number = integer value label in
  if number < 0 then refuse "%s must be 0 or more" label else Ok number

let counted value label =
  let* number = integer value label in
  if number < 1 then refuse "%s must be 1 or more" label else Ok number

let real value label = match value with
  | `Int number -> Ok (float_of_int number)
  | `Float number when Float.is_finite number -> Ok number
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse "%s must be a finite number" label

let boolean value label = match value with
  | `Bool truth -> Ok truth
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse "%s must be true or false" label

let named names value label =
  let found = match value with
    | `String name -> List.assoc_opt name names
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None in
  match found with
  | Some it -> Ok it
  | None -> refuse "%s must be one of %s" label (String.concat ", " (List.map fst names))
