let ( let* ) = Result.bind

let below ~base_path path =
  let folder = base_path ^ Filename.dir_sep in
  if String.equal path base_path
  then Filename.current_dir_name
  else if String.starts_with ~prefix:folder path
  then (
    let start = String.length folder in
    String.sub path start (String.length path - start))
  else path
;;

(* The pattern names every field, so a new one has to be put on one side here. *)
let to_text
      ~base_path
      ({ id = _
       ; name
       ; url
       ; local_path
       ; aliases
       ; default_branch
       ; keepers
       ; status = _
       ; auto_sync
       ; sync_interval
       ; created_at = _
       ; updated_at = _
       } :
        Repo_manager_types.repository)
  =
  let strings values = `List (List.map (fun value -> `String value) values) in
  Yojson.Safe.pretty_to_string
    (`Assoc
        [ "name", `String name
        ; "url", `String url
        ; "local_path", `String (below ~base_path local_path)
        ; "aliases", strings aliases
        ; "default_branch", `String default_branch
        ; "keepers", strings keepers
        ; "auto_sync", `Bool auto_sync
        ; "sync_interval", `Int sync_interval
        ])
  ^ "\n"
;;

let of_text ~id text =
  let* json =
    match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error detail
  in
  let* fields =
    match json with
    | `Assoc fields -> Ok fields
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      Error "a repository is an object"
  in
  let known =
    [ "name"; "url"; "local_path"; "aliases"; "default_branch"; "keepers"; "auto_sync"
    ; "sync_interval"
    ]
  in
  let* () =
    if List.equal
         String.equal
         (List.sort String.compare known)
         (List.sort String.compare (List.map fst fields))
    then Ok ()
    else Error ("a repository has exactly the fields " ^ String.concat ", " known)
  in
  let field name = List.assoc_opt name fields in
  let string name =
    match field name with
    | Some (`String value) -> Ok value
    | Some _ | None -> Error (name ^ " is a text")
  in
  let strings name =
    match field name with
    | Some (`List values) ->
      List.fold_right
        (fun value rest ->
          let* rest = rest in
          match value with
          | `String value -> Ok (value :: rest)
          | _ -> Error (name ^ " is a list of texts"))
        values
        (Ok [])
    | Some _ | None -> Error (name ^ " is a list of texts")
  in
  let* name = string "name" in
  let* url = string "url" in
  let* local_path = string "local_path" in
  let* aliases = strings "aliases" in
  let* default_branch = string "default_branch" in
  let* keepers = strings "keepers" in
  let* auto_sync =
    match field "auto_sync" with
    | Some (`Bool value) -> Ok value
    | Some _ | None -> Error "auto_sync is true or false"
  in
  let* sync_interval =
    match field "sync_interval" with
    (* One row below zero and the list of repositories does not load. *)
    | Some (`Int value) when value >= 0 -> Ok value
    | Some _ | None -> Error "sync_interval is a whole number, zero or more"
  in
  Ok
    { Repo_manager_types.id
    ; name
    ; url
    ; local_path
    ; aliases
    ; default_branch
    ; keepers
    ; status = Repo_manager_types.Active
    ; auto_sync
    ; sync_interval
    ; created_at = 0L
    ; updated_at = 0L
    }
;;
