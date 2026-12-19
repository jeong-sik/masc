module Field = Addon_records_field

type kind = Board | Repository of string list | Wiki | Github_pulls
type t = { source_id : string; kind : kind }

let ( let* ) = Result.bind

let kind_name = function
  | Board -> "board"
  | Repository _ -> "repository"
  | Wiki -> "wiki"
  | Github_pulls -> "github_pulls"

let paths grant = match grant.kind with Repository paths -> paths | Board | Wiki | Github_pulls -> []

let to_json grant =
  `Assoc [ "source_id", `String grant.source_id; "kind", `String (kind_name grant.kind);
           "paths", `List (List.map (fun path -> `String path) (paths grant)) ]

let of_json value =
  let* fields = Field.exact value [ "source_id"; "kind"; "paths" ] "grant" in
  let* name = Field.text (Field.get fields "kind") "grant.kind" in
  let* paths = match name with
    | "board" | "repository" | "wiki" | "github_pulls" -> Field.texts (Field.get fields "paths") "grant.paths"
    | other -> Error (`Log_error ("grant.kind " ^ other ^ " is not a kind this package reads")) in
  let* kind = match name, paths with
    | "repository", (_ :: _ as paths) -> Ok (Repository paths)
    | "board", [] -> Ok Board
    | "wiki", [] -> Ok Wiki
    | "github_pulls", [] -> Ok Github_pulls
    | _, ([] | _ :: _) -> Error (`Log_error "grant.paths is required for a repository grant and only for one") in
  let* source_id = Field.text (Field.get fields "source_id") "grant.source_id" in
  Ok { source_id; kind }

let refuse text = Error (`Invalid_binding text)

(* An object that names a key twice is refused by the key it repeats. *)
let distinct label fields =
  match Addon_records_json.repeated (List.map fst fields) with
  | Some key -> refuse (Printf.sprintf "%s names %s twice" label key)
  | None -> Ok fields

let entry value =
  match value with
  | `Assoc fields ->
    let* fields = distinct "a binding.records entry" fields in
    (match Field.get fields "source_id" with
     | `String source_id -> Ok (source_id, fields)
     | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
       refuse "each binding.records entry needs a source_id")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse "each binding.records entry needs a source_id"

let repository_paths source_id = function
  | `List (_ :: _ as items) ->
    let path = function
      | `String path when path <> "" -> Some path
      | `String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None in
    let paths = List.filter_map path items in
    if List.length paths = List.length items then Ok paths
    else refuse ("repository grant " ^ source_id ^ " needs paths")
  | `List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    refuse ("repository grant " ^ source_id ^ " needs paths")

let grant value =
  let* source_id, fields = entry value in
  match Field.get fields "kind" with
  | `String "board" -> Ok { source_id; kind = Board }
  | `String "repository" ->
    let* paths = repository_paths source_id (Field.get fields "paths") in
    Ok { source_id; kind = Repository paths }
  | `String "wiki" -> Ok { source_id; kind = Wiki }
  | `String "github_pulls" -> Ok { source_id; kind = Github_pulls }
  | (`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as other ->
    refuse ("grant kind " ^ Addon_records_json.repr other ^ " is not one this package reads")

let of_binding binding =
  let* binding = distinct "binding" binding in
  match Field.get binding "records" with
  | `List (_ :: _ as records) ->
    let rec go read = function
      | [] -> Ok (List.rev read)
      | record :: rest -> let* grant = grant record in go (grant :: read) rest in
    let* grants = go [] records in
    (match Addon_records_json.repeated (List.map (fun grant -> grant.source_id) grants) with
     | Some _ -> refuse "binding.records names a source twice"
     | None -> Ok grants)
  | `List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    refuse "binding.records must name at least one grant"

let since_of_binding binding =
  let* binding = distinct "binding" binding in
  let problem = refuse "binding.since must be a finite, non-negative Unix timestamp in seconds" in
  let seconds = match Field.get binding "since" with
    | `Int n -> Some (Float.of_int n)
    | `Float x -> Some x
    | `Intlit digits -> float_of_string_opt digits
    | `Assoc _ | `Bool _ | `List _ | `Null | `String _ -> None in
  match seconds with
  | Some x when Float.is_finite x && not (x < 0.) -> Ok x
  | Some _ | None -> problem

let covers granted path =
  List.exists (fun granted ->
    if String.ends_with ~suffix:"/" granted then String.starts_with ~prefix:granted path
    else String.equal path granted) granted
