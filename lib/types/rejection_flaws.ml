module Laws = Failure_progress_laws

type flaw =
  { id : string
  ; description : string
  }
[@@deriving show, eq]

type t = flaw Laws.items

type refusal =
  | No_flaws
  | Blank_id
  | Padded_id of string
  | Blank_description of string
  | Repeated_id of string

let blank text = String.equal (String.trim text) ""
let padded text = not (String.equal text (String.trim text))

let of_list flaws =
  let rec check seen = function
    | [] -> Ok ()
    | flaw :: rest ->
      if blank flaw.id
      then Error Blank_id
      else if padded flaw.id
      then Error (Padded_id flaw.id)
      else if blank flaw.description
      then Error (Blank_description flaw.id)
      else if List.mem flaw.id seen
      then Error (Repeated_id flaw.id)
      else check (flaw.id :: seen) rest
  in
  match flaws with
  | [] -> Error No_flaws
  | first :: rest -> Result.map (fun () -> Laws.Items (first, rest)) (check [] flaws)
;;

let to_list = Laws.named
let of_items items = of_list (to_list items)
let items t = t
let id flaw = flaw.id
let ids t = List.map id (to_list t)

let redescribe (Laws.Items (first, rest) : t) ~by =
  let newest flaw =
    match List.find_opt (fun named -> String.equal named.id flaw.id) (to_list by) with
    | Some named -> { flaw with description = named.description }
    | None -> flaw
  in
  Laws.Items (newest first, List.map newest rest)
;;

(* An id as JSON writes it: [%S] would turn every byte of Korean text into
   [\ddd]. *)
let quoted text = Yojson.Safe.to_string (`String text)

let refusal_to_string = function
  | No_flaws -> "the flaw list names no flaw"
  | Blank_id -> "a flaw has a blank id"
  | Padded_id id -> Printf.sprintf "flaw id %s starts or ends with whitespace" (quoted id)
  | Blank_description id -> Printf.sprintf "flaw %s has a blank description" (quoted id)
  | Repeated_id id -> Printf.sprintf "flaw id %s is named twice" (quoted id)
;;

let id_field = "id"
let description_field = "description"

let flaw_to_yojson flaw =
  `Assoc [ id_field, `String flaw.id; description_field, `String flaw.description ]
;;

let to_yojson t = `List (List.map flaw_to_yojson (to_list t))

let flaw_of_yojson = function
  | `Assoc fields ->
    (match List.sort (fun (left, _) (right, _) -> String.compare left right) fields with
     | [ (description_key, `String description); (id_key, `String id) ]
       when String.equal description_key description_field && String.equal id_key id_field ->
       Ok { id; description }
     | _ -> Error "a flaw holds exactly a string id and a string description")
  | _ -> Error "a flaw is not an object"
;;

let of_yojson = function
  | `List values ->
    let rec read flaws = function
      | [] -> Ok (List.rev flaws)
      | value :: rest -> Result.bind (flaw_of_yojson value) (fun flaw -> read (flaw :: flaws) rest)
    in
    Result.bind (read [] values) (fun flaws ->
      Result.map_error refusal_to_string (of_list flaws))
  | _ -> Error "a flaw list is not a list"
;;

let pp fmt t =
  Format.pp_print_list ~pp_sep:(fun fmt () -> Format.fprintf fmt ";@ ") pp_flaw fmt (to_list t)
;;

let show t = Format.asprintf "[%a]" pp t
let equal left right = List.equal equal_flaw (to_list left) (to_list right)
