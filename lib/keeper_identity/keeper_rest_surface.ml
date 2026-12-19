(** See keeper_rest_surface.mli for what this is and what it does not do. *)

type error =
  | Missing_field of string
  | Empty_field of string
  | Wrong_type of { field : string; expected : string }
  | Unknown_field of string

type param_in =
  | Path
  | Query

type param = { name : string; in_ : param_in; required : bool; description : string }

type read = { name : string; description : string; path : string; params : param list }

type t = {
  base_url : string;
  token_env : string;
  token_header : string;
  token_prefix : string;
  reads : read list;
}

open Result.Syntax

(* Every TOML constructor is named once, here, and the readers below match on
   this closed type. A constructor the library adds is then one decision. *)
type shape =
  | S_string of string
  | S_bool of bool
  | S_table of (string * Otoml.t) list
  | S_array of Otoml.t list  (* [[table]] after [[table]], or an inline array *)
  | S_other

let classify = function
  | Otoml.TomlString value -> S_string value
  | Otoml.TomlBoolean value -> S_bool value
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries -> S_table entries
  | Otoml.TomlArray items | Otoml.TomlTableArray items -> S_array items
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ -> S_other

(* A field is named the way the operator sees it in the file. [at] is the
   table's own name; the first item of [rest.reads] is [rest.reads[0]]. *)
let under at key = at ^ "." ^ key
let item at index = Printf.sprintf "%s[%d]" at index

let shape_of entries key = Option.map classify (List.assoc_opt key entries)

let wrong_type ~field expected = Error (Wrong_type { field; expected })

(* Refuses a key the table does not read. A key written into the wrong table
   would otherwise be dropped without a word. *)
let only_fields ~at ~known entries =
  match
    List.find_opt (fun (name, _) -> not (List.exists (String.equal name) known)) entries
  with
  | Some (name, _) -> Error (Unknown_field (under at name))
  | None -> Ok ()

(* A string, [default] when absent. Blank is refused, since an empty name or
   address is none. *)
let string_field ~at ?default entries key =
  match shape_of entries key, default with
  | None, Some value -> Ok value
  | None, None -> Error (Missing_field (under at key))
  | Some (S_string value), _ ->
    if String.equal (String.trim value) "" then Error (Empty_field (under at key)) else Ok value
  | Some (S_bool _ | S_array _ | S_table _ | S_other), _ ->
    wrong_type ~field:(under at key) "a string"

(* A string that may be blank, absent meaning none. [token_prefix = ""] sends
   the key with nothing before it, so blank is a value here. *)
let optional_string ~at entries key =
  match shape_of entries key with
  | None -> Ok None
  | Some (S_string value) -> Ok (Some value)
  | Some (S_bool _ | S_array _ | S_table _ | S_other) ->
    wrong_type ~field:(under at key) "a string"

(* A boolean, [default] when absent. *)
let bool_field ~at entries ~default key =
  match shape_of entries key with
  | None -> Ok default
  | Some (S_bool value) -> Ok value
  | Some (S_string _ | S_array _ | S_table _ | S_other) ->
    wrong_type ~field:(under at key) "a boolean"

(* Reads each table of an array through [of_table], numbering them from the
   first. *)
let read_all ~at items of_table =
  let rec collect acc index = function
    | [] -> Ok (List.rev acc)
    | entry :: rest ->
      let here = item at index in
      (match classify entry with
       | S_table entries ->
         let* value = of_table ~at:here entries in
         collect (value :: acc) (index + 1) rest
       | S_string _ | S_bool _ | S_array _ | S_other ->
         Error (Wrong_type { field = here; expected = "a table" }))
  in
  collect [] 0 items

(* The position of the first name that an earlier one already has. *)
let first_duplicate names =
  let rec find seen index = function
    | [] -> None
    | name :: rest ->
      if List.mem name seen then Some index else find (name :: seen) (index + 1) rest
  in
  find [] 0 names

(* Letters, digits and [- _ . / :]. A user info's [@], a query's [?], a
   fragment's [#] and a backslash have no place here. *)
let address_chars = "-_./:"

let is_address_char c = Char.Ascii.is_alphanum c || String.exists (Char.equal c) address_chars

(* The host is read from the text. [Uri.host] answers [Some ""] for
   [https:///v2], and the HTTP client sends an empty host to localhost, which
   is where the Keeper's key would go.

   The authority runs from after [https://] to the first [/], because [?] and
   [#] are not among the characters an address may use. The host is what
   stands before a port's [:]. So the host is empty exactly when the first
   character after [https://] is [/] or [:], or is nothing at all. *)
let https = "https://"

let has_host value =
  let start = String.length https in
  String.length value > start && value.[start] <> '/' && value.[start] <> ':'

let https_address ~at entries =
  let* value = string_field ~at entries "base_url" in
  if String.starts_with ~prefix:https value
     && String.for_all is_address_char value
     && has_host value
  then Ok value
  else
    wrong_type
      ~field:(under at "base_url")
      "an https:// address with a host, using only letters, digits, - _ . / and :"

(* A lowercase letter, then lowercase letters, digits and [_]. *)
let is_read_name name =
  String.length name >= 1
  && Char.Ascii.is_lower name.[0]
  && String.for_all
       (fun c -> Char.Ascii.is_lower c || Char.Ascii.is_digit c || Char.equal c '_')
       name

(* One [/] to start with, and not two: that is an empty first segment. A [?]
   would end the path and start a query, and a [#] a fragment. *)
let is_path path =
  String.starts_with ~prefix:"/" path
  && not (String.starts_with ~prefix:"//" path)
  && not (String.exists (Char.equal '?') path)
  && not (String.exists (Char.equal '#') path)

(* Each {name} of a path, in order. A [}] with no [{] before it is text. *)
let placeholders path =
  let rec scan from names =
    match String.index_from_opt path from '{' with
    | None -> List.rev names
    | Some opens ->
      (match String.index_from_opt path (opens + 1) '}' with
       | None -> List.rev names
       | Some closes ->
         let name = String.sub path (opens + 1) (closes - opens - 1) in
         scan (closes + 1) (name :: names))
  in
  scan 0 []

(* One [[rest.reads.params]] table. [names] are the {names} of its read's
   path. *)
let param ~at ~names entries =
  let* () = only_fields ~at ~known:[ "name"; "in"; "required"; "description" ] entries in
  let* name = string_field ~at entries "name" in
  let* in_ =
    match shape_of entries "in" with
    | None -> Error (Missing_field (under at "in"))
    | Some (S_string "path") -> Ok Path
    | Some (S_string "query") -> Ok Query
    | Some (S_string _) -> wrong_type ~field:(under at "in") "\"path\" or \"query\""
    | Some (S_bool _ | S_array _ | S_table _ | S_other) ->
      wrong_type ~field:(under at "in") "a string"
  in
  let* required = bool_field ~at entries ~default:true "required" in
  let* description = string_field ~at ~default:"" entries "description" in
  (* A path parameter is a {name} of the path and is always required. A
     query parameter is not a {name} of the path. *)
  let in_path = List.mem name names in
  let* () =
    match in_ with
    | Path when not in_path -> wrong_type ~field:(under at "name") "a {name} of the path"
    | Path when not required ->
      wrong_type ~field:(under at "required") "true for a path parameter"
    | Query when in_path ->
      wrong_type ~field:(under at "in") "\"path\" for a parameter named in the path"
    | Path | Query -> Ok ()
  in
  Ok { name; in_; required; description }

(* One [[rest.reads]] table. *)
let read ~at entries =
  let* () = only_fields ~at ~known:[ "name"; "description"; "path"; "params" ] entries in
  let* name = string_field ~at entries "name" in
  let* () =
    if is_read_name name then Ok ()
    else
      wrong_type
        ~field:(under at "name")
        "lowercase letters, digits and _, starting with a lowercase letter"
  in
  let* description = string_field ~at entries "description" in
  let* path = string_field ~at entries "path" in
  let* () =
    if is_path path then Ok ()
    else
      wrong_type
        ~field:(under at "path")
        "a path that starts with / but not //, with no ? or #"
  in
  (* [[rest.reads.params]] after [[rest.reads.params]], or an inline array of
     tables. Absent means the read takes no parameter. *)
  let* items =
    match shape_of entries "params" with
    | None -> Ok []
    | Some (S_array items) -> Ok items
    | Some (S_string _ | S_bool _ | S_table _ | S_other) ->
      wrong_type ~field:(under at "params") "an array of tables"
  in
  let names = placeholders path in
  let* params = read_all ~at:(under at "params") items (param ~names) in
  (* Each path parameter is a {name} of the path and no query parameter is,
     and the names are distinct. So a {name} that has a parameter has
     exactly one path parameter. *)
  let has_param placeholder =
    List.exists (fun (p : param) -> String.equal p.name placeholder) params
  in
  match List.find_opt (fun placeholder -> not (has_param placeholder)) names with
  | Some _ ->
    wrong_type ~field:(under at "path") "a path with a path parameter for every {name}"
  | None ->
    (match first_duplicate (List.map (fun (p : param) -> p.name) params) with
     | Some index ->
       let field = under (item (under at "params") index) "name" in
       wrong_type ~field "distinct from the other parameters"
     | None -> Ok { name; description; path; params })

(* [Authorization] is the one header whose key goes in with a prefix when the
   declaration names none. *)
let authorization_header = "Authorization"

let default_prefix header =
  if String.equal header authorization_header then "Bearer " else ""

let parse table =
  let at = "rest" in
  match classify table with
  | S_string _ | S_bool _ | S_array _ | S_other -> wrong_type ~field:at "a table"
  | S_table entries ->
    let* () =
      only_fields
        ~at
        ~known:[ "base_url"; "token_env"; "token_header"; "token_prefix"; "reads" ]
        entries
    in
    let* base_url = https_address ~at entries in
    let* token_env = string_field ~at entries "token_env" in
    let* token_header =
      string_field ~at ~default:authorization_header entries "token_header"
    in
    let* prefix = optional_string ~at entries "token_prefix" in
    let token_prefix = Option.value prefix ~default:(default_prefix token_header) in
    (* [[rest.reads]] after [[rest.reads]], or an inline array of tables. A
       read is the one thing the table cannot do without. *)
    let* items =
      match shape_of entries "reads" with
      | None -> Error (Missing_field (under at "reads"))
      | Some (S_array items) -> Ok items
      | Some (S_string _ | S_bool _ | S_table _ | S_other) ->
        wrong_type ~field:(under at "reads") "an array of tables"
    in
    match items with
    | [] ->
      wrong_type ~field:(under at "reads") "an array of tables with at least one read"
    | _ :: _ ->
      let* reads = read_all ~at:(under at "reads") items read in
      (match first_duplicate (List.map (fun (declared : read) -> declared.name) reads) with
       | Some index ->
         let field = under (item (under at "reads") index) "name" in
         wrong_type ~field "distinct from the other reads"
       | None -> Ok { base_url; token_env; token_header; token_prefix; reads })
