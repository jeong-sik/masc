module Kind = struct
  type t = Read_records | Read_file | Read_result

  let to_string = function
    | Read_records -> "read_records"
    | Read_file -> "read_file"
    | Read_result -> "read_result"
end

type position = After of string option | Since of float

type t =
  | Read_records of { request_id : string; source_id : string; position : position }
  | Read_file of { request_id : string; source_id : string; commit : string; path : string }
  | Read_result of {
      request_id : string;
      original_request_id : string;
      source_id : string option;
      sha256 : string;
      offset : int;
    }

let ( let* ) = Result.bind

let kind = function
  | Read_records _ -> Kind.Read_records
  | Read_file _ -> Kind.Read_file
  | Read_result _ -> Kind.Read_result

let request_id = function
  | Read_records { request_id; _ } | Read_file { request_id; _ } | Read_result { request_id; _ } -> request_id

let source_id = function
  | Read_records { source_id; _ } | Read_file { source_id; _ } -> Some source_id
  | Read_result { source_id; _ } -> source_id

let after = function After cursor -> cursor | Since _ -> None
let nullable = function Some text -> `String text | None -> `Null

let to_json request =
  let head = [ "kind", `String (Kind.to_string (kind request)); "request_id", `String (request_id request) ] in
  match request with
  | Read_records { source_id; position = After cursor; _ } ->
    `Assoc (head @ [ "source_id", `String source_id; "after", nullable cursor ])
  | Read_records { source_id; position = Since seconds; _ } ->
    `Assoc (head @ [ "source_id", `String source_id; "after", `Null; "since", `Float seconds ])
  | Read_file { source_id; commit; path; _ } ->
    `Assoc (head @ [ "source_id", `String source_id; "commit", `String commit; "path", `String path ])
  | Read_result { original_request_id; source_id; sha256; offset; _ } ->
    `Assoc (head @ [ "original_request_id", `String original_request_id; "source_id", nullable source_id;
                     "sha256", `String sha256; "offset", `Int offset ])

let refuse text = Error (`Log_error ("a kept request " ^ text))

let string fields key =
  match List.assoc_opt key fields with
  | Some (`String text) -> Ok text
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None ->
    refuse ("has no string " ^ key)

let nullable_string fields key =
  match List.assoc_opt key fields with
  | Some (`String text) -> Ok (Some text)
  | Some `Null -> Ok None
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) | None ->
    refuse ("has no " ^ key ^ " that is a string or null")

let position fields =
  let* after = nullable_string fields "after" in
  match after, List.assoc_opt "since" fields with
  | _, None -> Ok (After after)
  | None, Some (`Int n) -> Ok (Since (Float.of_int n))
  | None, Some (`Float seconds) -> Ok (Since seconds)
  | None, Some (`Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _) -> refuse "has a since that is not a number"
  | Some _, Some _ -> refuse "names both after and since"

let of_json value =
  match value with
  | `Assoc fields when Option.is_none (Addon_records_json.repeated (List.map fst fields)) ->
    let* request_id = string fields "request_id" in
    (match List.assoc_opt "kind" fields with
     | Some (`String "read_records") ->
       let* source_id = string fields "source_id" in
       let* position = position fields in
       Ok (Read_records { request_id; source_id; position })
     | Some (`String "read_file") ->
       let* source_id = string fields "source_id" in
       let* commit = string fields "commit" in
       let* path = string fields "path" in
       Ok (Read_file { request_id; source_id; commit; path })
     | Some (`String "read_result") ->
       let* original_request_id = string fields "original_request_id" in
       let* source_id = nullable_string fields "source_id" in
       let* sha256 = string fields "sha256" in
       let* offset = match List.assoc_opt "offset" fields with
         | Some (`Int offset) -> Ok offset
         | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None ->
           refuse "has no integer offset" in
       Ok (Read_result { request_id; original_request_id; source_id; sha256; offset })
     | Some ((`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as other) ->
       refuse ("is of kind " ^ Addon_records_json.repr other)
     | None -> refuse "has no kind")
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse "is not an object with distinct keys"
