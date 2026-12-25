(* See the .mli. *)

type t =
  { languages : string list
  ; names : string list
  }

let none = { languages = []; names = [] }

let is_none { languages; names } =
  match languages, names with
  | [], [] -> true
  | _ :: _, _ | [], _ :: _ -> false
;;

let languages hints = hints.languages
let names hints = hints.names

let language text =
  let letter = function
    | 'a' .. 'z' -> true
    | _ -> false
  in
  if String.length text = 2 && String.for_all letter text
  then Ok text
  else Error "a language is a two-letter code in lower case, such as ko or en"
;;

let name text =
  let refused = function
    | '<' | '>' | '\x00' .. '\x1f' | '\x7f' -> true
    | _ -> false
  in
  let text = String.trim text in
  if String.equal text "" || String.exists refused text
  then Error "a name is one line of text without < or >"
  else Ok text
;;

let rec all check = function
  | [] -> Ok []
  | text :: rest ->
    let open Result.Syntax in
    let* value = check text in
    let* values = all check rest in
    Ok (value :: values)
;;

let make ~languages ~names =
  let open Result.Syntax in
  let* languages = all language languages in
  let* names = all name names in
  Ok { languages; names }
;;

let language_parameter = "language"
let name_parameter = "name"

let to_query { languages; names } =
  List.filter
    (fun (_, values) -> not (List.is_empty values))
    [ language_parameter, languages; name_parameter, names ]
;;

let of_query query =
  let given parameter =
    List.concat_map
      (fun (key, values) -> if String.equal key parameter then values else [])
      query
  in
  make ~languages:(given language_parameter) ~names:(given name_parameter)
;;
