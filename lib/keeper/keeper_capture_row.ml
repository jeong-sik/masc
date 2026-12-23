open Result.Syntax

type fields = (string * Yojson.Safe.t) list

let exact_fields expected fields =
  (* Each row lists distinct keys. Equal cardinality plus membership of every
     key also excludes unknown and duplicate fields, without building a
     filtered list for each key in every retained message and tool schema. *)
  List.length expected = List.length fields
  && List.for_all (fun name -> List.mem_assoc name fields) expected
;;

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error ("missing field " ^ name)
;;

let nonempty_string name = function
  | `String value when not (String.equal value "") -> Ok value
  | `String _ | `Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error (name ^ " must be a non-empty string")
;;

let nonnegative_int name = function
  | `Int value when value >= 0 -> Ok value
  | `Int _ | `Assoc _ | `List _ | `String _ | `Bool _ | `Intlit _ | `Float _ | `Null ->
    Error (name ^ " must be a non-negative integer")
;;

type artifact =
  { art_bytes : int
  ; art_content_ref : string
  }

let artifact_to_json artifact =
  `Assoc
    [ "bytes", `Int artifact.art_bytes
    ; "content_ref", `String artifact.art_content_ref
    ]
;;

let artifact_of_json = function
  | `Assoc fields when exact_fields [ "bytes"; "content_ref" ] fields ->
    let* bytes_json = field "bytes" fields in
    let* bytes = nonnegative_int "artifact.bytes" bytes_json in
    let* content_ref_json = field "content_ref" fields in
    let* content_ref = nonempty_string "artifact.content_ref" content_ref_json in
    Ok { art_bytes = bytes; art_content_ref = content_ref }
  | `Assoc _ -> Error "artifact fields are not exact"
  | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error "artifact must be an object"
;;

module Artifact_key = struct
  type t = string * string

  let compare (left_sha, left_mime) (right_sha, right_mime) =
    match String.compare left_sha right_sha with
    | 0 -> String.compare left_mime right_mime
    | order -> order
  ;;
end

module Artifact_map = Map.Make (Artifact_key)

type artifact_error =
  | Invalid_reference of string
  | Read_failed of string
  | Missing of string
  | Length_mismatch of
      { sha256 : string
      ; expected : int
      ; actual : int
      }

let artifact_error_to_string ~store = function
  | Invalid_reference detail ->
    Printf.sprintf "%s artifact reference is invalid: %s" store detail
  | Read_failed detail -> Printf.sprintf "%s artifact read failed: %s" store detail
  | Missing sha256 -> Printf.sprintf "%s artifact is absent: %s" store sha256
  | Length_mismatch { sha256; expected; actual } ->
    Printf.sprintf
      "%s artifact length mismatch sha256=%s expected=%d actual=%d"
      store
      sha256
      expected
      actual
;;

let artifact_reference artifact =
  match Tool_output.decode_from_agent_core artifact.art_content_ref with
  | Tool_output.Decoded reference when reference.bytes = artifact.art_bytes ->
    Ok reference
  | Tool_output.Decoded reference ->
    Error
      (Invalid_reference
         (Printf.sprintf
            "declared bytes %d do not match marker bytes %d"
            artifact.art_bytes
            reference.bytes))
  | Tool_output.Not_marker ->
    Error (Invalid_reference "value is not an artifact marker")
  | Tool_output.Invalid_marker { detail } ->
    Error (Invalid_reference detail)
;;

type reusable = artifact Artifact_map.t

let reusable artifacts =
  List.fold_left
    (fun reusable artifact ->
       match artifact_reference artifact with
       | Ok reference -> Artifact_map.add (reference.sha256, reference.mime) artifact reusable
       | Error (Invalid_reference _ | Read_failed _ | Missing _ | Length_mismatch _) -> reusable)
    Artifact_map.empty
    artifacts
;;

let store_artifact store ~reusable ~mime payload =
  let bytes_length = String.length (Tool_blob_store.prepared_bytes payload) in
  let sha256 = Tool_blob_store.prepared_sha256 payload in
  match Artifact_map.find_opt (sha256, mime) reusable with
  | Some artifact when artifact.art_bytes = bytes_length -> artifact, reusable
  | Some _ | None ->
    let reference =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Tool_blob_store.put_prepared_durable_reuse store ~payload ~mime)
    in
    let reference = Tool_output.with_preview reference "" in
    let artifact =
      { art_bytes = bytes_length
      ; art_content_ref =
          Tool_output.encode_for_agent_core (Tool_output.Stored reference)
      }
    in
    artifact, Artifact_map.add (sha256, mime) artifact reusable
;;

let fetch_artifact store artifact =
  let* reference = artifact_reference artifact in
  match Tool_blob_store.fetch store ~sha256:reference.sha256 with
  | Error error ->
    Error
      (Read_failed (Tool_blob_store.fetch_error_to_string error))
  | Ok None -> Error (Missing reference.sha256)
  | Ok (Some content) when String.length content = artifact.art_bytes ->
    Ok (reference.sha256, content)
  | Ok (Some content) ->
    Error
      (Length_mismatch
         { sha256 = reference.sha256
         ; expected = artifact.art_bytes
         ; actual = String.length content
         })
;;
