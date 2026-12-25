(** See keeper_rest_address.mli for what this builds and what it refuses. *)

open Result.Syntax

module Surface = Keeper_rest_surface

type error =
  | Not_an_object
  | Given_twice of string
  | Unknown of { read : string; argument : string }
  | Not_a_string of string
  | Missing of string
  | Empty_path_value of string
  | Dot_path_value of string
  | Not_one_segment of string

(* Only the unreserved characters of RFC 3986 stay as written and every
   other byte becomes [%XX]. The uri library's generic component leaves
   exactly that set (uri 4.4.0, [safe_chars]); its other components also
   leave the sub-delimiters, which is why none of them is used here. *)
let percent_encode value = Uri.pct_encode ~component:`Generic value

let error_to_string ~read error =
  let takes =
    match (read : Surface.read).params with
    | [] -> "it takes none"
    | params -> "it takes " ^ String.concat ", " (List.map (fun (param : Surface.param) -> param.name) params)
  in
  match error with
  | Not_an_object -> "arguments must be an object"
  | Given_twice name -> Printf.sprintf "the argument %s is given twice" name
  | Unknown { argument; _ } ->
    Printf.sprintf "the read %s takes no argument %s; %s" read.name argument takes
  | Not_a_string name -> Printf.sprintf "the argument %s must be a string" name
  | Missing name -> Printf.sprintf "the argument %s is required; %s" name takes
  | Empty_path_value name -> Printf.sprintf "the path argument %s must not be empty" name
  | Dot_path_value name -> Printf.sprintf "the path argument %s must not be . or .." name
  | Not_one_segment name ->
    Printf.sprintf
      "the path argument %s must be one segment of the path: it must not hold / or \\" name

(* The first name an earlier one already has. *)
let rec first_duplicate seen = function
  | [] -> None
  | name :: _ when List.mem name seen -> Some name
  | name :: rest -> first_duplicate (name :: seen) rest

let rec collect given = function
  | [] -> Ok (List.rev given)
  | (name, `String value) :: rest -> collect ((name, value) :: given) rest
  | (name, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)) :: _ ->
    Error (Not_a_string name)

(* The arguments the call gives, each by the name the read declares for it.
   Read strictly: a name the read does not declare, a name given twice, a
   value that is not a string and a missing required argument are all
   refused, so a request is never sent with another meaning than the one the
   model wrote. An optional argument the call leaves out is left out here. *)
let values ~(read : Surface.read) (arguments : Yojson.Safe.t) =
  match arguments with
  | `Assoc fields ->
    let* () =
      match first_duplicate [] (List.map fst fields) with
      | Some name -> Error (Given_twice name)
      | None -> Ok ()
    in
    let declared name = List.exists (fun (param : Surface.param) -> String.equal param.name name) read.params in
    let* () =
      match List.find_opt (fun (name, _) -> not (declared name)) fields with
      | Some (name, _) -> Error (Unknown { read = read.name; argument = name })
      | None -> Ok ()
    in
    let* given = collect [] fields in
    let* () =
      match
        List.find_opt
          (fun (param : Surface.param) -> param.required && not (List.mem_assoc param.name given))
          read.params
      with
      | Some param -> Error (Missing param.name)
      | None -> Ok ()
    in
    Ok given
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Not_an_object

(* Why the value of a path argument is not the one segment the path gives
   it. The {name} it fills is one place between two [/] of the declared path,
   and the model chooses no other part of the address. An empty value leaves
   that place empty. [.] and [..] name another place in the path. A value
   holding [/] or [\] is sent as [%2F] or [%5C], and a service that decodes
   the path before it routes reads it back as a boundary between segments, so
   the argument would choose the address. [.] and [..] stay as they are under
   the encoding, so the value is judged as it was given. *)
let segment_fault name value =
  if String.equal value "" then Some (Empty_path_value name)
  else if String.contains value '/' || String.contains value '\\' then Some (Not_one_segment name)
  else if String.equal value "." || String.equal value ".." then Some (Dot_path_value name)
  else None

(* Each given argument in its declared place. A path argument fills its
   {name} as one segment, and is refused when it is not one rather than sent.
   A query argument goes to the query string as [name=value]; the encoding
   keeps a value's [&], [=] and [+] from adding an argument of its own, and
   its [/] is no boundary there. *)
let rec place ~path ~query given = function
  | [] -> Ok ()
  | (param : Surface.param) :: rest ->
    (match List.assoc_opt param.name given with
     | None -> place ~path ~query given rest
     | Some value ->
       (match param.in_ with
        | Surface.Path ->
          (match segment_fault param.name value with
           | Some error -> Error error
           | None ->
             path :=
               String_util.replace_substring ~needle:("{" ^ param.name ^ "}") ~by:(percent_encode value) !path;
             place ~path ~query given rest)
        | Surface.Query ->
          query := (param.name ^ "=" ^ percent_encode value) :: !query;
          place ~path ~query given rest))

(* The declared base address and the filled path as one address: the [/]
   ending the one and the [/] starting the other meet as one, so a base
   address written with a final slash names the same reads as one without. *)
let join base_url path =
  let rec stem length =
    if length > 0 && Char.equal base_url.[length - 1] '/' then stem (length - 1) else length
  in
  String.sub base_url 0 (stem (String.length base_url)) ^ path

let address ~(rest : Surface.t) ~(read : Surface.read) ~arguments =
  let* given = values ~read arguments in
  let path = ref read.path and query = ref [] in
  let* () = place ~path ~query given read.params in
  let query =
    match List.rev !query with
    | [] -> ""
    | pairs -> "?" ^ String.concat "&" pairs
  in
  Ok (join (rest.base_url :> string) !path ^ query)
