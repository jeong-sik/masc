type given = (string * Yojson.Safe.t) list
type 'a t = { says : (string * Yojson.Safe.t) list; read : string -> Yojson.Safe.t -> ('a, string) result }
type field = { key : string; of_ : Yojson.Safe.t; needed : bool }
type 'a fields = { names : field list; take : given -> ('a, string) result }

open Result.Syntax
let schema shape : Yojson.Safe.t = `Assoc shape.says
let read shape = shape.read

let typed kind more : (string * Yojson.Safe.t) list = ("type", `String kind) :: more
let marked ((name, _) as word) shape = { shape with says = List.remove_assoc name shape.says @ [ word ] }
let told words = marked ("description", `String words)

let letters text =
  let rec from at found =
    if at >= String.length text then List.rev found
    else
      let letter = String.get_utf_8_uchar text at in
      from (at + Uchar.utf_decode_length letter) (Uchar.utf_decode_uchar letter :: found) in
  from 0 []

(* The wide blank of a Korean keyboard (U+3000) is a blank, too. *)
let is_blank = Uucp.White.is_white_space

(* Model output can contain long values. Do not allocate a character list
   just to find the first non-blank. UTF-8 validity is checked separately. *)
let rec blank_from text at =
  if at >= String.length text then true
  else
    let next = String.get_utf_8_uchar text at in
    is_blank (Uchar.utf_decode_uchar next) && blank_from text (at + Uchar.utf_decode_length next)

let blank_at_an_end text =
  let letters = letters text in
  List.exists is_blank (List.take 1 letters @ List.take 1 (List.rev letters))

let text_of ?longest () =
  let more = match longest with Some longest -> [ "maxLength", `Int longest ] | None -> [] in
  { says = typed "string" (("minLength", `Int 1) :: more);
    read = fun name value -> match value with
      | `String text ->
        if blank_from text 0 then Error (name ^ " must not be blank")
        else if not (String_util.is_valid_utf8 text) then Error (name ^ " must be UTF-8")
        else (match longest with
            | Some longest when String_util.utf8_length text > longest ->
              Error (Printf.sprintf "%s must have at most %d characters" name longest)
            | Some _ | None -> Ok text)
      | _ -> Error (name ^ " must be text") }

let text = text_of ()
let at_most longest = text_of ~longest ()

let any_text =
  { says = typed "string" [];
    read = fun name value -> match value with
      | `String text when String_util.is_valid_utf8 text -> Ok text
      | _ -> Error (name ^ " must be UTF-8 text") }

module Words = Map.Make (String)

(* A list of rows can share a large vocabulary, such as request-local
   subject IDs. Index it once. Keep the first meaning of each word. *)
let one_of words =
  let add (names, index) (word, value) =
    if Words.mem word index then names, index
    else word :: names, Words.add word value index in
  let names, index = List.fold_left add ([], Words.empty) words in
  let known = List.rev names in
  { says = typed "string" [ "enum", `List (List.map (fun word -> `String word) known) ];
    read = fun name value ->
      let found = match value with `String word -> Words.find_opt word index | _ -> None in
      match found with
      | Some meaning -> Ok meaning
      | None -> Error (Printf.sprintf "%s must be one of %s" name (String.concat ", " known)) }

let checked further shape =
  { says = shape.says;
    read = fun name value ->
      let* found = shape.read name value in
      Result.map_error (fun why -> name ^ " " ^ why) (further found) }

let whole ~least ~most =
  { says = typed "integer" [ "minimum", `Int least; "maximum", `Int most ];
    read = fun name value -> match value with
      | `Int number when least <= number && number <= most -> Ok number
      | _ -> Error (Printf.sprintf "%s must be a whole number from %d to %d" name least most) }

let largest = 9007199254740991
let count = whole ~least:0 ~most:largest

let number =
  { says = typed "number" [];
    read = fun name value -> match value with
      | `Int number -> Ok (float_of_int number)
      | `Float number when Float.is_finite number -> Ok number
      | _ -> Error (name ^ " must be a finite number") }

let flag =
  { says = typed "boolean" [];
    read = fun name value -> match value with
      | `Bool value -> Ok value
      | _ -> Error (name ^ " must be true or false") }

let many ?(least = 0) ?most shape =
  let upper = match most with None -> [] | Some n -> [ "maxItems", `Int n ] in
  { says = typed "array" ([ "items", schema shape; "minItems", `Int least ] @ upper);
    read = fun name value -> match value with
      | `List items when List.compare_length_with items least < 0 ->
        Error (Printf.sprintf "%s must hold at least %d" name least)
      | `List items ->
        (match most with
         | Some n when List.compare_length_with items n > 0 ->
           Error (Printf.sprintf "%s must hold at most %d" name n)
         | None | Some _ ->
           let one at item = shape.read (Printf.sprintf "%s #%d" name (at + 1)) item in
           List.fold_right (fun item rest ->
               let* item = item in
               let* rest = rest in
               Ok (item :: rest)) (List.mapi one items) (Ok []))
      | _ -> Error (name ^ " must be a list") }

let anything = { says = []; read = fun (_ : string) value -> Ok value }

let nothing = { names = []; take = fun _ -> Ok () }

let need key shape =
  { names = [ { key; of_ = schema shape; needed = true } ];
    take = fun given -> match List.assoc_opt key given with
      | Some value -> shape.read key value
      | None -> Error (key ^ " is missing") }

let may key shape =
  { names = [ { key; of_ = schema shape; needed = false } ];
    take = fun given -> match List.assoc_opt key given with
      | Some value -> Result.map Option.some (shape.read key value)
      | None -> Ok None }

let that further fields = { names = fields.names; take = fun given -> Result.bind (fields.take given) further }
let ( let+ ) fields further = that (fun value -> Ok (further value)) fields

let ( and+ ) one other =
  { names = one.names @ other.names;
    take = fun given ->
      let* first = one.take given in
      let* second = other.take given in
      Ok (first, second) }

let as_sent fields =
  { names = fields.names; take = fun given -> Result.map (fun value -> value, given) (fields.take given) }

let object_ names =
  typed "object" [
    "properties", `Assoc (List.map (fun field -> field.key, field.of_) names);
    "required", `List (List.filter_map (fun field ->
        if field.needed then Some (`String field.key) else None) names);
    "additionalProperties", `Bool false ]

let taken name fields given =
  let named needed = List.filter_map (fun field ->
      if Bool.equal field.needed needed then Some field.key else None) fields.names in
  let* () = Result.map_error Json_decode_fields.decode_error_to_string
      (Json_decode_fields.Typed.object_members ~context:name ~required:(named true) ~optional:(named false) given) in
  fields.take given

let closed fields =
  { says = object_ fields.names;
    read = fun name value -> match value with
      | `Assoc given -> taken name fields given
      | _ -> Error (name ^ " must be an object") }

let by_name shape =
  { says = typed "object" [ "properties", `Assoc []; "additionalProperties", `Bool true ];
    read = fun name value -> match value with
      | `Assoc given ->
        let keys = List.map fst given in
        if List.compare_lengths (List.sort_uniq String.compare keys) keys < 0 then Error (name ^ " has a name twice")
        else
          List.fold_right (fun (key, value) rest ->
              let* rest = rest in
              let* value = shape.read (name ^ "." ^ key) value in
              Ok ((key, value) :: rest)) given (Ok [])
      | _ -> Error (name ^ " must be an object") }

let nothing_in_it =
  { says = typed "array" [ "items", `Assoc (object_ []); "maxItems", `Int 0 ];
    read = fun name value -> match value with
      | `List [] -> Ok ()
      | _ -> Error (name ^ " must be an empty list") }

let kind = "kind"

let by_kind kinds =
  let one (value, fields) =
    let its_kind = { key = kind; of_ = `Assoc (typed "string" [ "const", `String value ]); needed = true } in
    `Assoc (object_ (its_kind :: fields.names)) in
  { says = typed "object" [ "oneOf", `List (List.map one kinds) ];
    read = fun name value -> match value with
      | `Assoc given ->
        (match List.partition (fun (key, _) -> String.equal key kind) given with
         | [ _, `String value ], rest ->
           (match List.assoc_opt value kinds with
            | Some fields -> taken name fields rest
            | None -> Error (Printf.sprintf "%s has an unknown kind, %S" name value))
         | _, _ -> Error (name ^ " must name one kind"))
      | _ -> Error (name ^ " must be an object") }
