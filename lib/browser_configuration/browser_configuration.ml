open Result.Syntax

(* The largest integer a JavaScript Number holds exactly; ego's Space IDs
   cross that boundary as JSON numbers. *)
let max_safe_space_id = 9007199254740991L

type profiled = { name : string; profile_id : string }
[@@deriving show, eq]
type admission =
  | Agent_space of int
  | Claim_operator_space of int
  | Profiled_space of profiled
[@@deriving show, eq]

let validate_space_id id =
  if id>=0 && Int64.of_int id<=max_safe_space_id then Ok ()
  else Error "must be a nonnegative JavaScript-safe Space ID"

let validate_admission = function
  | Agent_space id | Claim_operator_space id -> validate_space_id id
  | Profiled_space {name; profile_id} ->
      if String.trim name<>"" && String.trim profile_id<>"" then Ok ()
      else Error "must name a non-empty task space and a non-empty Profile id"

(* One declaration is a table of scalars, written as a TOML table or a JSON
   object. Both are read into these fields so that the two spellings of a
   declaration cannot disagree. *)
type field = Text of string | Number of int | Unsupported

let name_key = "name"
let profile_key = "profile"
let agent_space_key = "agent_space_id"
let operator_space_key = "operator_space_id"

let admission_of_fields fields =
  let text key = match List.assoc_opt key fields with
    | Some (Text value) -> Ok value
    | Some (Number _ | Unsupported) | None -> Error (key ^ " must be a string") in
  let number key = match List.assoc_opt key fields with
    | Some (Number value) -> Ok value
    | Some (Text _ | Unsupported) | None -> Error (key ^ " must be an integer") in
  let given = List.sort String.compare (List.map fst fields) in
  let declares keys = List.equal String.equal given (List.sort String.compare keys) in
  let* admission =
    if declares [name_key; profile_key] then
      let* name = text name_key in
      let* profile_id = text profile_key in
      Ok (Profiled_space {name; profile_id})
    else if declares [agent_space_key] then
      let* id = number agent_space_key in Ok (Agent_space id)
    else if declares [operator_space_key] then
      let* id = number operator_space_key in Ok (Claim_operator_space id)
    else
      Error (Printf.sprintf "must declare %s with %s, or %s, or %s, and nothing else"
        name_key profile_key agent_space_key operator_space_key) in
  let* () = validate_admission admission in
  Ok admission

(* The first declaration that does not read ends the list. [position] says
   which one in the message. *)
let read_each ~position read items =
  let rec go index declared = function
    | [] -> Ok (List.rev declared)
    | item :: rest ->
        (match read item with
         | Ok admission -> go (index + 1) (admission :: declared) rest
         | Error detail -> Error (position index ^ " " ^ detail)) in
  go 0 [] items

let field_of_json : Yojson.Safe.t -> field = function
  | `String value -> Text value
  | `Int value -> Number value
  | `Null | `Bool _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> Unsupported

let admission_of_json : Yojson.Safe.t -> (admission, string) result = function
  | `Assoc fields -> admission_of_fields (List.map (fun (key, value) -> key, field_of_json value) fields)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "must be an object"

let admissions_of_json : Yojson.Safe.t -> (admission list, string) result = function
  | `List items -> read_each ~position:(Printf.sprintf "[%d]") admission_of_json items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error "must be an array of Space declarations"

let admission_to_json : admission -> Yojson.Safe.t = function
  | Agent_space id -> `Assoc [agent_space_key, `Int id]
  | Claim_operator_space id -> `Assoc [operator_space_key, `Int id]
  | Profiled_space {name; profile_id} -> `Assoc [name_key, `String name; profile_key, `String profile_id]

let admissions_to_json spaces : Yojson.Safe.t = `List (List.map admission_to_json spaces)

type live_ego = { command : string; spaces : admission list }
[@@deriving show, eq]
type t = {
  live_ego : live_ego option;
}
[@@deriving show, eq]

let browser_table = Runtime_toml_namespace.(key Browser)
let none = { live_ego = None }

let table ~path ~keys = function
  | None -> Ok None
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    (match List.filter (fun (key, _) -> not (List.mem key keys)) entries with
     | [] -> Ok (Some entries)
     | (key, _) :: _ -> Error (path ^ "." ^ key ^ " is not a supported setting"))
  | Some
      Otoml.(
        TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _
        | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
        | TomlLocalTime _ | TomlArray _ | TomlTableArray _) ->
    Error (path ^ " must be a TOML table")

let fields = function None -> [] | Some entries -> entries

let absolute ~path entries key =
  match List.assoc_opt key entries with
  | None -> Ok None
  | Some (Otoml.TomlString value)
    when String.trim value <> "" && not (Filename.is_relative value) -> Ok (Some value)
  | Some
      Otoml.(
        TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _
        | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
        | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _
        | TomlTableArray _) ->
    Error (path ^ "." ^ key ^ " must be a non-empty absolute path")

let field_of_toml = function
  | Otoml.TomlString value -> Text value
  | Otoml.TomlInteger value -> Number value
  | Otoml.(TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _
          | TomlLocalDate _ | TomlLocalTime _ | TomlArray _ | TomlTable _
          | TomlInlineTable _ | TomlTableArray _) -> Unsupported

let admission_of_toml = function
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      admission_of_fields (List.map (fun (key, value) -> key, field_of_toml value) entries)
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _
          | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTableArray _) -> Error "must be a table"

(* [[browser.live.ego.spaces]] tables, or an inline array of tables. A table
   with no [spaces] declares none: the worker refuses to start without one. *)
let spaces ~path entries =
  let path = path ^ ".spaces" in
  match List.assoc_opt "spaces" entries with
  | None -> Ok []
  | Some (Otoml.TomlTableArray items | Otoml.TomlArray items) ->
      read_each ~position:(fun index -> Printf.sprintf "%s[%d]" path index) admission_of_toml items
  | Some
      Otoml.(
        TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _
        | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
        | TomlLocalTime _ | TomlTable _ | TomlInlineTable _) ->
    Error (path ^ " must be an array of tables")

(* A table that is there names an ego-browser to run, so [command] is needed. *)
let parse_live_ego ~path = function
  | None -> Ok None
  | Some entries ->
    let* command = absolute ~path entries "command" in
    let* spaces = spaces ~path entries in
    (match command with
     | Some command -> Ok (Some { command; spaces })
     | None -> Error (path ^ ".command is required when the table is configured"))

let live_path = browser_table ^ ".live"
let live_ego_path = live_path ^ ".ego"

let parse toml =
  let* root = table ~path:browser_table
    ~keys:["live"]
    (Otoml.find_opt toml Fun.id [browser_table]) in
  let root = fields root in
  let* live_table = table ~path:live_path ~keys:["ego"] (List.assoc_opt "live" root) in
  let* live_ego_table = table ~path:live_ego_path
    ~keys:["command"; "spaces"] (List.assoc_opt "ego" (fields live_table)) in
  let* live_ego = parse_live_ego ~path:live_ego_path live_ego_table in
  Ok { live_ego }

type _ source =
  | Live_ego : live_ego source

let source_path : type a. a source -> string = function
  | Live_ego -> live_ego_path

let source_table : type a. a source -> t -> a option = fun source t ->
  match source with
  | Live_ego -> t.live_ego

(* The file parser returns most syntax errors but raises on a repeated
   table. *)
let of_file path =
  match Otoml.Parser.from_file_result path with
  | Error detail -> Error detail
  | Ok toml -> parse toml
  | exception Otoml.Duplicate_key detail -> Error detail

let of_text text =
  match Otoml.Parser.from_string_result text with
  | Error detail -> Error detail
  | Ok toml -> parse toml
  | exception Otoml.Duplicate_key detail -> Error detail
