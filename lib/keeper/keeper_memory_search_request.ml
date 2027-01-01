type source = Current | Absorbed | Dropped | History | All [@@deriving enumerate]

let source_name = function
  | Current -> "current"
  | Absorbed -> "absorbed"
  | Dropped -> "dropped"
  | History -> "history"
  | All -> "all"
;;

let source_names = List.map source_name all_of_source

let source_of_string raw =
  let key = String.trim (String.lowercase_ascii raw) in
  List.find_opt (fun source -> String.equal key (source_name source)) all_of_source
;;

type cursor_error = Invalid | Unsupported_scope
type intent = Lookup | Question of string

type t =
  { query : string
  ; intent : intent
  ; limit : int
  ; source : source
  ; cursor : ((string * int) option, cursor_error) result
  }

(* The cursor names a current corpus and a position in its ordered answer.
   It carries no fact bodies and never authorizes mutation. *)
let current_cursor_of_json = function
  | None -> Ok None
  | Some (`String raw) ->
    (match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
     | Error _ -> Error Invalid
     | Ok bytes ->
       (match Yojson.Safe.from_string bytes with
        | exception Yojson.Json_error _ -> Error Invalid
        | json ->
          (match
             Json_decode_fields.object_fields
               ~context:"memory search cursor"
               ~required:[ "revision"; "offset" ]
               json
           with
           | Error _ -> Error Invalid
           | Ok fields ->
             (match List.assoc "revision" fields, List.assoc "offset" fields with
              | `String previous, `Int offset when offset > 0 -> Ok (Some (previous, offset))
              | _ -> Error Invalid))))
  | _ -> Error Invalid
;;

let current_page_cursor ~revision ~offset =
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
    (Yojson.Safe.to_string
       (`Assoc [ "revision", `String revision; "offset", `Int offset ]))
;;

let max_results = 10

(* A blank query deliberately browses the stores. Treating a missing or
   malformed query as blank could revalidate and withdraw unrelated files. *)
let parse args =
  let error_json = Keeper_tool_shared_runtime.error_json in
  let open Result.Syntax in
  let invalid message =
    error_json ~fields:[ "error_kind", `String "invalid_memory_search_arguments" ] message
  in
  let* fields =
    Json_decode_fields.object_fields ~context:"keeper_memory_search"
      ~required:[ "query" ] ~optional:[ "source"; "limit"; "cursor"; "question" ] args
    |> Result.map_error invalid
  in
  let* query =
    match List.assoc "query" fields with
    | `String text -> Ok (String.trim text)
    | _ -> Error (invalid "query must be a string")
  in
  let* limit =
    match List.assoc_opt "limit" fields with
    | None -> Ok 5
    | Some (`Int n) when n >= 1 && n <= max_results -> Ok n
    | Some _ -> Error (invalid (Printf.sprintf "limit must be an integer from 1 through %d" max_results))
  in
  let* source =
    match List.assoc_opt "source" fields with
    | None -> Ok Current
    | Some value ->
      let parsed, raw =
        match value with
        | `String text -> source_of_string text, text
        | _ -> None, Yojson.Safe.to_string value
      in
      (match parsed with
       | Some scope -> Ok scope
       | None ->
         Error
           (error_json
              ~fields:
                [ "error_kind", `String "invalid_memory_search_source"
                ; "provided_source", `String raw
                ; "supported_sources", `List (List.map (fun s -> `String s) source_names)
                ]
              "invalid keeper_memory_search source"))
  in
  let cursor =
    match source, List.assoc_opt "cursor" fields with
    | Current, value -> current_cursor_of_json value
    | (Absorbed | Dropped | History | All), None -> Ok None
    | (Absorbed | Dropped | History | All), Some _ -> Error Unsupported_scope
  in
  let* intent =
    match List.assoc_opt "question" fields with
    | None -> Ok Lookup
    | Some _ when limit < 2 ->
      Error (invalid "A question needs room for both sides of a conflict. Set limit to at least 2.")
    | Some value ->
      let text name value =
        Argument_shape.read Argument_shape.text name value |> Result.map_error invalid
      in
      let* question = text "question" value in
      let* _ = text "query" (`String query) in
      (match source, cursor with
       | Current, Ok None -> Ok (Question question)
       | Current, (Ok (Some _) | Error _) | (History | Absorbed | Dropped | All), _ ->
         Error (invalid "A question searches ordinary current memory without a cursor."))
  in
  Ok { query; intent; limit; source; cursor }
;;

let event_kind request =
  if String.equal request.query ""
  then Keeper_memory_os_events.Browsed
  else Keeper_memory_os_events.Retrieved { query = request.query }
;;

type captured =
  { request : t
  ; retrieval : Yojson.Safe.t option
  ; matches : Yojson.Safe.t list
  }

let page_agrees fields = function
  | Error (Invalid | Unsupported_scope) -> false
  | Ok cursor ->
    let offset = match cursor with None -> 0 | Some (_, at) -> at in
    let same_revision = match cursor with
      | None -> true
      | Some (revision, _) -> List.assoc_opt "revision" fields = Some (`String revision)
    in
    same_revision &&
    (match List.assoc_opt "selection_evidence" fields with
     | None -> Option.is_none cursor
     | Some (`Assoc evidence) -> List.assoc_opt "page_offset" evidence = Some (`Int offset)
     | Some _ -> false)
;;

let captured ~input ~payload =
  match parse input, payload with
  | Ok request, `Assoc fields
    when List.assoc_opt "query" fields = Some (`String request.query)
         && List.assoc_opt "question" fields =
            (match request.intent with Lookup -> None | Question text -> Some (`String text))
         && List.assoc_opt "source" fields = Some (`String (source_name request.source))
         && not (List.mem_assoc "error" fields)
         && page_agrees fields request.cursor ->
    (match List.assoc_opt "matches" fields, List.assoc_opt "match_count" fields with
     | Some (`List matches), Some (`Int count)
       when count <= request.limit && List.length matches = count
            && (count = 0 || not (List.mem_assoc "no_match" fields)) ->
       Some { request; retrieval = List.assoc_opt "retrieval_id" fields; matches }
     | _ -> None)
  | Error _, _ | Ok _, _ -> None
;;

let ordinary_event captured ~retrieval_id ~memory_id ~fact_version =
  let current = function
    | `Assoc fields ->
      List.assoc_opt "store" fields = Some (`String Keeper_memory_os_fact_version.store_wire_name)
      && List.assoc_opt "memory_id" fields = Some (`String memory_id)
    | _ -> false
  in
  match captured.request.source with
  | Absorbed | Dropped | History -> None
  | Current | All ->
    if captured.retrieval <> Some (`String retrieval_id) then None
    else
      match List.filter current captured.matches with
      | [ `Assoc fields ] when List.assoc_opt "fact_version" fields = Some (`String fact_version) ->
        (match List.assoc_opt "text" fields with
         | Some (`String claim) when String.equal memory_id (Keeper_memory_os_types.memory_id_of_claim claim) ->
           Some (event_kind captured.request)
         | _ -> None)
      | _ -> None
;;
