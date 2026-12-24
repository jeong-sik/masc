(** See keeper_rest_surface.mli for what this is and what it does not do. *)

type error =
  | Missing_field of string
  | Empty_field of string
  | Wrong_type of { field : string; expected : string }
  | Unknown_field of string

type param_in = Path | Query

type param = { name : string; in_ : param_in; required : bool; description : string }

type read = {
  name : string;
  description : string;
  path : string;
  params : param list;
  fields : string list option;
}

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

(* A field is named the way the operator sees it: [under "rest.reads[0]" "path"] is [rest.reads[0].path]. *)
let under at key = at ^ "." ^ key
let item at index = Printf.sprintf "%s[%d]" at index
let shape_of entries key = Option.map classify (List.assoc_opt key entries)
let wrong_type ~field expected = Error (Wrong_type { field; expected })

(* Refuses [value] where [accepted] does not hold for it. *)
let admit ~at key accepted expected value =
  if accepted value then Ok value else wrong_type ~field:(under at key) expected

(* Refuses a key the table does not read, so one written into the wrong table is not lost. *)
let only_fields ~at ~known entries =
  match
    List.find_opt (fun (name, _) -> not (List.exists (String.equal name) known)) entries
  with
  | Some (name, _) -> Error (Unknown_field (under at name))
  | None -> Ok ()

(* A string, [default] when absent. Blank is refused: an empty name, address or description is none. *)
let string_field ~at ?default entries key =
  match shape_of entries key, default with
  | None, Some value -> Ok value
  | None, None -> Error (Missing_field (under at key))
  | Some (S_string value), _ ->
    if String.equal (String.trim value) "" then Error (Empty_field (under at key)) else Ok value
  | Some (S_bool _ | S_array _ | S_table _ | S_other), _ ->
    wrong_type ~field:(under at key) "a string"

(* [string_field], once [accepted] holds for its value. *)
let admitted ~at ?default entries key accepted expected =
  let* value = string_field ~at ?default entries key in
  admit ~at key accepted expected value

(* A string that may be blank, [default] when absent: a description that says
   nothing is as good as none, and [token_prefix = ""] puts nothing before the key. *)
let blank_string ~at ~default entries key =
  match shape_of entries key with
  | None -> Ok default
  | Some (S_string value) -> Ok value
  | Some (S_bool _ | S_array _ | S_table _ | S_other) ->
    wrong_type ~field:(under at key) "a string"

(* A boolean, [default] when absent. *)
let bool_field ~at entries ~default key =
  match shape_of entries key with
  | None -> Ok default
  | Some (S_bool value) -> Ok value
  | Some (S_string _ | S_array _ | S_table _ | S_other) ->
    wrong_type ~field:(under at key) "a boolean"

(* Reads each table of an array through [of_table], numbering them from the first. *)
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
  let rec find seen = function
    | [] -> None
    | name :: _ when List.mem name seen -> Some (List.length seen)
    | name :: rest -> find (name :: seen) rest
  in
  find [] names

(* Letters, digits and [- _ . / :]: no place for a user info's [@], a query's
   [?] or a fragment's [#]. The host is read from the text, since [Uri.host]
   answers [Some ""] for [https:///v2] and the HTTP client sends an empty host
   to localhost, where the Keeper's key would go. The authority ends at the
   first [/] and the host at the first [:], so the host is empty exactly when
   the first character after [https://] is [/] or [:], or is nothing at all. *)
let is_address value =
  let start = String.length "https://" in
  String.starts_with ~prefix:"https://" value
  && String.for_all
       (fun c -> Char.Ascii.is_alphanum c || String.exists (Char.equal c) "-_./:")
       value
  && String.length value > start
  && value.[start] <> '/'
  && value.[start] <> ':'

(* The authority as the text names it, from [https://] to the first [/]: the
   host before the first [:], and what follows that [:], [None] without one. *)
let written_authority value =
  let start = String.length "https://" in
  let stop =
    Option.value (String.index_from_opt value start '/') ~default:(String.length value)
  in
  let authority = String.sub value start (stop - start) in
  match String.index_opt authority ':' with
  | None -> (authority, None)
  | Some colon ->
      ( String.sub authority 0 colon
      , Some (String.sub authority (colon + 1) (String.length authority - colon - 1)) )

(* [Some] the host the HTTP client connects to. It reads the address with
   [Uri.of_string] and asks [Uri.host] (pool.ml). [None] when it cannot read
   the address: the reading raises on a digit run longer than an int, and the
   library names no exception for it. *)
let read_host value =
  match Uri.of_string value with
  | uri -> Uri.host uri
  | exception _ -> None

(* The client must connect to the host the text names. Its reading does not
   always agree with the text: for [https://1.2.3.4.5/x] the host is [1.2.3.4]
   and the path is [.5/x], so the Keeper's key would go to a host the operator
   did not write. A host's case does not matter to DNS and the reading
   lowercases it. *)
let host_as_read value =
  match read_host value with
  | None -> false
  | Some read ->
      let written = fst (written_authority value) in
      String.equal (String.lowercase_ascii written) (String.lowercase_ascii read)

(* The client reads a port as a number and connects to that number. What it
   cannot read so does not reach the connection: [:-1] becomes part of the
   path, and a port with more digits than an int holds is no port, so the
   connection goes to 443. A written port is one to five digits from 1 to
   65535, which is read as written. *)
let port_as_written value =
  match snd (written_authority value) with
  | None | Some "" -> true
  | Some digits ->
      let length = String.length digits in
      length >= 1 && length <= 5 && String.for_all (Char.Ascii.is_digit) digits
      && int_of_string digits >= 1
      && int_of_string digits <= 65535

(* The shape of a read's name and of a parameter's name. *)
let name_rule = "lowercase letters, digits and _, starting with a lowercase letter"
let is_name name =
  String.length name >= 1
  && Char.Ascii.is_lower name.[0]
  && String.for_all
       (fun c -> Char.Ascii.is_lower c || Char.Ascii.is_digit c || Char.equal c '_')
       name

(* No ASCII control character, C0 or DEL: the client reads an address up to a
   line break, and a header line ends at one. *)
let free_of_control value = String.for_all (fun c -> not (Char.Ascii.is_control c)) value

(* One [/] to start with, not the two of an empty first segment. [?] and [#]
   would end the path. An ASCII control character is refused as well: the
   client reads the address up to the first line break, so what follows it is
   not sent. *)
let is_path path =
  String.starts_with ~prefix:"/" path
  && not (String.starts_with ~prefix:"//" path)
  && not (String.exists (Char.equal '?') path)
  && not (String.exists (Char.equal '#') path)
  && free_of_control path

(* Each {name} of a path, in order. [None] when a brace is left open, closes
   with none open, or opens inside a name: a stray brace would otherwise reach
   the address as text. *)
let brace_rule = "a path whose {names} are closed and hold no brace"
let placeholders path =
  let rec scan from opens names =
    if from >= String.length path then
      (match opens with Some _ -> None | None -> Some (List.rev names))
    else if Char.equal path.[from] '{' then
      (match opens with
       | None -> scan (from + 1) (Some (from + 1)) names
       | Some _ -> None)
    else if Char.equal path.[from] '}' then
      (match opens with
       | Some start -> scan (from + 1) None (String.sub path start (from - start) :: names)
       | None -> None)
    else scan (from + 1) opens names
  in
  scan 0 None []

(* One [[rest.reads.params]] table. [names] are the {names} of its read's path. *)
let param ~at ~names entries =
  let* () = only_fields ~at ~known:[ "name"; "in"; "required"; "description" ] entries in
  let* name = admitted ~at entries "name" is_name name_rule in
  let* place = string_field ~at entries "in" in
  let* in_ =
    if String.equal place "path" then Ok Path
    else if String.equal place "query" then Ok Query
    else wrong_type ~field:(under at "in") "\"path\" or \"query\""
  in
  let* required = bool_field ~at entries ~default:true "required" in
  let* description = blank_string ~at ~default:"" entries "description" in
  (* A path parameter is a {name} of the path and is always required. A query
     parameter is not a {name} of the path. *)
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

(* The names of the members of an answer that are kept, [None] when absent.
   An empty list would keep nothing of any answer, so it is refused. *)
let answer_fields ~at entries =
  let key = "fields" in
  let field = under at key in
  match shape_of entries key with
  | None -> Ok None
  | Some (S_array []) -> wrong_type ~field "an array with at least one name"
  | Some (S_array items) ->
    let rec collect acc index = function
      | [] -> Ok (List.rev acc)
      | entry :: rest ->
        (match classify entry with
         | S_string name when String.equal (String.trim name) "" ->
           Error (Empty_field (item field index))
         | S_string name -> collect (name :: acc) (index + 1) rest
         | S_bool _ | S_array _ | S_table _ | S_other ->
           wrong_type ~field:(item field index) "a string")
    in
    let* names = collect [] 0 items in
    (match first_duplicate names with
     | Some index -> wrong_type ~field:(item field index) "distinct from the other fields"
     | None -> Ok (Some names))
  | Some (S_string _ | S_bool _ | S_table _ | S_other) -> wrong_type ~field "an array of strings"

(* One [[rest.reads]] table. *)
let read ~at entries =
  let* () = only_fields ~at ~known:[ "name"; "description"; "path"; "params"; "fields" ] entries in
  let* name = admitted ~at entries "name" is_name name_rule in
  let* description = string_field ~at entries "description" in
  let* path =
    admitted ~at entries "path" is_path
      "a path that starts with / but not //, with no ?, # or control character"
  in
  let* names =
    match placeholders path with
    | Some names -> Ok names
    | None -> wrong_type ~field:(under at "path") brace_rule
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
  let* params = read_all ~at:(under at "params") items (param ~names) in
  let* fields = answer_fields ~at entries in
  (* Each path parameter is a {name} of the path and no query parameter is,
     and the names are distinct. So a {name} that has a parameter has
     exactly one path parameter. *)
  let param_names = List.map (fun (p : param) -> p.name) params in
  match List.find_opt (fun placeholder -> not (List.mem placeholder param_names)) names with
  | Some _ ->
    wrong_type ~field:(under at "path") "a path with a path parameter for every {name}"
  | None ->
    (match first_duplicate param_names with
     | Some index ->
       let field = under (item (under at "params") index) "name" in
       wrong_type ~field "distinct from the other parameters"
     | None -> Ok { name; description; path; params; fields })

(* Three values leave the declaration for a header line or a command line. Each
   is checked here, where the operator sees the file, and not at the first call. *)

(* A token (RFC 9110) is ASCII letters, digits and this punctuation. An HTTP
   field name is a token, and so are the type and the subtype of a media
   type. No space, colon or control character has a place in one. *)
let token_punctuation = "!#$%&'*+-.^_`|~"

let is_header_name value =
  String.length value >= 1
  && String.for_all
       (fun c -> Char.Ascii.is_alphanum c || String.exists (Char.equal c) token_punctuation)
       value

(* The name of an entry of the Keeper's secrets, which also becomes
   [NAME=value] on a command line: an ASCII letter or [_], then ASCII letters,
   digits and [_]. The secret store writes an entry under this shape only
   (Keeper_secret_projection.valid_env_name). A name outside it can hold no
   key, so the read would never find one. That rule is not reachable from this
   library and is written out here; the two must agree. *)
let is_env_name value =
  String.length value >= 1
  && (Char.Ascii.is_letter value.[0] || Char.equal value.[0] '_')
  && String.for_all (fun c -> Char.Ascii.is_alphanum c || Char.equal c '_') value

(* [Authorization] is the one header whose key goes in with a prefix when the
   declaration names none. A field name does not differ by case. *)
let default_prefix header =
  if String.equal (String.lowercase_ascii header) "authorization" then "Bearer " else ""

(* The keys [rest] reads. *)
let rest_keys = [ "base_url"; "token_env"; "token_header"; "token_prefix"; "reads" ]

let parse table =
  let at = "rest" in
  match classify table with
  | S_string _ | S_bool _ | S_array _ | S_other -> wrong_type ~field:at "a table"
  | S_table entries ->
    let* () = only_fields ~at ~known:rest_keys entries in
    let* base_url =
      admitted ~at entries "base_url" is_address
        "an https:// address with a host, using only letters, digits, - _ . / and :"
    in
    let* base_url =
      admit ~at "base_url" host_as_read
        "an https:// address whose host the HTTP client reads as written" base_url
    in
    let* base_url =
      admit ~at "base_url" port_as_written
        "an https:// address whose port is one to five digits from 1 to 65535" base_url
    in
    let* token_env =
      admitted ~at entries "token_env" is_env_name
        "a name of a secret entry: letters, digits and _, starting with a letter or _"
    in
    let* token_header =
      admitted ~at ~default:"Authorization" entries "token_header" is_header_name
        "an HTTP header name: letters, digits and !#$%&'*+-.^_`|~"
    in
    let* token_prefix =
      blank_string ~at ~default:(default_prefix token_header) entries "token_prefix"
    in
    let* token_prefix =
      admit ~at "token_prefix" free_of_control "free of control characters" token_prefix
    in
    (* [[rest.reads]] after [[rest.reads]], or an inline array of tables. A
       table with no read is refused. *)
    let* items =
      match shape_of entries "reads" with
      | None -> Error (Missing_field (under at "reads"))
      | Some (S_array items) -> Ok items
      | Some (S_string _ | S_bool _ | S_table _ | S_other) ->
        wrong_type ~field:(under at "reads") "an array of tables"
    in
    match items with
    | [] -> wrong_type ~field:(under at "reads") "an array of tables with at least one read"
    | _ :: _ ->
      let* reads = read_all ~at:(under at "reads") items read in
      (match first_duplicate (List.map (fun (declared : read) -> declared.name) reads) with
       | Some index ->
         let field = under (item (under at "reads") index) "name" in
         wrong_type ~field "distinct from the other reads"
       | None -> Ok { base_url; token_env; token_header; token_prefix; reads })
