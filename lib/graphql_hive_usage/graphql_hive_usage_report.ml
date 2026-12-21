type client =
  { name : string
  ; version : string
  }

type entry =
  { key : string
  ; operation : string
  ; operation_name : string
  ; fields : string list
  }

type record =
  { entry : entry
  ; timestamp_ms : int
  ; duration_ns : int
  ; errors_total : int
  ; client : client option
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
    Some { key = map_key ~operation ~operation_name ~fields; operation; operation_name; fields }
;;

let record entry ~timestamp_ms ~duration_ns ~errors_total ~client =
  { entry; timestamp_ms; duration_ns; errors_total; client }
;;

let timestamp_ms record = record.timestamp_ms

(* The JSON Schema's maximum for execution.errorsTotal. *)
let max_errors_total = 65535

let entry_json entry : Yojson.Safe.t =
  `Assoc
    [ "operation", `String entry.operation
    ; "operationName", `String entry.operation_name
    ; "fields", `List (List.map (fun field -> `String field) entry.fields)
    ]
;;

let client_json { name; version } : Yojson.Safe.t =
  `Assoc [ "name", `String name; "version", `String version ]
;;

let operation_json record : Yojson.Safe.t =
  `Assoc
    ([ "operationMapKey", `String record.entry.key
     ; "timestamp", `Int record.timestamp_ms
     ; ( "execution"
       , `Assoc
           [ "ok", `Bool (record.errors_total = 0)
           ; "duration", `Int record.duration_ns
           ; "errorsTotal", `Int (Int.min record.errors_total max_errors_total)
           ] )
     ]
     @ Option.fold record.client ~none:[] ~some:(fun client ->
       [ "metadata", `Assoc [ "client", client_json client ] ]))
;;

(* Two quotes, a colon and a comma around the key, for both the operation
   and the map entry. *)
let separator_bytes = 8

let record_bytes record =
  String.length (Yojson.Safe.to_string (operation_json record))
  + String.length (Yojson.Safe.to_string (entry_json record.entry))
  + String.length record.entry.key
  + separator_bytes
;;

let max_report_bytes = (15 * 1000 * 1000) - (64 * 1024)

module String_set = Set.Make (String)

let body records =
  let _seen, map =
    List.fold_left
      (fun (seen, map) record ->
         let key = record.entry.key in
         if String_set.mem key seen
         then seen, map
         else String_set.add key seen, (key, entry_json record.entry) :: map)
      (String_set.empty, [])
      records
  in
  Yojson.Safe.to_string
    (`Assoc
        [ "size", `Int (List.length records)
        ; "map", `Assoc (List.rev map)
        ; "operations", `List (List.map operation_json records)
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
