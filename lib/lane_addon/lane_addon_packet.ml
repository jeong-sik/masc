open Lane_addon_types
open Result.Syntax
let text = function `String value when String.trim value <> "" -> Ok value
  | _ -> Error "expected a non-blank string"
(* An artifact's media type picks, once, how the host retains its bytes: a PNG
   file, a WAV file, or the JSON blob every other artifact has always been
   (#49804). *)
type retained_as = Png_file | Wav_file | Json_blob
let retained_as = function
  | "image/png" -> Png_file
  | "audio/wav" -> Wav_file
  | _ -> Json_blob
(* Whether an artifact's bytes have to stay after the records of the instance
   that sent them are gone. Only the package knows: a log somebody exported has
   to stay, one of many frames of a machine has not. *)
let preserve_of fields = match List.assoc_opt "preserve" fields with
  | None -> Ok false
  | Some (`Bool preserve) -> Ok preserve
  | Some _ -> Error "artifact preserve must be a boolean"
let decode ?store json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"Add-on packet"
      ~required:["rows"; "coverage"]
      ~optional:["artifacts"]
      json
  in
  let packet_artifacts = Option.value (List.assoc_opt "artifacts" fields) ~default:(`List []) in
  let* artifacts = match packet_artifacts with
    | `List values -> Masc_result_list.map (fun value ->
        let* fields =
          Json_decode_fields.object_fields
            ~context:"Add-on artifact"
            ~required:["id"; "mime_type"; "data_base64"]
            ~optional:["preserve"]
            value
        in
        let* preserve = preserve_of fields in
        let* id = text (List.assoc "id" fields) in
        let* mime = text (List.assoc "mime_type" fields) in
        let* encoded = match List.assoc "data_base64" fields with
          | `String value -> Ok value | _ -> Error "artifact data_base64 must be a string" in
        let* bytes = Base64.decode encoded |> Result.map_error (fun (`Msg message) -> message) in
        let retain write store bytes =
          let* reference = write store bytes in
          if preserve then Lane_addon_store.preserve store reference else Ok () in
        if Base64.encode_string bytes <> encoded then Error "artifact bytes require canonical padded base64"
        else match retained_as mime with
          | Png_file -> Ok (id, bytes, Lane_addon_store.png_blob_reference bytes, retain Lane_addon_store.write_png_blob)
          | Wav_file -> Ok (id, bytes, Lane_addon_store.wav_blob_reference bytes, retain Lane_addon_store.write_wav_blob)
          | Json_blob -> Ok (id, bytes, Lane_addon_store.blob_reference bytes, retain Lane_addon_store.write_blob)) values
    | _ -> Error "artifacts must be an array" in
  let ids = List.map (fun (id, _, _, _) -> id) artifacts in
  let* () = if List.length ids = List.length (List.sort_uniq String.compare ids) then Ok ()
    else Error "duplicate artifact identity" in
  let resolve = function
    | `Assoc ["artifact_id", value] ->
        let* id = text value in
        (match List.find_opt (fun (key, _, _, _) -> key = id) artifacts with
         | None -> Error ("unknown row artifact_id: " ^ id)
         | Some (_, _, reference, _) -> Ok (`Assoc ["uri", `String reference.uri;
             "sha256", Option.fold ~none:`Null ~some:(fun value -> `String value) reference.sha256]))
    | `Assoc fields as reference when not (List.mem_assoc "artifact_id" fields) -> Ok reference
    | _ -> Error "evidence requires an artifact_id or URI and SHA-256 reference" in
  let* rows = match List.assoc "rows" fields with
    | `List values -> Masc_result_list.map (function
        | `Assoc fields ->
            let* evidence = match List.assoc_opt "evidence" fields with
              | Some (`List references) -> Masc_result_list.map resolve references
              | _ -> Error "row evidence must be an array" in
            (* Replace only after checking duplicates; the ordinary row decoder
               must still see malformed producer fields. *)
            if List.length (List.filter (fun (name, _) -> name = "evidence") fields) <> 1
            then Error "duplicate row evidence field"
            else Ok (`Assoc (List.map (fun (name, value) ->
              if name = "evidence" then name, `List evidence else name, value) fields))
        | _ -> Error "row must be an object") values
    | _ -> Error "rows must be an array" in
  let* output = output_of_json (`Assoc ["rows", `List rows; "coverage", List.assoc "coverage" fields]) in
  let* () = match store, artifacts with
    | None, [] -> Ok ()
    | None, _ -> Error "artifact bytes require the host's owned artifact store"
    | Some store, _ -> Masc_result_list.iter (fun (_, bytes, _, write) -> write store bytes) artifacts in
  Ok output
