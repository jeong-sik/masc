type client =
  { name : string
  ; version : string
  }

let client_name_header = "x-graphql-client-name"
let client_version_header = "x-graphql-client-version"
let client_name_headers = [ client_name_header; "graphql-client-name" ]
let client_version_headers = [ client_version_header; "graphql-client-version" ]

let control_byte c = Char.code c < 0x20 || Char.code c = 0x7f

let client_value ~max_bytes value =
  String.length value <= max_bytes
  && String.is_valid_utf_8 value
  && not (String.exists control_byte value)
;;

let client_of_headers ~max_bytes header =
  let first names = List.find_map header names in
  match first client_name_headers, first client_version_headers with
  | Some name, Some version when client_value ~max_bytes name && client_value ~max_bytes version ->
    Some { name; version }
  | Some _, Some _ | None, (None | Some _) | Some _, None -> None
;;

let client_bytes { name; version } = String.length name + String.length version

type entry =
  { key : string
  ; operation : string
  ; operation_name : string
  ; fields : string list
  ; entry_bytes : int
  }

type record =
  { entry : entry
  ; operation_bytes : int
  ; timestamp_ms : int
  ; duration_ns : int
  ; errors_total : int
  ; client : client option
  ; document_id : string option
  }

(* usage.js:180 names an operation with no name this way. *)
let anonymous = "anonymous"

let first_operation_name (document : Graphql_parser.document) =
  List.find_map
    (fun (definition : Graphql_parser.definition) ->
       match definition with
       | Operation operation -> Some operation.name
       | Fragment _ -> None)
    document
  |> Option.join
;;

(* The normalized text, names and coordinates hold no newline, so joining
   them with one keeps distinct entries distinct. SHA-1 hex, the form of the
   reference key. *)
let entry_json ~operation ~operation_name ~fields : Yojson.Safe.t =
  `Assoc
    [ "operation", `String operation
    ; "operationName", `String operation_name
    ; "fields", `List (List.map (fun field -> `String field) fields)
    ]
;;

(* The JSON Schema's maximum for execution.errorsTotal. *)
let max_errors_total = 65535

let client_json { name; version } : Yojson.Safe.t =
  `Assoc [ "name", `String name; "version", `String version ]
;;

let operation_json ~key ~timestamp_ms ~duration_ns ~errors_total ~client ~document_id : Yojson.Safe.t =
  (* usage.js:260-267: an operation with a document id carries no client. *)
  let sender =
    match document_id with
    | Some id -> [ "persistedDocumentHash", `String id ]
    | None ->
      Option.fold client ~none:[] ~some:(fun client ->
        [ "metadata", `Assoc [ "client", client_json client ] ])
  in
  `Assoc
    ([ "operationMapKey", `String key
     ; "timestamp", `Int timestamp_ms
     ; ( "execution"
       , `Assoc
           [ "ok", `Bool (errors_total = 0)
           ; "duration", `Int duration_ns
           ; "errorsTotal", `Int (Int.min errors_total max_errors_total)
           ] )
     ]
     @ sender)
;;

(* Two quotes, a colon and a comma around a map key; one comma after an
   operation. *)
let map_key_separator_bytes = 4
let operation_separator_bytes = 1

let map_key ~operation ~operation_name ~fields =
  Digestif.SHA1.(to_hex (digest_string (String.concat "\n" (operation :: operation_name :: fields))))
;;

let entry ~request_operation_name ~document ~coordinates =
  let operation_name =
    match request_operation_name with
    | Some name -> name
    | None -> Option.value (first_operation_name document) ~default:anonymous
  in
  match List.sort_uniq String.compare coordinates with
  | [] -> None
  | fields ->
    let operation = Graphql_hive_normalize.document document in
    let key = map_key ~operation ~operation_name ~fields in
    let entry_bytes =
      String.length key + map_key_separator_bytes
      + String.length (Yojson.Safe.to_string (entry_json ~operation ~operation_name ~fields))
    in
    Some { key; operation; operation_name; fields; entry_bytes }
;;

let record entry ~timestamp_ms ~duration_ns ~errors_total ~client ~document_id =
  let operation_bytes =
    operation_separator_bytes
    + String.length
        (Yojson.Safe.to_string
           (operation_json ~key:entry.key ~timestamp_ms ~duration_ns ~errors_total ~client
              ~document_id))
  in
  { entry; operation_bytes; timestamp_ms; duration_ns; errors_total; client; document_id }
;;

let key record = record.entry.key
let operation_bytes record = record.operation_bytes
let entry_bytes record = record.entry.entry_bytes

let timestamp_ms record = record.timestamp_ms

let max_report_bytes = (15 * 1000 * 1000) - (64 * 1024)

module String_set = Set.Make (String)

let body records =
  let _seen, map =
    List.fold_left
      (fun (seen, map) record ->
         let key = record.entry.key in
         if String_set.mem key seen
         then seen, map
         else (
           let { operation; operation_name; fields; key = _; entry_bytes = _ } = record.entry in
           String_set.add key seen, (key, entry_json ~operation ~operation_name ~fields) :: map))
      (String_set.empty, [])
      records
  in
  Yojson.Safe.to_string
    (`Assoc
        [ "size", `Int (List.length records)
        ; "map", `Assoc (List.rev map)
        ; ( "operations"
          , `List
              (List.map
                 (fun r ->
                   operation_json ~key:r.entry.key ~timestamp_ms:r.timestamp_ms
                     ~duration_ns:r.duration_ns ~errors_total:r.errors_total ~client:r.client
                     ~document_id:r.document_id)
                 records) )
        ])
;;

let request_headers ~token ~request_id =
  [ "Authorization", "Bearer " ^ token
  ; "Content-Type", "application/json"
  ; "X-Usage-API-Version", "2"
  ; "X-Request-Id", request_id
  ]
;;

type answer =
  | Counted of
      { accepted : int
      ; rejected : int
      }
  | Unexpected of string

let count key : Yojson.Safe.t -> (int, string) result = function
  | `Int n when n >= 0 -> Ok n
  | `Int _ | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
    Error (key ^ " is not a count")
;;

let keys_are expected fields =
  List.equal String.equal (List.sort String.compare expected)
    (List.sort String.compare (List.map fst fields))
;;

let read_answer text =
  let ( let* ) = Result.bind in
  let read (json : Yojson.Safe.t) =
    match json with
    | `Assoc fields when keys_are [ "id"; "operations" ] fields ->
      let* () =
        match List.assoc "id" fields with
        | `String _ -> Ok ()
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
          Error "id is not a string"
      in
      (match List.assoc "operations" fields with
       | `Assoc counts when keys_are [ "accepted"; "rejected" ] counts ->
         let* accepted = count "accepted" (List.assoc "accepted" counts) in
         let* rejected = count "rejected" (List.assoc "rejected" counts) in
         Ok (Counted { accepted; rejected })
       | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
         Error "operations is not {accepted, rejected}")
    | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "the body is not {id, operations}"
  in
  match Yojson.Safe.from_string text with
  | json ->
    (match read json with
     | Ok answer -> answer
     | Error reason -> Unexpected reason)
  | exception Yojson.Json_error reason -> Unexpected ("not JSON: " ^ reason)
;;
