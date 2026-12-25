(* A page must never itself be large enough to spill. An official-client CLI
   writes an oversized tool result to a file under its own session directory,
   which a Keeper cannot open, so a page returned at that size would be an
   unreadable answer to a request for unreadable content — the loop #32748
   closed.

   Both bounds are therefore the narrower of the two lane ceilings, not the
   lane's own. The advertised schema is built once for every Keeper, before a
   turn resolves which runtime executes it, so a page bound that varied by
   lane could not be declared. [config/tools/keeper_artifact_read.toml]
   carries these same numbers as the wire contract and
   [test_keeper_runtime_schemas_toml_parity] pins it against them. *)
let default_max_bytes = Common.max_tool_result_wire_bytes
let maximum_max_bytes = Common.max_tool_result_wire_bytes
let minimum_max_bytes = 1

type request =
  { sha256 : string
  ; offset : int
  ; max_bytes : int
  }

type page_encoding =
  | Utf_8
  | Base64

type page =
  { sha256 : string
  ; offset : int
  ; next_offset : int
  ; total_bytes : int
  ; eof : bool
  ; encoding : page_encoding
  ; content : string
  }

let minimum_offset = 0

(** Why an integer-typed request field could not be read. [Yojson.Safe]
    parses an integer literal that does not fit a native [int] into
    [`Intlit], which this parser has always rejected — naming that case
    keeps it distinguishable from "not an integer at all". *)
type invalid_integer_field =
  | Not_an_integer of { kind : string }
  | Literal_out_of_int_range of { literal : string }
  | Literal_not_a_json_integer of { literal : string }
  | Below_minimum of
      { value : int
      ; minimum : int
      }
  | Above_maximum of
      { value : int
      ; maximum : int
      }

(** Which field of an artifact-read request failed, and why. Every
    rejection carries its own field so the caller is never told to fix
    [sha256] when [sha256] was correct. *)
type invalid_request =
  | Not_an_object of { kind : string }
  | Sha256_missing
  | Sha256_not_a_string of { kind : string }
  | Sha256_malformed of Tool_output.invalid_sha256
  | Offset_invalid of invalid_integer_field
  | Max_bytes_invalid of invalid_integer_field
  | Contains_not_a_string of { kind : string }
  | Contains_empty
  | Contains_too_long of
      { bytes : int
      ; maximum : int
      }
  | Ignore_case_not_a_boolean of { kind : string }
  | Max_matches_invalid of invalid_integer_field
  | Search_field_without_contains of { field : string }
  | Filter_not_a_string of { kind : string }
  | Filter_empty
  | Filter_too_long of
      { bytes : int
      ; maximum : int
      }
  | Field_with_filter of { field : string }

let invalid_integer_field_to_string ~field = function
  | Not_an_integer { kind } ->
    Printf.sprintf "%s must be an integer, got %s" field kind
  | Literal_out_of_int_range { literal } ->
    Printf.sprintf
      "%s integer literal %s is outside the native integer range"
      field
      literal
  | Literal_not_a_json_integer { literal } ->
    Printf.sprintf
      "%s must be a JSON integer, got the unparsed integer literal %s"
      field
      literal
  | Below_minimum { value; minimum } ->
    Printf.sprintf "%s %d is below minimum %d" field value minimum
  | Above_maximum { value; maximum } ->
    Printf.sprintf "%s %d exceeds maximum %d" field value maximum
;;

let invalid_request_to_string = function
  | Not_an_object { kind } -> Printf.sprintf "expected an object, got %s" kind
  | Sha256_missing -> "sha256 is required"
  | Sha256_not_a_string { kind } ->
    Printf.sprintf "sha256 must be a string, got %s" kind
  | Sha256_malformed invalid ->
    Printf.sprintf
      "sha256 is malformed: %s"
      (Tool_output.invalid_sha256_to_string invalid)
  | Offset_invalid detail -> invalid_integer_field_to_string ~field:"offset" detail
  | Max_bytes_invalid detail ->
    invalid_integer_field_to_string ~field:"max_bytes" detail
  | Contains_not_a_string { kind } ->
    Printf.sprintf "contains must be a string, got %s" kind
  | Contains_empty -> "contains must not be empty"
  | Contains_too_long { bytes; maximum } ->
    Printf.sprintf "contains is %d bytes, over the maximum %d" bytes maximum
  | Ignore_case_not_a_boolean { kind } ->
    Printf.sprintf "ignore_case must be a boolean, got %s" kind
  | Max_matches_invalid detail ->
    invalid_integer_field_to_string ~field:"max_matches" detail
  | Search_field_without_contains { field } ->
    Printf.sprintf "%s only applies together with contains" field
  | Filter_not_a_string { kind } -> Printf.sprintf "filter must be a string, got %s" kind
  | Filter_empty -> "filter must not be empty"
  | Filter_too_long { bytes; maximum } ->
    Printf.sprintf "filter is %d bytes, over the maximum %d" bytes maximum
  | Field_with_filter { field } ->
    Printf.sprintf
      "%s cannot be combined with filter, which always reads the whole result"
      field
;;

let sha256_of_fields fields =
  match List.assoc_opt "sha256" fields with
  | None -> Error Sha256_missing
  | Some (`String value) ->
    (match Tool_output.validate_sha256 value with
     | Ok () -> Ok value
     | Error invalid -> Error (Sha256_malformed invalid))
  | Some other -> Error (Sha256_not_a_string { kind = Json_util.kind_name other })
;;

(** Read one bounded integer field. [`Intlit] is matched explicitly rather
    than swept into a wildcard: it is a distinct condition (an integer the
    wire carried but OCaml cannot hold natively), and it stays rejected. *)
let bounded_integer_of_fields fields ~field ~default ~minimum ~maximum =
  let bounded value =
    if value < minimum
    then Error (Below_minimum { value; minimum })
    else if value > maximum
    then Error (Above_maximum { value; maximum })
    else Ok value
  in
  match List.assoc_opt field fields with
  | None -> Ok default
  | Some (`Int value) -> bounded value
  | Some (`Intlit literal) ->
    (match int_of_string_opt literal with
     | None -> Error (Literal_out_of_int_range { literal })
     | Some _ -> Error (Literal_not_a_json_integer { literal }))
  | Some other -> Error (Not_an_integer { kind = Json_util.kind_name other })
;;

let max_bytes_of_fields fields =
  bounded_integer_of_fields
    fields
    ~field:"max_bytes"
    ~default:default_max_bytes
    ~minimum:minimum_max_bytes
    ~maximum:maximum_max_bytes
  |> Result.map_error (fun detail -> Max_bytes_invalid detail)
;;

let request_of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* sha256 = sha256_of_fields fields in
    let* offset =
      bounded_integer_of_fields
        fields
        ~field:"offset"
        ~default:minimum_offset
        ~minimum:minimum_offset
        ~maximum:max_int
      |> Result.map_error (fun detail -> Offset_invalid detail)
    in
    let* max_bytes = max_bytes_of_fields fields in
    Ok { sha256; offset; max_bytes }
  | other -> Error (Not_an_object { kind = Json_util.kind_name other })
;;

let invalid_input message =
  Keeper_tool_execution.failure
    ~class_:Tool_result.Policy_rejection
    (Yojson.Safe.to_string
       (`Assoc
          [ "ok", `Bool false
          ; "error", `String "invalid_artifact_read"
          ; "message", `String message
          ]))
;;

let artifact_missing message =
  Keeper_tool_execution.failure
    ~class_:(Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Absent)
    (Yojson.Safe.to_string
       (`Assoc
          [ "ok", `Bool false
          ; "error", `String "artifact_not_found"
          ; "message", `String message
          ]))
;;

let storage_failure ?(class_ = Tool_result.Runtime_failure) message =
  Keeper_tool_execution.failure
    ~class_
    (Yojson.Safe.to_string
       (`Assoc
          [ "ok", `Bool false
          ; "error", `String "artifact_read_failed"
          ; "message", `String message
          ]))
;;

let valid_utf8_prefix_length = Keeper_artifact_search.valid_utf8_prefix_length

let page_of_slice (request : request) ~total_bytes requested_bytes =
  if request.offset > total_bytes
  then
    Error
      (Printf.sprintf
         "offset %d exceeds artifact size %d"
         request.offset
         total_bytes)
  else
    let requested_length = String.length requested_bytes in
    let utf8_prefix_length = valid_utf8_prefix_length requested_bytes in
    let consumed_bytes, encoding, content =
      if requested_length = 0
      then 0, Utf_8, ""
      else if utf8_prefix_length > 0
      then
        ( utf8_prefix_length
        , Utf_8
        , String.sub requested_bytes 0 utf8_prefix_length )
      else requested_length, Base64, Base64.encode_string requested_bytes
    in
    let next_offset = request.offset + consumed_bytes in
    Ok
      { sha256 = request.sha256
      ; offset = request.offset
      ; next_offset
      ; total_bytes
      ; eof = next_offset = total_bytes
      ; encoding
      ; content
      }
;;

let page_to_json page =
  `Assoc
    [ "ok", `Bool true
    ; "sha256", `String page.sha256
    ; "offset", `Int page.offset
    ; "next_offset", `Int page.next_offset
    ; "total_bytes", `Int page.total_bytes
    ; "eof", `Bool page.eof
    ; ( "encoding"
      , `String
          (match page.encoding with
           | Utf_8 -> "utf-8"
           | Base64 -> "base64") )
    ; "content", `String page.content
    ]
;;

let page_of_slice_within_output_budget ?(envelope = Fun.id) request ~total_bytes requested_bytes =
  let candidate length =
    page_of_slice
      request
      ~total_bytes
      (String.sub requested_bytes 0 length)
  in
  let fits page =
    page |> page_to_json |> envelope |> Yojson.Safe.to_string |> String.length
    <= Common.max_tool_result_wire_bytes
  in
  match candidate 0 with
  | Error _ as error -> error
  | Ok empty_page when not (fits empty_page) ->
    Error "artifact page metadata exceeds the model-output budget"
  | Ok empty_page ->
    let rec search low high best =
      if low > high
      then
        if best.next_offset = best.offset && not best.eof
        then Error "page envelope leaves no room for source bytes"
        else Ok best
      else
        let midpoint = low + ((high - low) / 2) in
        match candidate midpoint with
        | Error _ as error -> error
        | Ok page ->
          if fits page
          then search (midpoint + 1) high page
          else search low (midpoint - 1) best
    in
    search 1 (String.length requested_bytes) empty_page
;;

let page ?envelope (request : request) bytes =
  if request.offset < minimum_offset || request.max_bytes < minimum_max_bytes
     || request.max_bytes > maximum_max_bytes then Error "invalid page bounds"
  else
  let total_bytes = String.length bytes in
  let available = max 0 (total_bytes - request.offset) in
  let requested_length = min request.max_bytes available in
  let requested_bytes =
    if request.offset > total_bytes
    then ""
    else String.sub bytes request.offset requested_length
  in
  page_of_slice_within_output_budget ?envelope request ~total_bytes requested_bytes
;;

(* A search reads the same artifact a page does, but asks where a text occurs
   instead of for its bytes. It is declared after [page] so the record fields
   it shares with [request] and [page] do not change how their code reads. *)
type search =
  { sha256 : string
  ; offset : int
  ; needle : string
  ; ignore_case : bool
  ; max_matches : int
  ; max_bytes : int
  }

type filter =
  { sha256 : string
  ; program : string
  }

type operation =
  | Read_page of request
  | Search_text of search
  | Filter_whole of filter

let needle_of_json = function
  | `String "" -> Error Contains_empty
  | `String needle ->
    let bytes = String.length needle in
    if bytes > Keeper_artifact_search.maximum_needle_bytes
    then
      Error
        (Contains_too_long { bytes; maximum = Keeper_artifact_search.maximum_needle_bytes })
    else Ok needle
  | other -> Error (Contains_not_a_string { kind = Json_util.kind_name other })
;;

let ignore_case_of_fields fields =
  match List.assoc_opt "ignore_case" fields with
  | None -> Ok false
  | Some (`Bool value) -> Ok value
  | Some other -> Error (Ignore_case_not_a_boolean { kind = Json_util.kind_name other })
;;

let search_of_fields fields ~contains =
  let open Result.Syntax in
  let* sha256 = sha256_of_fields fields in
  let* offset =
    bounded_integer_of_fields
      fields
      ~field:"offset"
      ~default:minimum_offset
      ~minimum:minimum_offset
      ~maximum:max_int
    |> Result.map_error (fun detail -> Offset_invalid detail)
  in
  let* needle = needle_of_json contains in
  let* ignore_case = ignore_case_of_fields fields in
  let* max_matches =
    bounded_integer_of_fields
      fields
      ~field:"max_matches"
      ~default:Keeper_artifact_search.default_max_matches
      ~minimum:Keeper_artifact_search.minimum_max_matches
      ~maximum:Keeper_artifact_search.maximum_max_matches
    |> Result.map_error (fun detail -> Max_matches_invalid detail)
  in
  let* max_bytes = max_bytes_of_fields fields in
  Ok (Search_text { sha256; offset; needle; ignore_case; max_matches; max_bytes })
;;

let filter_of_fields fields ~program =
  let open Result.Syntax in
  let* () =
    match
      List.find_opt
        (fun field -> List.mem_assoc field fields)
        [ "offset"; "max_bytes"; "contains"; "ignore_case"; "max_matches" ]
    with
    | Some field -> Error (Field_with_filter { field })
    | None -> Ok ()
  in
  let* sha256 = sha256_of_fields fields in
  match program with
  | `String "" -> Error Filter_empty
  | `String program ->
    let bytes = String.length program in
    let maximum = Keeper_artifact_filter.maximum_filter_bytes in
    if bytes > maximum
    then Error (Filter_too_long { bytes; maximum })
    else Ok (Filter_whole { sha256; program })
  | other -> Error (Filter_not_a_string { kind = Json_util.kind_name other })
;;

(* [filter] makes the request a filter. [contains] makes the request a search. Its companions without it
   are refused by name: a field that is accepted and then has no effect would
   read as an answer to a question it did not ask. *)
let operation_of_json json =
  let page_request () = Result.map (fun request -> Read_page request) (request_of_json json) in
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "filter" fields, List.assoc_opt "contains" fields with
     | Some program, (Some _ | None) -> filter_of_fields fields ~program
     | None, Some contains -> search_of_fields fields ~contains
     | None, None ->
       (match
          List.find_opt (fun field -> List.mem_assoc field fields) [ "ignore_case"; "max_matches" ]
        with
        | Some field -> Error (Search_field_without_contains { field })
        | None -> page_request ()))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> page_request ()
;;

(* One line per hit: the byte offset of the line, a tab, the line. The offset
   goes straight into a page read to see what surrounds the hit. A line that
   was cut says how much was cut. *)
let search_hit_line (hit : Keeper_artifact_search.hit) =
  let cut = hit.line_bytes - String.length hit.text in
  if cut > 0
  then Printf.sprintf "%d\t%s …(+%d bytes)" hit.offset hit.text cut
  else Printf.sprintf "%d\t%s" hit.offset hit.text
;;

let search_content (hits : Keeper_artifact_search.hit list) =
  String.concat "\n" (List.map search_hit_line hits)
;;

(* Same fields as a page, so a search result reads like one. [match_count] and
   [skipped_lines] are the additions. *)
let search_to_json
      (search : search)
      ~total_bytes
      ~skipped_lines
      ~next_offset
      (hits : Keeper_artifact_search.hit list)
  =
  `Assoc
    ([ "ok", `Bool true
     ; "sha256", `String search.sha256
     ; "offset", `Int search.offset
     ; "next_offset", `Int next_offset
     ; "total_bytes", `Int total_bytes
     ; "eof", `Bool (next_offset >= total_bytes)
     ; "encoding", `String "utf-8"
     ; "content", `String (search_content hits)
     ; "match_count", `Int (List.length hits)
     ]
     @ (if skipped_lines > 0 then [ "skipped_lines", `Int skipped_lines ] else []))
;;

(* [content] stays within the caller's [max_bytes], and the whole result under
   the wire ceiling, or it would itself spill into a file the Keeper cannot
   open. When the hits do not fit, the last ones are dropped and [next_offset]
   moves back to the first dropped line, so the next call finds it again and
   nothing is skipped. A first hit that does not fit alone has its text cut,
   and its line says how much: dropping it would answer with the same
   [next_offset] for ever. *)
let search_page (search : search) (outcome : Keeper_artifact_search.outcome) =
  let render kept =
    let next_offset =
      match List.nth_opt outcome.hits (List.length kept) with
      | Some (dropped : Keeper_artifact_search.hit) -> dropped.offset
      | None -> outcome.next_offset
    in
    search_to_json
      search
      ~total_bytes:outcome.total_bytes
      ~skipped_lines:outcome.skipped_lines
      ~next_offset
      kept
  in
  let fits kept =
    String.length (search_content kept) <= search.max_bytes
    && String.length (Yojson.Safe.to_string (render kept))
       <= Common.max_tool_result_wire_bytes
  in
  let with_text_bytes (hit : Keeper_artifact_search.hit) bytes =
    let head = String.sub hit.text 0 bytes in
    { hit with
      Keeper_artifact_search.text = String.sub head 0 (valid_utf8_prefix_length head)
    }
  in
  let content_bytes hit = String.length (search_content [ hit ]) in
  let rec cut_to_fit (hit : Keeper_artifact_search.hit) bytes =
    let cut = with_text_bytes hit bytes in
    if fits [ cut ]
    then Ok (render [ cut ])
    else if bytes = 0
    then
      Error
        (Printf.sprintf
           "max_bytes %d cannot hold one matching line; the next one needs at least %d"
           search.max_bytes
           (min (content_bytes hit) (content_bytes cut)))
    else cut_to_fit hit (bytes - 1)
  in
  let rec fit kept_count =
    let kept = List.filteri (fun index _ -> index < kept_count) outcome.hits in
    if fits kept
    then Ok (render kept)
    else (
      match kept with
      | [] -> Error "search result metadata exceeds the model-output budget"
      | [ hit ] -> cut_to_fit hit (String.length hit.text)
      | _ :: _ :: _ -> fit (kept_count - 1))
  in
  fit (List.length outcome.hits)
;;

type artifact_read_error =
  | Artifact_missing
  | Storage_failed of Tool_blob_store.fetch_error

(* A stored result's marker carries two hashes, and a caller that passes the
   answer fingerprint finds no artifact (#49396). The refusal names the one
   this tool reads.

   A lane observation is the other source of this failure: its
   receipt.output_sha256 digests the whole observation and is not the media's
   own hash. Two conditions decide whether the sentence below fires.
   [artifact_missing_message] is used only for [Artifact_missing], which
   [read_page] returns from [Tool_blob_store.fetch_range] with
   [Ok None] — a well-formed sha256 that no store holds. A malformed handle
   never reaches this sentence; it fails earlier as [invalid_artifact_read] through
   [sha256_of_fields] and [Tool_output.validate_sha256].

   The sentence therefore sends the caller to a tool that can take the handle
   it needs. This tool's only handle argument is [sha256], validated as exactly
   64 lowercase hex characters, so an [att_<sha256>] attachment id (68
   characters) cannot pass here even when the diagnosis is right.
   [keeper_image_read] accepts [att_<sha256>] in its [artifact] argument, which
   is why the sentence names that tool instead of telling the caller to pass an
   attachment id to this one. *)
let artifact_missing_message =
  "artifact does not exist. A stored result's marker names its artifact in \
   sha256=; its answer_sha256= value is an answer fingerprint and names no \
   artifact. If this sha256 is a lane observation's receipt.output_sha256, it \
   digests the whole observation, not the media it carried: read that media \
   with keeper_image_read, passing the attachment_id that a screen tool result \
   named as stored media, or the lane-png URI of a row's evidence with its \
   instance_id and seq."

type stored_page_error =
  | Absent
  | Unreadable of Tool_blob_store.fetch_error
  | Page_not_representable of string

let read_stored_page ?envelope ~base_path (request : request) =
  let store = Tool_blob_store.create ~base_path in
  match
    Tool_blob_store.fetch_range
      store
      ~sha256:request.sha256
      ~offset:request.offset
      ~max_bytes:request.max_bytes
  with
  | Error error -> Error (Unreadable error)
  | Ok None -> Error Absent
  | Ok (Some { content; total_bytes }) ->
    (match page_of_slice_within_output_budget ?envelope request ~total_bytes content with
     | Error message -> Error (Page_not_representable message)
     | Ok page -> Ok page)
;;

(* A caller may hold a text itself, keyed by its digest: a review holds the
   texts its submission recorded. [held] answers with such a text, and [None]
   sends the read to the store. Both are read under the same limits, so an
   answer does not show which one it came from. *)
let read_page ~held ~base_path (request : request) =
  match
    match held request.sha256 with
    | Some text ->
      page request text |> Result.map_error (fun message -> Page_not_representable message)
    | None -> read_stored_page ~base_path request
  with
  | Error (Unreadable error) ->
    storage_failure
      ~class_:(Keeper_blob_lookup_failure.failure_class_of_blob_store_error error)
      (Tool_blob_store.fetch_error_to_string error), None
  | Error Absent -> artifact_missing artifact_missing_message, None
  | Error (Page_not_representable message) -> invalid_input message, None
  | Ok page -> Keeper_tool_execution.success_data (page_to_json page), Some page
;;

let search_artifact ~held ~base_path (search : search) =
  let store = Tool_blob_store.create ~base_path in
  let read ~offset ~max_bytes =
    match held search.sha256 with
    | Some text ->
      (* A start past the end reads nothing, as it does in the store: the scan
         compares it with the total and refuses it. *)
      let total_bytes = String.length text in
      let start = min offset total_bytes in
      Ok (String.sub text start (min max_bytes (total_bytes - start)), total_bytes)
    | None ->
      (match Tool_blob_store.fetch_range store ~sha256:search.sha256 ~offset ~max_bytes with
       | Ok (Some { content; total_bytes }) -> Ok (content, total_bytes)
       | Ok None -> Error Artifact_missing
       | Error error -> Error (Storage_failed error))
  in
  let spec : Keeper_artifact_search.spec =
    { needle = search.needle
    ; ignore_case = search.ignore_case
    ; max_matches = search.max_matches
    ; start = search.offset
    }
  in
  match Keeper_artifact_search.scan ~read spec with
  | Error (Keeper_artifact_search.Read_failed Artifact_missing) ->
    artifact_missing artifact_missing_message
  | Error (Keeper_artifact_search.Read_failed (Storage_failed error)) ->
    storage_failure
      ~class_:(Keeper_blob_lookup_failure.failure_class_of_blob_store_error error)
      (Tool_blob_store.fetch_error_to_string error)
  | Error (Keeper_artifact_search.Offset_past_end { offset; total_bytes }) ->
    invalid_input
      (Printf.sprintf "offset %d exceeds artifact size %d" offset total_bytes)
  | Error (Keeper_artifact_search.Short_read { offset; total_bytes }) ->
    storage_failure
      ~class_:(Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Unreadable)
      (Printf.sprintf "artifact ended early: no bytes at offset %d of %d" offset total_bytes)
  | Ok outcome ->
    (match search_page search outcome with
     | Ok json -> Keeper_tool_execution.success_data json
     | Error message -> invalid_input message)
;;

let filter_refused ?(class_ = Tool_result.Policy_rejection) error message =
  Keeper_tool_execution.failure
    ~class_
    (Yojson.Safe.to_string
       (`Assoc [ "ok", `Bool false; "error", `String error; "message", `String message ]))
;;

let answer_too_long why =
  Printf.sprintf
    "The answer is over the %d bytes one result can hold: %s. Make the filter \
     answer less: count, group, or take a slice such as .[:20]."
    Common.max_tool_result_wire_bytes
    why
;;

let filter_refusal : Keeper_artifact_filter.refusal -> Keeper_tool_execution.t = function
  | Not_compiled reason -> filter_refused "filter_not_compiled" reason
  | Failed reason -> filter_refused "filter_failed" reason
  | Answer_too_long why -> filter_refused "filter_answer_too_long" (answer_too_long why)
  | Memory_exceeded ->
    filter_refused
      "filter_memory_exceeded"
      "The filter needed more memory than one run may use. The result is too \
       large to filter whole or the filter builds too much; read the part you \
       need with contains or offset."
  | Fuel_exceeded ->
    filter_refused
      "filter_work_exceeded"
      "The filter did more work than one run may do. Select before you sort, \
       group or combine."
  | Stopped ->
    filter_refused
      "filter_stopped"
      "The filter was stopped. The usual causes are a definition that calls \
       itself without an end, a result nested thousands of levels deep, and \
       halt."
;;

let filter_artifact ~held ~base_path ({ sha256; program } : filter) =
  Keeper_artifact_filter.with_slot (fun () ->
    match
      match held sha256 with
      | Some text -> Ok (Some text)
      | None ->
        (* The whole result is read and hashed: a host thread's work. *)
        Systhread_host.run ~label:"artifact-filter-read" (fun () ->
          Tool_blob_store.fetch_bounded
            (Tool_blob_store.create ~base_path)
            ~sha256
            ~max_bytes:(Env_config_keeper.KeeperResultFilter.memory_bytes ()))
    with
    | Ok None -> artifact_missing artifact_missing_message
    | Error (Tool_blob_store.Too_large _) -> filter_refusal Memory_exceeded
    | Error
        (( Tool_blob_store.Invalid_sha256 _
         | Tool_blob_store.Owned_read_failed _
         | Tool_blob_store.Invalid_max_bytes _
         | Tool_blob_store.Integrity_mismatch _ ) as error) ->
      storage_failure
        ~class_:(Keeper_blob_lookup_failure.failure_class_of_blob_store_error error)
        (Tool_blob_store.fetch_error_to_string error)
    | Ok (Some content) ->
      (match
         Keeper_artifact_filter.run
           ~base_path
           ~answer_bytes:Common.max_tool_result_wire_bytes
           ~filter:program
           content
       with
       | Error (Not_installed reason) ->
         filter_refused
           ~class_:Tool_result.Runtime_failure
           "filter_unavailable"
           (reason ^ ". Read it with contains or offset instead.")
       | Error (Program_failed reason) ->
         filter_refused
           ~class_:Tool_result.Runtime_failure
           "filter_unavailable"
           (Keeper_artifact_filter.program_name ^ " failed: " ^ reason)
       | Ok (Refused refusal) -> filter_refusal refusal
       | Ok (Answer { input; content = answer }) ->
         let json =
           `Assoc
             [ "ok", `Bool true
             ; "sha256", `String sha256
             ; "total_bytes", `Int (String.length content)
             ; "read_as", `String (Keeper_artifact_filter.input_to_string input)
             ; "content", `String answer
             ]
         in
         let wire_bytes = String.length (Yojson.Safe.to_string json) in
         if wire_bytes > Common.max_tool_result_wire_bytes
         then
           filter_refusal
             (Answer_too_long (Printf.sprintf "it is %d bytes written as JSON" wire_bytes))
         else Keeper_tool_execution.success_data json))
;;

let answer ~held ~base_path ~args =
  match operation_of_json args with
  | Error invalid -> invalid_input (invalid_request_to_string invalid), None
  | Ok (Read_page request) -> read_page ~held ~base_path request
  | Ok (Search_text search) -> search_artifact ~held ~base_path search, None
  | Ok (Filter_whole filter) -> filter_artifact ~held ~base_path filter, None
;;

let handle_with_page ~base_path ~args = answer ~held:(fun _ -> None) ~base_path ~args
;;

let handle ~base_path ~args = fst (handle_with_page ~base_path ~args)
;;

let handle_held ~held ~base_path ~args = fst (answer ~held ~base_path ~args)
;;

module For_testing = struct
  let request_of_json = request_of_json
  let operation_of_json = operation_of_json
  let page request bytes = page request bytes
  let page_to_json = page_to_json
  let search_page = search_page
end
