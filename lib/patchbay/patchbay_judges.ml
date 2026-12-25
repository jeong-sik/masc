module FC = Patchbay_first_class

type judge = {
  id : FC.slug;
  order : string option;
  instructions : string;
}
[@@deriving eq]

type silence =
  | Nobody_to_ask
  | Every_model_resting
  | No_verdict
  | Call_withdrawn

let silence_name = function
  | Nobody_to_ask -> "nobody_to_ask"
  | Every_model_resting -> "every_model_resting"
  | No_verdict -> "no_verdict"
  | Call_withdrawn -> "call_withdrawn"

type parse_error =
  | Unknown_key of string
  | Repeated_key of string
  | Missing_key of string
  | Not_a_string of { key : string; got : string }
  | Blank of string
  | Invalid_id of string
  | Declared_twice of FC.slug

let parse_error_to_string = function
  | Unknown_key key -> Printf.sprintf "unknown key '%s'" key
  | Repeated_key key -> Printf.sprintf "key '%s' is there twice" key
  | Missing_key key -> Printf.sprintf "missing required '%s'" key
  | Not_a_string { key; got } -> Printf.sprintf "%s must be a string, got %s" key got
  | Blank key -> Printf.sprintf "%s must not be blank" key
  | Invalid_id reason -> "id: " ^ reason
  | Declared_twice id ->
      Printf.sprintf "another judge of this patch has the id '%s'"
        (FC.slug_to_string id)

let id_key = "id"
let order_key = "order"
let instructions_key = "instructions"
let keys = [ id_key; order_key; instructions_key ]

let is_blank text = String.equal (String.trim text) ""

let text key entries =
  match List.filter (fun (k, (_ : Otoml.t)) -> String.equal k key) entries with
  | [] -> Ok None
  | [ ((_ : string), value) ] -> (
      match Otoml.get_string value with
      | text -> Ok (Some text)
      | exception Otoml.Type_error (_ : string) ->
          Error (Not_a_string { key; got = Otoml_strings.value_kind value }))
  | _ :: _ :: _ -> Error (Repeated_key key)

let written key text = if is_blank text then Error (Blank key) else Ok text

let judge_of_table entries =
  let open Result.Syntax in
  let required key =
    let* found = text key entries in
    Option.to_result ~none:(Missing_key key) found
  in
  match List.find_opt (fun (key, (_ : Otoml.t)) -> not (List.mem key keys)) entries with
  | Some (key, (_ : Otoml.t)) -> Error (Unknown_key key)
  | None ->
      let* raw_id = required id_key in
      let* id =
        Result.map_error (fun reason -> Invalid_id reason) (FC.validate_slug raw_id)
      in
      let* named_order = text order_key entries in
      let* order =
        match named_order with
        | None -> Ok None
        | Some name -> Result.map Option.some (written order_key name)
      in
      let* raw_instructions = required instructions_key in
      let+ instructions = written instructions_key raw_instructions in
      { id; order; instructions }

let parse tables =
  let open Result.Syntax in
  let at index = Result.map_error (fun error -> index, error) in
  let rec read index judges = function
    | [] -> Ok (List.rev judges)
    | table :: rest ->
        let* judge = at index (judge_of_table table) in
        if List.exists (fun earlier -> FC.equal_slug earlier.id judge.id) judges then
          Error (index, Declared_twice judge.id)
        else read (index + 1) (judge :: judges) rest
  in
  read 0 [] tables

let to_toml ~quote judge =
  let order =
    match judge.order with
    | None -> ""
    | Some name -> Printf.sprintf "%s = %s\n" order_key (quote name)
  in
  Printf.sprintf "\n[[judges]]\n%s = %s\n%s%s = %s\n" id_key
    (quote (FC.slug_to_string judge.id))
    order instructions_key (quote judge.instructions)
