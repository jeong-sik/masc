module Digest_set = Set.Make (Agent_core_sha256)

(* A live blob is named either by a tool artifact reference, which carries
   the media type a manifest is recognised by, or by a history [Stored] media
   source, which names only digest and length. *)
type live_reference =
  | Artifact of Tool_output.artifact_ref
  | History_media of Agent_core_base.History.stored

let live_reference_sha256 = function
  | Artifact reference -> reference.Tool_output.sha256
  | History_media stored -> stored.Agent_core_base.History.sha256
;;

module Live_reference_set = Set.Make (struct
  type t = live_reference

  let compare left right =
    match left, right with
    | Artifact left, Artifact right ->
      (match Agent_core_sha256.compare left.Tool_output.sha256 right.Tool_output.sha256 with
       | 0 -> String.compare left.mime right.mime
       | order -> order)
    | History_media left, History_media right ->
      Agent_core_sha256.compare left.Agent_core_base.History.sha256 right.sha256
    | Artifact _, History_media _ -> -1
    | History_media _, Artifact _ -> 1
end)

type mode =
  | Observe_only
  | Delete_previous_candidates

let finder_metadata_name = ".DS_Store"

let is_skippable_scan_name basename =
  Fs_compat.is_unpublished_write_name basename
  || Fs_compat.is_lock_name basename
  || String.equal basename finder_metadata_name

type error =
  | Durable_source_stat_failed of
      { path : string
      ; reason : string
      }
  | Durable_source_read_failed of
      { path : string
      ; reason : string
      }
  | Durable_source_parse_failed of
      { path : string
      ; line : int
      ; detail : string
      }
  | Malformed_artifact_reference of
      { path : string
      ; line : int
      ; offset : int
      ; detail : string
      }
  | Malformed_structured_artifact_reference of
      { path : string
      ; line : int
      ; detail : string
      }
  | Artifact_manifest_read_failed of
      { sha256 : Agent_core_sha256.t
      ; reason : string
      }
  | Artifact_manifest_invalid of
      { sha256 : Agent_core_sha256.t
      ; detail : string
      }
  | Candidate_snapshot_invalid of
      { path : string
      ; detail : string
      }
  | Candidate_snapshot_read_failed of
      { path : string
      ; detail : string
      }
  | Candidate_snapshot_write_failed of
      { path : string
      ; detail : string
      }
  | Blob_listing_failed of Tool_blob_store.list_error
  | Blob_delete_failed of Tool_blob_store.delete_error
  | Scope_place_unreadable of
      { path : string
      ; reason : string
      }

type report =
  { live_references : int
  ; blobs_observed : int
  ; candidates_recorded : int
  ; deleted : int
  ; unclassified : string list
  ; foreign_files : string list
  }

let error_to_string = function
  | Durable_source_stat_failed { path; reason } ->
    Printf.sprintf "durable source stat failed path=%s: %s" path reason
  | Durable_source_read_failed { path; reason } ->
    Printf.sprintf "durable source read failed path=%s: %s" path reason
  | Durable_source_parse_failed { path; line; detail } ->
    Printf.sprintf
      "durable source parse failed path=%s line=%d: %s"
      path
      line
      detail
  | Malformed_artifact_reference { path; line; offset; detail } ->
    Printf.sprintf
      "malformed artifact reference path=%s line=%d offset=%d: %s"
      path
      line
      offset
      detail
  | Malformed_structured_artifact_reference { path; line; detail } ->
    Printf.sprintf
      "malformed structured artifact reference path=%s line=%d: %s"
      path
      line
      detail
  | Artifact_manifest_read_failed { sha256; reason } ->
    Printf.sprintf
      "artifact manifest read failed sha256=%s: %s"
      (Agent_core_sha256.to_hex sha256)
      reason
  | Artifact_manifest_invalid { sha256; detail } ->
    Printf.sprintf
      "artifact manifest invalid sha256=%s: %s"
      (Agent_core_sha256.to_hex sha256)
      detail
  | Candidate_snapshot_invalid { path; detail } ->
    Printf.sprintf "blob maintenance candidate snapshot invalid path=%s: %s" path detail
  | Candidate_snapshot_read_failed { path; detail } ->
    Printf.sprintf
      "blob maintenance candidate snapshot read failed path=%s: %s"
      path
      detail
  | Candidate_snapshot_write_failed { path; detail } ->
    Printf.sprintf "blob maintenance candidate snapshot write failed path=%s: %s" path detail
  | Blob_listing_failed error ->
    Printf.sprintf
      "blob listing failed path=%s: %s"
      error.Tool_blob_store.path
      error.reason
  | Blob_delete_failed error ->
    Printf.sprintf
      "blob delete failed sha256=%s path=%s: %s"
      (Agent_core_sha256.to_hex error.Tool_blob_store.sha256)
      error.path
      error.reason
  | Scope_place_unreadable { path; reason } ->
    Printf.sprintf "scope place unreadable path=%s: %s" path reason
;;

let dirname = Masc_entry.(name Tool_blob_maintenance)

let candidate_snapshot_path ~base_path =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path)
       dirname)
    "candidates.json"
;;

type malformed_reference_warning =
  | Pinned_legacy_blob_ref of
      { path : string
      ; line : int
      ; detail : string
      ; pinned_sha256 : Agent_core_sha256.t option
      }
  | Unpinnable_malformed_blob_ref of
      { path : string
      ; line : int
      ; detail : string
      }

let malformed_reference_warning_to_string = function
  | Pinned_legacy_blob_ref { path; line; detail; pinned_sha256 } ->
    Printf.sprintf
      "pinned legacy blob ref path=%s line=%d sha256=%s: %s"
      path
      line
      (Option.fold ~none:"none" ~some:Agent_core_sha256.to_hex pinned_sha256)
      detail
  | Unpinnable_malformed_blob_ref { path; line; detail } ->
    Printf.sprintf
      "unpinnable malformed blob ref path=%s line=%d: %s"
      path
      line
      detail
;;

(* A digest named without a usable media type, by an old [_blob] or by a file
   no store wrote. *)
type untyped_blob =
  { sha256 : Agent_core_sha256.t
  ; path : string
  ; line : int
  }

type resilient_callbacks =
  { warn : malformed_reference_warning -> unit
  ; record_untyped_blob : untyped_blob -> unit
  }

type structured_mode =
  | Strict_structured
  | Resilient_structured of resilient_callbacks

let sha256_entries fields =
  List.filter_map
    (fun (key, value) ->
       if String.equal key "sha256"
       then
         Some
           (match value with
            | `String sha256 ->
              Agent_core_sha256.of_hex sha256
              |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> ())
            | _ -> Error ())
       else None)
    fields
;;

let defensive_artifact_ref_of_blob_fields blob_fields sha256 =
  (* A missing, empty, invalid, or duplicate ["mime"] field cannot prove whether
     the target blob is an artifact manifest whose child blobs must be expanded. *)
  let mime, mime_needs_manifest_probe =
    match List.filter (fun (key, _) -> String.equal key "mime") blob_fields with
    | [ _, `String m ]
      when (not (String.equal (String.trim m) "")) && Tool_output.mime_is_encodable m ->
      m, false
    | _ -> "application/octet-stream", true
  in
  let bytes =
    match List.assoc_opt "bytes" blob_fields with
    | Some (`Int n) when n >= 0 -> n
    | Some _ | None -> 0
  in
  let preview =
    match List.assoc_opt "preview" blob_fields with
    | Some (`String p) -> p
    | Some _ | None -> ""
  in
  match Tool_output.make_artifact_ref ~sha256 ~bytes ~preview ~mime with
  | Ok reference -> Some (reference, mime_needs_manifest_probe)
  | Error _ -> None
;;

let count_blob_keys fields =
  List.fold_left (fun n (k, _) -> if String.equal k "_blob" then n + 1 else n) 0 fields
;;

let pin_malformed_blob_assoc ~callbacks ~path ~line ~detail references fields =
  let { warn; record_untyped_blob } = callbacks in
  let blob_entries, siblings =
    List.partition (fun (key, _) -> String.equal key "_blob") fields
  in
  match blob_entries with
  | [] ->
    warn (Unpinnable_malformed_blob_ref { path; line; detail });
    references, fields
  | _ :: _ ->
    let references, extra_fields =
      List.fold_left
        (fun (refs, extra) (_, value) ->
           match value with
           | `Assoc blob_fields ->
             let refs =
               match sha256_entries blob_fields with
               | [] ->
                 warn (Unpinnable_malformed_blob_ref { path; line; detail });
                 refs
               | entries ->
                 List.fold_left
                   (fun refs entry ->
                      match
                        Option.bind
                          (Result.to_option entry)
                          (defensive_artifact_ref_of_blob_fields blob_fields)
                      with
                      | Some (pinned, mime_needs_manifest_probe) ->
                        warn
                          (Pinned_legacy_blob_ref
                             { path; line; detail; pinned_sha256 = Some pinned.sha256 });
                        if mime_needs_manifest_probe
                        then record_untyped_blob { sha256 = pinned.sha256; path; line };
                        Live_reference_set.add (Artifact pinned) refs
                      | None ->
                        warn (Unpinnable_malformed_blob_ref { path; line; detail });
                        refs)
                   refs
                   entries
             in
             refs, List.rev_append blob_fields extra
           | non_assoc ->
             warn (Unpinnable_malformed_blob_ref { path; line; detail });
             refs, ("_blob_value", non_assoc) :: extra)
        (references, [])
        blob_entries
    in
    references, List.rev extra_fields @ siblings
;;

let add_references
      ?(mode = Strict_structured)
      ?(scan_fields_resilient = fun refs _ -> Ok refs)
      ~path
      ~line
      references
      text
  =
  match Tool_output.decode_from_agent_core text with
  | Tool_output.Not_marker ->
    (match Tool_output.decode_structured_reference text with
     | Tool_output.No_structured_reference -> Ok references
     (* A result that went to a model inline is stored as this text. The
        manifest it names is a live reference like a bare marker's, and the
        manifest expansion reaches the result's artifacts from it. *)
     | Tool_output.Result_envelope_manifest reference ->
       Ok (Live_reference_set.add (Artifact reference) references)
     (* The envelope's manifest field holds a [_blob] that does not decode.
        It is handled as that object is handled when a record stores it
        outside a string. *)
     | Tool_output.Invalid_result_envelope_manifest { detail; artifact_manifest_fields } ->
       (match mode with
        | Strict_structured ->
          Error (Malformed_structured_artifact_reference { path; line; detail })
        | Resilient_structured callbacks ->
          let references, fields_to_scan =
            pin_malformed_blob_assoc
              ~callbacks
              ~path
              ~line
              ~detail
              references
              artifact_manifest_fields
          in
          scan_fields_resilient references fields_to_scan)
     | Tool_output.Invalid_structured_handle { detail } ->
       (match mode with
        | Strict_structured ->
          Error (Malformed_structured_artifact_reference { path; line; detail })
        | Resilient_structured callbacks ->
          (match Yojson.Safe.from_string (String.trim text) with
           | `Assoc fields ->
             let references, fields_to_scan =
               pin_malformed_blob_assoc ~callbacks ~path ~line ~detail references fields
             in
             scan_fields_resilient references fields_to_scan
           | _ | exception Yojson.Json_error _ ->
             callbacks.warn (Unpinnable_malformed_blob_ref { path; line; detail });
             Ok references))
     | Tool_output.Structured_handle reference ->
       let canonical =
         Tool_output.encode_structured_handle (Tool_output.Stored reference)
       in
       if String.equal text canonical
       then Ok (Live_reference_set.add (Artifact reference) references)
       else
         (match mode with
          | Strict_structured ->
            Error
              (Malformed_structured_artifact_reference
                 { path
                 ; line
                 ; detail = "structured artifact handle is not in canonical JSON form"
                 })
          | Resilient_structured callbacks ->
            let detail = "structured artifact handle is not in canonical JSON form" in
            (match Yojson.Safe.from_string (String.trim text) with
             | `Assoc fields ->
               let references, fields_to_scan =
                 pin_malformed_blob_assoc ~callbacks ~path ~line ~detail references fields
               in
               scan_fields_resilient
                 (Live_reference_set.add (Artifact reference) references)
                 fields_to_scan
             | _ | exception Yojson.Json_error _ ->
               callbacks.warn
                 (Pinned_legacy_blob_ref
                    { path; line; detail; pinned_sha256 = Some reference.sha256 });
               Ok (Live_reference_set.add (Artifact reference) references))))
  | Tool_output.Invalid_marker { detail } ->
    Error
      (Malformed_artifact_reference
         { path
         ; line
         ; offset = 0
         ; detail
         })
  (* However its preview is escaped: rows written before previews kept their
     UTF-8 (#60643) hold the same reference in other bytes. *)
  | Tool_output.Decoded reference ->
    Ok (Live_reference_set.add (Artifact reference) references)
;;

type route_scan_context =
  | Durable_value
  | Route_evidence
  | Route_evidence_composable_output

let child_route_scan_context context key =
  match context, key with
  | Durable_value, "route_evidence" -> Route_evidence
  | Route_evidence, "composable_output" -> Route_evidence_composable_output
  | ( Durable_value
    | Route_evidence
    | Route_evidence_composable_output ),
    _ ->
    Durable_value
;;

type official_scan_context =
  | Other_value
  | Official_message
  | Official_blocks

type reference_scan_context =
  { route : route_scan_context
  ; history_media : bool
  ; official : official_scan_context
  ; record_kind_is_receipt : string -> bool
  ; official_envelope_recognizer : (string * Yojson.Safe.t) list -> bool
  ; submitted_evidence_blob_of_yojson :
      Yojson.Safe.t -> (Tool_output.artifact_ref option, string) result
  }

(* The default context recognizes no receipt kinds, no official envelopes,
   and no submitted-evidence items: receipt payload fields stay scanned
   (their blobs stay live) unless a scope injects the keeper layer's
   recognizers. Fail-closed by construction. *)
let durable_context =
  { route = Durable_value
  ; history_media = true
  ; official = Other_value
  ; record_kind_is_receipt = (fun _ -> false)
  ; official_envelope_recognizer = (fun _ -> false)
  ; submitted_evidence_blob_of_yojson = (fun _ -> Ok None)
  }
;;

let unique_fields fields =
  let names = List.map fst fields in
  List.length names = List.length (List.sort_uniq String.compare names)
;;

let string_field name fields =
  match List.assoc_opt name fields with Some (`String text) -> Some text | _ -> None
;;

let is_string_field name fields = Option.is_some (string_field name fields)

(* Legacy archived input-capture artifacts carry these kind-tagged blocks;
   their arbitrary ToolUse.input / ToolResult.json are not media containers. *)
let captured_tool_payload_fields fields =
  match string_field "kind" fields with
  | Some "tool_use"
    when Result.is_ok
          (Json_decode_fields.object_members
             ~context:"captured tool_use"
             ~required:["kind";"id";"name";"input"]
             fields)
         && is_string_field "id" fields && is_string_field "name" fields ->
    ["input"]
  | Some "tool_result"
    when Result.is_ok
          (Json_decode_fields.object_members
             ~context:"captured tool_result"
             ~required:["kind";"tool_use_id";"content";"outcome";"json";"content_blocks"]
             fields)
         && is_string_field "tool_use_id" fields && is_string_field "content" fields ->
    (* This projects the capture codec's arbitrary field, not the validity of
       its sibling blocks. [json] carries []/[value] to preserve Some Null;
       [content_blocks] is still independently scanned for media below. *)
    let json_valid = match List.assoc "json" fields with
      | `List [] | `List [_] -> true | _ -> false in
    let blocks_valid = match List.assoc "content_blocks" fields with
      | `Null | `List _ -> true | _ -> false in
    let outcome_valid = match List.assoc "outcome" fields with
      | `Assoc outcome ->
        (match string_field "kind" outcome with
         | Some "succeeded" ->
           Result.is_ok
             (Json_decode_fields.object_members
                ~context:"captured outcome"
                ~required:["kind"]
                outcome)
         | Some "failed" ->
           Result.is_ok
             (Json_decode_fields.object_members
                ~context:"captured outcome"
                ~required:["kind";"failure_kind";"error_class"]
                outcome)
           && (match string_field "failure_kind" outcome with
               | Some ("validation_error" | "recoverable_tool_error" | "non_retryable_tool_error"
                 | "reported_tool_error" | "unattributed_tool_error"
                 | "writer_exited_tool_error") -> true
               | Some _ | None -> false)
           && (match List.assoc "error_class" outcome with
               | `Null | `String ("transient" | "deterministic" | "unknown") -> true
               | _ -> false)
         | Some _ | None -> false)
      | _ -> false in
    if json_valid && blocks_valid && outcome_valid then ["json"] else []
  | Some _ | None -> []
;;

let history_tool_payload_fields fields =
  let decode fields =
    Agent_core_base.History.content_block_of_json (`Assoc fields) in
  (* The Keeper history codec keeps the ToolResult's arbitrary JSON in a
     companion field outside the History codec. Strip only that field; the
     typed decode below is the dispatch, not a string pre-filter. *)
  let stripped =
    match string_field "type" fields with
    | Some "tool_result" when unique_fields fields ->
      List.remove_assoc "tool_result_json" fields
    | _ -> fields
  in
  match decode stripped with
  | Ok (Agent_core_base.Types.ToolUse _) -> ["input"]
  | Ok (Agent_core_base.Types.ToolResult _) -> ["tool_result_json"]
  | Ok
      (Agent_core_base.Types.ToolReference _ | Text _ | Thinking _ | ReasoningDetails _
      | RedactedThinking _ | Image _ | Document _ | Audio _) ->
    []
  | Error _ -> []
;;

let tool_receipt_payload_fields ~record_kind_is_receipt fields =
  (* Keeper_tool_call_log.log_call writes this input/output projection beside
     typed outcomes and evidence. Its arbitrary input, execution_evidence, and
     route_evidence status projections own no history media, regardless of the
     call's execution or wire outcome. *)
  let number name = match List.assoc_opt name fields with
    | Some (`Float _ | `Int _) -> true | _ -> false in
  let output_valid = match List.assoc_opt "output" fields with
    | Some (`String _) -> true
    | Some json ->
      (match Tool_output.normalized_artifact_ref_of_json json with
       | Tool_output.Decoded_normalized_artifact_ref _
       | Tool_output.Invalid_normalized_artifact_ref _ -> true
       | Tool_output.Not_normalized_artifact_ref -> false)
    | None -> false in
  if unique_fields fields && number "ts" && number "duration_ms"
     && is_string_field "keeper" fields && is_string_field "tool" fields
     && List.mem_assoc "input" fields && List.mem_assoc "runtime_contract" fields
     && output_valid
     && (match string_field "record_kind" fields with
         | Some kind -> record_kind_is_receipt kind
         | None -> false)
  then ["input"; "execution_evidence"; "route_evidence"] else []
;;

let official_message fields =
  let optional_text name = match List.assoc_opt name fields with
    | Some (`Null | `String _) -> true | _ -> false in
  let role = Option.bind (string_field "role" fields) Agent_core_base.Types.role_of_string in
  let names = ["role";"origin";"content_blocks";"name";"tool_call_id";"metadata"] in
  (* The codec gives a Tool message, and no other role, its [result_time]. *)
  let names, result_time_valid = match role with
    | Some Agent_core_base.Types.Tool ->
      ( "result_time" :: names
      , (match List.assoc_opt "result_time" fields with Some (`Assoc _) -> true | _ -> false) )
    | Some (Agent_core_base.Types.System | User | Assistant) | None -> names, true in
  Result.is_ok
    (Json_decode_fields.object_members
       ~context:"official message"
       ~required:names
       fields)
  && Option.is_some role
  && result_time_valid
  && Option.is_some (Option.bind (string_field "origin" fields) Agent_core_base.Types.message_origin_of_string)
  && optional_text "name" && optional_text "tool_call_id"
  && (match List.assoc "metadata" fields with `Assoc _ -> true | _ -> false)
  && (match List.assoc "content_blocks" fields with `List _ -> true | _ -> false)
;;

let official_tool_result fields =
  (* Keeper_official_client_context_codec.content_block_to_json, reached only
     through that codec's versioned message envelope. This identifies only the
     arbitrary structured_content field; content remains a separate scan. *)
  let provenance_valid = match List.assoc_opt "is_error" fields with
    | Some (`Bool false) ->
      not (List.mem_assoc "failure_kind" fields || List.mem_assoc "error_class" fields)
    | Some (`Bool true) ->
      (match List.assoc_opt "failure_kind" fields with
       | Some json -> Result.is_ok (Agent_core_base.Types.tool_failure_kind_of_yojson json)
       | None -> false)
      && (match List.assoc_opt "error_class" fields with
          | Some json -> Result.is_ok (Agent_core_base.Types.tool_error_class_of_yojson json)
          | None -> true)
    | Some _ | None -> false in
  Result.is_ok
    (Json_decode_fields.object_members
       ~context:"official tool_result"
       ~required:["type";"tool_use_id";"content";"is_error"]
       ~optional:["structured_content";"failure_kind";"error_class"]
       fields)
  && string_field "type" fields = Some "tool_result"
  && is_string_field "tool_use_id" fields
  && (match List.assoc "content" fields with `String _ | `List _ -> true | _ -> false)
  && provenance_valid
;;

let child_reference_scan_context context fields payload_fields key =
  let official = match context.official, key with
    | Other_value, "message" when context.official_envelope_recognizer fields -> Official_message
    | Official_message, "content_blocks" when official_message fields -> Official_blocks
    | Official_blocks, "content" when official_tool_result fields -> Official_blocks
    | (Other_value | Official_message | Official_blocks), _ -> Other_value in
  { route = child_route_scan_context context.route key
  ; history_media = context.history_media && not (List.mem key payload_fields)
  ; official
  ; record_kind_is_receipt = context.record_kind_is_receipt
  ; official_envelope_recognizer = context.official_envelope_recognizer
  ; submitted_evidence_blob_of_yojson = context.submitted_evidence_blob_of_yojson
  }
;;

let tool_result_payload_fields ~tool_result_source json =
  match tool_result_source with
  | None -> []
  | Some source ->
    (match Keeper_client_tool_outbox_codec.validate
        ~path:(Keeper_official_client_paths.tool_result_source_path source) json with
     | Ok () -> ["arguments"; "response"]
     | Error _ -> [])
;;

(* A source token qualifies only this whole-file node. Recursive values and
   JSONL rows intentionally receive no token. *)
let rec references_in_json
          ?(mode = Strict_structured)
          ?(context = durable_context)
          ?tool_result_source
          ~path
          ~line
          references
  =
  let scan_fields fields payload_fields references =
    List.fold_left
      (fun result (key, value) ->
         match context.route, key with
         | Route_evidence_composable_output, "schema" -> result
         | ( Durable_value
           | Route_evidence
           | Route_evidence_composable_output ),
           _ ->
           Result.bind result (fun current ->
             references_in_json
               ~mode
               ~context:(child_reference_scan_context context fields payload_fields key)
               ~path
               ~line
               current
               value))
      (Ok references)
      fields
  in
  function
  | `String text ->
    add_references
      ~mode
      ~scan_fields_resilient:(fun refs fields_to_scan -> scan_fields fields_to_scan [] refs)
      ~path
      ~line
      references
      text
  | (`Assoc fields as json) ->
    if count_blob_keys fields > 1
    then (
      let detail = "structured artifact reference contains duplicate _blob keys" in
      match mode with
      | Strict_structured ->
        Error (Malformed_structured_artifact_reference { path; line; detail })
      | Resilient_structured callbacks ->
        let references, fields_to_scan =
          pin_malformed_blob_assoc ~callbacks ~path ~line ~detail references fields
        in
        scan_fields fields_to_scan [] references)
    else (
    match Tool_output.normalized_artifact_ref_of_json json with
     | Tool_output.Decoded_normalized_artifact_ref reference ->
       Ok (Live_reference_set.add (Artifact reference) references)
     | Tool_output.Invalid_normalized_artifact_ref { detail } ->
       (match mode with
        | Strict_structured ->
          Error
            (Malformed_structured_artifact_reference
               { path; line; detail })
        | Resilient_structured callbacks ->
          let references, fields_to_scan =
            pin_malformed_blob_assoc ~callbacks ~path ~line ~detail references fields
          in
          scan_fields fields_to_scan [] references)
     | Tool_output.Not_normalized_artifact_ref ->
       (match (if context.history_media
               then Agent_core_base.History.stored_source_of_json json
               else Agent_core_base.History.Not_stored_source) with
        | Agent_core_base.History.Decoded_stored_source { stored; media_type = _ } ->
          Ok (Live_reference_set.add (History_media stored) references)
        | Agent_core_base.History.Invalid_stored_source error ->
          let detail = Agent_core_base.History.decode_error_to_string error in
          (match mode with
           | Strict_structured ->
             Error
               (Malformed_structured_artifact_reference
                  { path
                  ; line
                  ; detail
                  })
           | Resilient_structured { warn; _ } ->
             let bytes =
               match List.assoc_opt "bytes" fields with
               | Some (`Int n) when n >= 0 -> n
               | Some _ | None -> 0
             in
             let references =
               match sha256_entries fields with
               | [] ->
                 warn (Unpinnable_malformed_blob_ref { path; line; detail });
                 references
               | entries ->
                 List.fold_left
                   (fun refs entry ->
                      match entry with
                      | Ok sha256 ->
                        (match Agent_core_base.History.stored ~sha256 ~bytes with
                         | Ok stored ->
                           warn
                             (Pinned_legacy_blob_ref
                                { path; line; detail; pinned_sha256 = Some sha256 });
                           Live_reference_set.add (History_media stored) refs
                         | Error (_ : Agent_core_base.History.stored_error) ->
                           warn (Unpinnable_malformed_blob_ref { path; line; detail });
                           refs)
                      | Error () ->
                        warn (Unpinnable_malformed_blob_ref { path; line; detail });
                        refs)
                   references
                   entries
             in
             scan_fields fields [] references)
        | Agent_core_base.History.Not_stored_source ->
       let payload_fields =
         if not context.history_media then []
         else history_tool_payload_fields fields @ captured_tool_payload_fields fields
              @ tool_receipt_payload_fields
                  ~record_kind_is_receipt:context.record_kind_is_receipt fields
              @ tool_result_payload_fields ~tool_result_source json
              @ (match context.official with
                 | Official_blocks when official_tool_result fields -> ["structured_content"]
                 | Other_value | Official_message | Official_blocks -> []) in
       scan_fields fields payload_fields references))
  | `List values ->
    List.fold_left
      (fun result value ->
         Result.bind result (fun current ->
           references_in_json ~mode ~context:{context with route=Durable_value} ~path ~line current value))
      (Ok references)
      values
  | `Null
  | `Bool _
  | `Int _
  | `Intlit _
  | `Float _ ->
    Ok references
;;

let names_a_blob ~base_path ~path json =
  match
    references_in_json
      ?tool_result_source:(Keeper_official_client_paths.tool_result_source ~base_path ~path)
      ~path
      ~line:1
      Live_reference_set.empty
      json
  with
  | Ok references -> not (Live_reference_set.is_empty references)
  | Error (_ : error) -> true
;;

let load_record ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    Error
      (Durable_source_read_failed
         { path
         ; reason =
             Fs_compat.owned_regular_file_read_error_to_string error
         })
  | Ok None ->
    Error
      (Durable_source_read_failed
         { path; reason = "durable source disappeared during scan" })
  | Ok (Some payload) -> Ok payload
;;

let references_in_file ?context ~mode ~ownership_root path =
  match load_record ~ownership_root path with
  | Error _ as error -> error
  | Ok payload ->
    try
      let json = Yojson.Safe.from_string payload in
      let tool_result_source = Keeper_official_client_paths.tool_result_source
          ~base_path:ownership_root ~path in
      references_in_json
        ~mode
        ?context
        ?tool_result_source
        ~path
        ~line:1
        Live_reference_set.empty
        json
    with
    | Yojson.Json_error _ ->
      payload
      |> String.split_on_char '\n'
      |> List.fold_left
           (fun (line_number, result) line ->
              let next =
                Result.bind result (fun references ->
                  if String.equal (String.trim line) "" then Ok references
                  else try
                    references_in_json
                      ~mode
                      ?context
                      ~path
                      ~line:line_number
                      references
                      (Yojson.Safe.from_string line)
                  with
                  | Yojson.Json_error detail ->
                    (* The registered durable sources admit JSON documents,
                       JSONL rows, or a row that is one marker. A row we
                       cannot decode is not evidence of an empty reference set. *)
                    (match Tool_output.decode_from_agent_core line with
                     | Tool_output.Not_marker ->
                      Error
                        (Durable_source_parse_failed
                           { path
                           ; line = line_number
                           ; detail
                           })
                     | Tool_output.Decoded _ | Tool_output.Invalid_marker _ ->
                      add_references
                        ~mode
                        ~path
                        ~line:line_number
                        references
                        line))
              in
               line_number + 1, next)
            (1, Ok Live_reference_set.empty)
       |> snd
;;

let references_in_payload_file ~mode ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    Error
      (Durable_source_read_failed
         { path
         ; reason = Fs_compat.owned_regular_file_read_error_to_string error
         })
  | Ok None ->
    Error
      (Durable_source_read_failed
         { path; reason = "retained payload disappeared during scan" })
  | Ok (Some payload) ->
    (match Yojson.Safe.from_string payload with
     | json -> references_in_json ~mode ~path ~line:1 Live_reference_set.empty json
     | exception Yojson.Json_error _ ->
       payload
       |> String.split_on_char '\n'
       |> List.fold_left
            (fun (line_number, result) line ->
               let next = Result.bind result (fun references ->
                 match Yojson.Safe.from_string line with
                 | json -> references_in_json ~mode ~path ~line:line_number references json
                 | exception Yojson.Json_error _ ->
                   add_references ~mode ~path ~line:line_number references line)
               in
               line_number + 1, next)
            (1, Ok Live_reference_set.empty)
       |> snd)
;;

let sha256_hex_length = 64

(* Every 64 hex digits in a row that name a stored blob. A digest reads the
   same however the text around it is quoted, but an escape right before it
   can end in hex digits too, so a longer run is read at every offset. *)
let stored_digests_in ~store text =
  let text = String.lowercase_ascii text in
  let rec read ~run digests index =
    if index = String.length text
    then digests
    else (
      match text.[index] with
      | '0' .. '9' | 'a' .. 'f' ->
        let run = run + 1 in
        let digests =
          if run < sha256_hex_length
          then digests
          else (
            match
              Agent_core_sha256.of_hex
                (String.sub text (index + 1 - sha256_hex_length) sha256_hex_length)
            with
            | Error (_ : Agent_core_sha256.hex_error) -> digests
            | Ok sha256 ->
              (match Tool_blob_store.blob_status store ~sha256 with
               | Tool_blob_store.Absent -> digests
               | Tool_blob_store.Present _
               | Tool_blob_store.Not_regular _
               | Tool_blob_store.Stat_failed _ -> Digest_set.add sha256 digests))
        in
        read ~run digests (index + 1)
      | _ -> read ~run:0 digests (index + 1))
  in
  read ~run:0 Digest_set.empty 0
;;

(* [Error] is a file whose digests cannot be seen. A compressed copy of a day
   file is one: it can name blobs, and holds a NUL byte like any other file
   that is not text. *)
let digests_in_foreign_file ~store ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Error "the file disappeared during the scan"
  | Ok (Some payload) when String.contains payload '\000' ->
    Error "not text (it holds a NUL byte), so the blobs it names cannot be read from it"
  | Ok (Some text) -> Ok (stored_digests_in ~store text)
;;

let sqlite_companions_absent path =
  let rec check = function
    | [] -> Ok true
    | suffix :: rest ->
      (match Unix.lstat (path ^ suffix) with
       | _ -> Ok false
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check rest
       | exception Unix.Unix_error (error, _, _) ->
         Error (Unix.error_message error))
  in
  check
    [ Common.sqlite_journal_suffix
    ; Common.sqlite_wal_suffix
    ; Common.sqlite_shm_suffix
    ]
;;

(* Where a verification request record keeps a blob reference. The server
   writes the record, but most of it is the producer's text: the references
   they named, the criteria, notes, inline artifact content. The store writes
   a blob reference in exactly one place, the member [blob] of an item the
   submission stored whole, so only that is read. A string elsewhere in the
   record that begins like a marker is text, and a reference-shaped object
   elsewhere in the record names nothing. *)
let request_record_bodies ~submitted_evidence_blob_of_yojson json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "output" fields with
     | None -> Ok []
     | Some (`Assoc output) ->
       (match List.assoc_opt "submitted_evidence" output with
        | None -> Ok []
        | Some (`List items) ->
          let open Result.Syntax in
          List.fold_left
            (fun bodies item ->
               let* bodies = bodies in
               let* body = submitted_evidence_blob_of_yojson item in
               Ok (Option.to_list body @ bodies))
            (Ok [])
            items
        | Some _ -> Error "submitted_evidence is not a list")
     | Some _ -> Error "output is not an object")
  | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ ->
    Error "request record is not an object"
;;

let references_in_request_record ~context ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    Error
      (Durable_source_read_failed
         { path
         ; reason = Fs_compat.owned_regular_file_read_error_to_string error
         })
  | Ok None ->
    Error
      (Durable_source_read_failed
         { path; reason = "durable source disappeared during scan" })
  | Ok (Some payload) ->
    let parsed =
      try Ok (Yojson.Safe.from_string payload)
      with Yojson.Json_error detail ->
        Error (Durable_source_parse_failed { path; line = 1; detail }) in
    Result.bind parsed (fun json ->
      match
        request_record_bodies
          ~submitted_evidence_blob_of_yojson:context.submitted_evidence_blob_of_yojson
          json
      with
      | Ok bodies ->
        Ok
          (List.fold_left
             (fun references reference ->
                Live_reference_set.add (Artifact reference) references)
             Live_reference_set.empty
             bodies)
      | Error detail -> Error (Durable_source_parse_failed { path; line = 1; detail }))
;;

let references_in_chat_operation_store ~mode ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    Error
      (Durable_source_read_failed
         { path
         ; reason = Fs_compat.owned_regular_file_read_error_to_string error
         })
  | Ok None ->
    Error
      (Durable_source_read_failed
         { path; reason = "durable source disappeared during scan" })
  | Ok (Some payload) ->
    let empty_without_companions =
      if String.equal payload ""
      then sqlite_companions_absent path
      else Ok false
    in
    (match empty_without_companions with
     | Ok true ->
       (* An uninitialized 0-byte SQLite file with no WAL/journal/SHM companion holds no schema or durable rows yet. *)
       Ok Live_reference_set.empty
     | Error reason -> Error (Durable_source_read_failed { path; reason })
     | Ok false ->
       (match Keeper_chat_operation_inspection.inspect_durable_records ~path with
     | Error error ->
       Error
         (Durable_source_parse_failed
            { path
            ; line = 1
            ; detail = Keeper_chat_operation_store.error_to_string error
            })
     | Ok Keeper_chat_operation_inspection.Missing_durable_store ->
       Error
         (Durable_source_read_failed
            { path; reason = "durable source disappeared during scan" })
     | Ok
         (Keeper_chat_operation_inspection.Stored_durable_records
           { chat_operations; batch_member_inputs; semantic_executions; input_checkpoints = _; input_history = _ }) ->
       let fold_json result json =
         Result.bind result (fun references ->
           references_in_json ~mode ~path ~line:1 references json)
       in
       let with_operations =
         List.fold_left
           (fun result operation ->
              fold_json result (Keeper_chat_operation.to_json operation))
           (Ok Live_reference_set.empty)
           chat_operations
       in
       let with_batch_inputs =
         List.fold_left fold_json with_operations batch_member_inputs
       in
       List.fold_left
         (fun result (execution : Keeper_semantic_execution.t) ->
            let after_record =
              fold_json result (Keeper_semantic_execution.to_json execution)
            in
            match execution.phase with
            | Keeper_semantic_execution.Recovering { origin; _ } ->
              (match origin with
               | Keeper_semantic_execution.Gate_binding { preparation; _ } ->
                 (match preparation with
                  | Keeper_semantic_execution.Prepared_agent_core
                      { canonical_checkpoint_bytes; _ } ->
                    Result.bind after_record (fun references ->
                      match Yojson.Safe.from_string canonical_checkpoint_bytes with
                      | checkpoint_json ->
                        references_in_json ~mode ~path ~line:1 references checkpoint_json
                      | exception Yojson.Json_error detail ->
                        Error (Durable_source_parse_failed { path; line = 1; detail }))
                  | Keeper_semantic_execution.Prepared_official_client _ ->
                    after_record)
               | Keeper_semantic_execution.Unconfirmed_sources
               | Keeper_semantic_execution.Confirmed_undispatched
               | Keeper_semantic_execution.Input_restart _
               | Keeper_semantic_execution.Checkpointed _
               | Keeper_semantic_execution.Official_checkpointed _
               | Keeper_semantic_execution.Interrupted_execution
               | Keeper_semantic_execution.Runtime_retry _
               | Keeper_semantic_execution.Gate_wait _
               | Keeper_semantic_execution.Input_wait _ ->
                 after_record)
            | Keeper_semantic_execution.Preparing
            | Keeper_semantic_execution.Ready
            | Keeper_semantic_execution.Running
            | Keeper_semantic_execution.Preparing_checkpoint _
            | Keeper_semantic_execution.Preparation_wait _
            | Keeper_semantic_execution.Resuming_runtime_retry _
            | Keeper_semantic_execution.Resuming_gate _
            | Keeper_semantic_execution.Suspended _
            | Keeper_semantic_execution.Settled _ ->
              after_record)
         with_batch_inputs
         semantic_executions))
;;

let same_directory_snapshot (left : Unix.stats) (right : Unix.stats) =
  left.st_dev = right.st_dev
  && left.st_ino = right.st_ino
  && left.st_kind = Unix.S_DIR
  && right.st_kind = Unix.S_DIR
  && left.st_size = right.st_size
  && left.st_mtime = right.st_mtime
  && left.st_ctime = right.st_ctime
;;

type exclusion =
  | Blob_store
  | Sweep_record
  | Truncated_copies
  | Finder_metadata
  | Other_media_store
  | Operator_config
  | Repository_mirror
  | Vendor_client_home
  | Unpublished_write
  | Writes_no_reference
  | Attachment_references_only
  | Repairable_pointer

type tree_file =
  | Record
  | Private_config
  | Receipt of (string -> bool)
  | Journal of
      { wal_name : string
      ; authority_name : string
      ; fold :
          'a.
          authority:string ->
          wal:string ->
          init:'a ->
          f:('a -> seq:int -> Yojson.Safe.t -> 'a) ->
          ('a, string) result
      }

type tree_policy =
  { classify_file : root:string -> path:string -> tree_file
  ; exclude_directory : root:string -> path:string -> exclusion option
  }

type source =
  | Tree
  | Classified_tree of tree_policy
  | Dated_tree of
      { is_day_file : month:string -> file:string -> bool
      ; is_side_file : string -> bool
      }
  | Tree_with_blob_bodies
  | Payload_tree
  | File
  | Request_records

type classification =
  | In_scope of source
  | Excluded of exclusion

type keeper_file_decoder = string -> (Yojson.Safe.t option, string) result

type entry =
  | Store of
      { name : string
      ; classification : classification
      }
  | Keeper_files of
      { suffix : string
      ; reason : exclusion
      }
  | Decoded_keeper_files of
      { suffix : string
      ; decode : keeper_file_decoder
      }
  | Names of
      { matches : string -> bool
      ; reason : exclusion
      }
  | Place of
      { name : string
      ; entries : entry list
      }

type derived_name =
  | Suffix of string
  | Parsed of (string -> string option)

type scope =
  { workspace : entry list
  ; config_keepers_dir : base_path:string -> string
  ; config_keepers : entry list
  ; derived : derived_name list
  ; record_kind_is_receipt : string -> bool
  ; official_envelope_recognizer : (string * Yojson.Safe.t) list -> bool
  ; submitted_evidence_blob_of_yojson :
      Yojson.Safe.t -> (Tool_output.artifact_ref option, string) result
  }

(* Where blob references live, as data. Every durable consumer writes under
   the workspace root [<base>/.masc], the same BasePath the blob store
   belongs to. *)
type consumer_source =
  | Tree_source of string (* scanned recursively; an absent root holds no references *)
  | Classified_tree_source of
      { root : string
      ; policy : tree_policy
      }
  | Dated_tree_source of
      { root : string
      ; is_day_file : month:string -> file:string -> bool
      ; is_side_file : string -> bool
      }
  | Payload_tree_source of string
  | Request_records_source of string
      (* Verification request records. Only the reference of a stored body is
         read; the producer's text around it is not a reference source. *)
  | Optional_file of string (* a single file; absent means no references *)

let rec sources_of ~dir entries =
  List.concat_map
    (function
      | Store { name; classification = In_scope (Tree | Tree_with_blob_bodies) } ->
        [ Tree_source (Filename.concat dir name) ]
      | Store { name; classification = In_scope (Classified_tree policy) } ->
        [ Classified_tree_source { root = Filename.concat dir name; policy } ]
      | Store { name; classification = In_scope (Dated_tree { is_day_file; is_side_file }) } ->
        [ Dated_tree_source { root = Filename.concat dir name; is_day_file; is_side_file } ]
      | Store { name; classification = In_scope Payload_tree } -> [ Payload_tree_source (Filename.concat dir name) ]
      | Store { name; classification = In_scope Request_records } ->
        [ Request_records_source (Filename.concat dir name) ]
      | Store { name; classification = In_scope File } -> [ Optional_file (Filename.concat dir name) ]
      | Store { classification = Excluded _; name = _ }
      | Keeper_files _
      | Decoded_keeper_files _
      | Names _ -> []
      | Place { name; entries } -> sources_of ~dir:(Filename.concat dir name) entries)
    entries
;;

let rec attachment_only_paths_of ~dir entries =
  List.concat_map
    (function
      | Store { name; classification = Excluded Attachment_references_only } ->
        [ Filename.concat dir name ]
      | Store
          { classification =
              In_scope
                ( Tree
                | Classified_tree _
                | Dated_tree _
                | Tree_with_blob_bodies
                | Payload_tree
                | File
                | Request_records )
              | Excluded
                  ( Blob_store
                  | Sweep_record
                  | Truncated_copies
                  | Finder_metadata
                  | Other_media_store
                  | Operator_config
                  | Repository_mirror
                  | Vendor_client_home
                  | Unpublished_write
                  | Writes_no_reference
                  | Repairable_pointer )
          ; name = _
          }
      | Keeper_files _
      | Decoded_keeper_files _
      | Names _ -> []
      | Place { name; entries } ->
        attachment_only_paths_of ~dir:(Filename.concat dir name) entries)
    entries
;;

let rec blob_body_paths_of ~dir entries =
  List.concat_map
    (function
      | Store { name; classification = In_scope Tree_with_blob_bodies } ->
        [ Filename.concat dir name ]
      | Store
          { classification =
              In_scope (Tree | Classified_tree _ | Dated_tree _ | Payload_tree | File | Request_records)
              | Excluded
                  ( Blob_store
                  | Sweep_record
                  | Truncated_copies
                  | Finder_metadata
                  | Other_media_store
                  | Operator_config
                  | Repository_mirror
                  | Vendor_client_home
                  | Unpublished_write
                  | Writes_no_reference
                  | Attachment_references_only
                  | Repairable_pointer )
          ; name = _
          }
      | Keeper_files _
      | Decoded_keeper_files _
      | Names _ -> []
      | Place { name; entries } ->
        blob_body_paths_of ~dir:(Filename.concat dir name) entries)
    entries
;;

let workspace_sources scope ~workspace_masc_dir =
  sources_of ~dir:workspace_masc_dir scope.workspace
;;

let consumer_paths scope ~base_path =
  workspace_sources scope ~workspace_masc_dir:(Common.masc_dir_from_base_path ~base_path)
  |> List.map
       (function
         | Tree_source path | Payload_tree_source path | Request_records_source path
         | Classified_tree_source { root = path; policy = _ }
         | Dated_tree_source { root = path; is_day_file = _; is_side_file = _ }
         | Optional_file path -> path)
;;

let attachment_consumer_paths scope ~base_path =
  let workspace_masc_dir = Common.masc_dir_from_base_path ~base_path in
  consumer_paths scope ~base_path
  @ attachment_only_paths_of ~dir:workspace_masc_dir scope.workspace
;;

let blob_body_consumer_paths scope ~base_path =
  blob_body_paths_of
    ~dir:(Common.masc_dir_from_base_path ~base_path)
    scope.workspace
;;

type place =
  | Workspace of string list
  | Config_keepers

type unclassified_entry =
  { place : place
  ; name : string
  }

let unclassified_entry_to_string { place; name } =
  match place with
  | Workspace segments -> String.concat "/" (segments @ [ name ])
  | Config_keepers -> "config-keepers/" ^ name
;;

type match_ =
  | Leaf of classification
  | Nested of entry list

(* [<keeper><suffix>] with a nonempty keeper name. *)
let keeper_file_named ~suffix name =
  String.length name > String.length suffix && String.ends_with ~suffix name
;;

let direct_matches entries name =
  List.filter_map
    (function
      | Store { name = store; classification } ->
        if String.equal store name then Some (Leaf classification) else None
      | Keeper_files { suffix; reason } ->
        if keeper_file_named ~suffix name then Some (Leaf (Excluded reason)) else None
      | Decoded_keeper_files { suffix; decode = _ } ->
        if keeper_file_named ~suffix name then Some (Leaf (In_scope File)) else None
      | Names { matches; reason } -> if matches name then Some (Leaf (Excluded reason)) else None
      | Place { name = place; entries } ->
        if String.equal place name then Some (Nested entries) else None)
    entries
;;

let base_of derived name =
  match derived with
  | Suffix suffix ->
    if String.length name > String.length suffix && String.ends_with ~suffix name
    then Some (String.sub name 0 (String.length name - String.length suffix))
    else None
  | Parsed parse -> parse name
;;

(* A name matches its own entry, or, through one derived rule, the entry of
   the name it was derived from. Two matches are no classification: the rules
   disagree, so the entry stays unclassified instead of picking one. *)
let classify scope entries name =
  match direct_matches entries name with
  | [ found ] -> Some found
  | _ :: _ :: _ -> None
  | [] ->
    (match
       List.concat_map
         (fun derived ->
            match base_of derived name with
            | None -> []
            | Some base ->
              List.filter_map
                (function
                  | Leaf classification -> Some classification
                  | Nested _ -> None)
                (direct_matches entries base))
         scope.derived
     with
     | [ classification ] -> Some (Leaf classification)
     | [] | _ :: _ :: _ -> None)
;;

let list_place path =
  match Sys.readdir path with
  | entries -> Ok (List.sort String.compare (Array.to_list entries))
  | exception Sys_error reason ->
    if Sys.file_exists path then Error (Scope_place_unreadable { path; reason }) else Ok []
;;

let unclassified_entries ~base_path scope =
  let open Result.Syntax in
  let rec walk ~dir ~segments ~place_of entries =
    let* names = list_place dir in
    List.fold_left
      (fun acc name ->
         let* unclassified = acc in
         match classify scope entries name with
         | Some (Leaf (In_scope _ | Excluded _)) -> Ok unclassified
         | Some (Nested nested) ->
           let path = Filename.concat dir name in
           (match Sys.is_directory path with
            | true ->
              let* below =
                walk ~dir:path ~segments:(segments @ [ name ]) ~place_of nested
              in
              Ok (unclassified @ below)
            | false -> Ok (unclassified @ [ { place = place_of segments; name } ])
            | exception Sys_error reason -> Error (Scope_place_unreadable { path; reason }))
         | None -> Ok (unclassified @ [ { place = place_of segments; name } ]))
      (Ok [])
      names
  in
  let* workspace =
    walk
      ~dir:(Common.masc_dir_from_base_path ~base_path)
      ~segments:[]
      ~place_of:(fun segments -> Workspace segments)
      scope.workspace
  in
  let* config_keepers =
    walk
      ~dir:(scope.config_keepers_dir ~base_path)
      ~segments:[]
      ~place_of:(fun _ -> Config_keepers)
      scope.config_keepers
  in
  Ok (workspace @ config_keepers)
;;

let unix_reason fn arg code =
  Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
;;

let keeper_file_decoders scope =
  List.filter_map
    (function
      | Decoded_keeper_files { suffix; decode } -> Some (suffix, decode)
      | Store _ | Keeper_files _ | Names _ | Place _ -> None)
    scope.config_keepers
;;

(* Each config [keepers/] file a decoder owns is read through it, and the
   references come from the JSON it gives back. A name two decoders claim is
   left unread: [unclassified_entries] lists it, so the record marks nothing
   deletable. A derived name such as [<file>.lock] ends with no decoder's
   suffix and is not read. *)
let scan_decoded_keeper_files ~mode ~base_path ~scope references =
  let open Result.Syntax in
  match keeper_file_decoders scope with
  | [] -> Ok references
  | decoders ->
    let dir = scope.config_keepers_dir ~base_path in
    let* names = list_place dir in
    List.fold_left
      (fun result name ->
         let* current = result in
         match
           List.filter (fun (suffix, _) -> keeper_file_named ~suffix name) decoders
         with
         | [] | _ :: _ :: _ -> Ok current
         | [ (_, decode) ] ->
           let path = Filename.concat dir name in
           (match Unix.lstat path with
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok current
            | exception Unix.Unix_error (code, fn, arg) ->
              Error (Durable_source_stat_failed { path; reason = unix_reason fn arg code })
            | { Unix.st_kind = Unix.S_REG; _ } ->
              (match decode path with
               | Ok None -> Ok current
               | Ok (Some json) -> references_in_json ~mode ~path ~line:1 current json
               | Error reason -> Error (Durable_source_read_failed { path; reason }))
            | { Unix.st_kind =
                  Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
              ; _
              } ->
              Error
                (Durable_source_stat_failed
                   { path; reason = "a decoded keeper file must be a regular file" })))
      (Ok references)
      names
;;

let scan_tree_references ~mode ~base_path ~root =
  let read_directory path =
    let inspect () =
      match
        Fs_compat.inspect_owned_directory_chain
          ~ownership_root:base_path
          path
      with
      | Ok observation -> Ok observation
      | Error rejection ->
        Error
          (Durable_source_stat_failed
            { path
             ; reason =
                 Fs_compat.owned_directory_chain_rejection_to_string
                   rejection
             })
    in
    match inspect () with
    | Error _ as error -> error
    | Ok Fs_compat.Owned_directory_missing -> Ok None
    | Ok (Fs_compat.Owned_directory before) ->
      try
        let entries = Sys.readdir path in
        match inspect () with
        | Error _ as error -> error
        | Ok Fs_compat.Owned_directory_missing ->
          Error
            (Durable_source_stat_failed
               { path; reason = "directory disappeared during scan" })
        | Ok (Fs_compat.Owned_directory after) ->
          if same_directory_snapshot before after
          then Ok (Some entries)
          else
            Error
              (Durable_source_stat_failed
                 { path; reason = "directory identity changed during scan" })
      with
      | Sys_error reason ->
        Error (Durable_source_stat_failed { path; reason })
      | Unix.Unix_error (code, fn, arg) ->
        Error
          (Durable_source_stat_failed
             { path
             ; reason =
                 Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
             })
  in
  let rec scan_entry read_file path references =
    try
      match (Unix.lstat path).Unix.st_kind with
      | Unix.S_DIR -> scan_directory read_file path references
      | Unix.S_REG ->
        let basename = Filename.basename path in
        if is_skippable_scan_name basename
        then Ok references
        else if Common.is_tool_call_read_index_file basename
        then Ok references
        else
          Result.map
            (Live_reference_set.union references)
            (read_file ~ownership_root:base_path path)
      | Unix.S_LNK ->
        Error
          (Durable_source_stat_failed
             { path
             ; reason = "symbolic links are not durable maintenance sources"
             })
      | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Ok references
    with
    | Sys_error reason -> Error (Durable_source_stat_failed { path; reason })
    | Unix.Unix_error (code, fn, arg) ->
      Error
        (Durable_source_stat_failed
           { path
           ; reason = Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
           })
  and scan_directory read_file path references =
    match read_directory path with
    | Error _ as error -> error
    | Ok None -> Ok references
    | Ok (Some entries) ->
      entries
      |> Array.to_list
      |> List.sort String.compare
      |> List.fold_left
           (fun result name ->
              Result.bind result (fun current ->
                scan_entry read_file (Filename.concat path name) current))
           (Ok references)
  in
  scan_directory (references_in_file ~mode ~context:durable_context) root Live_reference_set.empty
;;

let live_sha256s_in_tree ~base_path ~root =
  Result.map
    (fun refs ->
       Live_reference_set.fold
         (fun reference acc -> Digest_set.add (live_reference_sha256 reference) acc)
         refs
         Digest_set.empty
       |> Digest_set.elements)
    (scan_tree_references ~mode:Strict_structured ~base_path ~root)
;;

(* Whether no store wrote the file: it is not a day file, not in what the store
   keeps beside its months, and not a name every scan passes over. *)
let is_foreign_to_dated_tree ~root ~is_day_file ~is_side_file path =
  let name = Filename.basename path in
  let directory = Filename.dirname path in
  let written_by_the_store =
    if String.equal directory root
    then is_side_file name
    else (
      let entry = Filename.basename directory in
      String.equal (Filename.dirname directory) root
      && (is_side_file entry || is_day_file ~month:entry ~file:name))
  in
  not (written_by_the_store || is_skippable_scan_name name)
;;

let scan_live_references ~mode ~on_foreign_file ~base_path ~scope =
  let read_directory path =
    let inspect () =
      match
        Fs_compat.inspect_owned_directory_chain
          ~ownership_root:base_path
          path
      with
      | Ok observation -> Ok observation
      | Error rejection ->
        Error
          (Durable_source_stat_failed
            { path
             ; reason =
                 Fs_compat.owned_directory_chain_rejection_to_string
                   rejection
             })
    in
    match inspect () with
    | Error _ as error -> error
    | Ok Fs_compat.Owned_directory_missing -> Ok None
    | Ok (Fs_compat.Owned_directory before) ->
      try
        let entries = Sys.readdir path in
        match inspect () with
        | Error _ as error -> error
        | Ok Fs_compat.Owned_directory_missing ->
          Error
            (Durable_source_stat_failed
               { path; reason = "directory disappeared during scan" })
        | Ok (Fs_compat.Owned_directory after) ->
          if same_directory_snapshot before after
          then Ok (Some entries)
          else
            Error
              (Durable_source_stat_failed
                 { path; reason = "directory identity changed during scan" })
      with
      | Sys_error reason ->
        Error (Durable_source_stat_failed { path; reason })
      | Unix.Unix_error (code, fn, arg) ->
        Error
          (Durable_source_stat_failed
             { path
             ; reason =
                 Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
             })
  in
  let rec scan_entry ?(is_foreign = fun _ -> false) ?(exclude_directory = fun _ -> None)
      read_file path references =
    try
      match (Unix.lstat path).Unix.st_kind with
      | Unix.S_DIR ->
        (match exclude_directory path with
         | Some _ -> Ok references
         | None -> scan_directory ~is_foreign ~exclude_directory read_file path references)
      | (Unix.S_REG | Unix.S_LNK) when is_foreign path ->
        on_foreign_file path;
        Ok references
      | Unix.S_REG ->
        let basename = Filename.basename path in
        (* Offline maintenance holds the exclusive BasePath writer lease.
           Leftover [.atomic_*.tmp] staging bytes are unpublished, rather
           than authoritative durable-source rows; an incomplete payload
           must not fail their JSONL scan. This skip does not synchronize
           online writers or rescan a target renamed after [read_directory].
           A lock holds no record, and the Finder writes its metadata file
           in any directory it opens below a store. *)
        if is_skippable_scan_name basename
        then Ok references
        else if Common.is_tool_call_read_index_file basename
        then Ok references
        else if String.equal basename Common.chat_operation_store_basename
        then
          (* Keeper_chat_operation_store keeps its authoritative SQLite store
             at [keepers/<keeper>/chat-operations.sqlite3]. Inspect its active
             operations, semantic executions, and prepared Gate checkpoints
             through the SQLite store reader rather than raw JSONL text scan. *)
          Result.map
            (Live_reference_set.union references)
            (references_in_chat_operation_store ~mode ~ownership_root:base_path path)
        else if Common.is_chat_operation_store_sidecar_file basename
        then
          let db_path =
            Filename.concat
              (Filename.dirname path)
              Common.chat_operation_store_basename
          in
          if Sys.file_exists db_path
          then Ok references
          else
            (match
               Keeper_chat_operation_inspection.inspect_outstanding ~path:db_path
             with
             | Error error ->
               Error
                 (Durable_source_parse_failed
                    { path
                    ; line = 1
                    ; detail =
                        Keeper_chat_operation_store.error_to_string error
                    })
             | Ok
                 ( Keeper_chat_operation_inspection.Missing_store
                 | Keeper_chat_operation_inspection.Stored_operations _ ) ->
               Error
                 (Durable_source_parse_failed
                    { path
                    ; line = 1
                    ; detail = "operation journal exists without its database"
                    }))
        else
          Result.map
            (Live_reference_set.union references)
            (read_file ~ownership_root:base_path path)
        | Unix.S_LNK ->
          Error
            (Durable_source_stat_failed
               { path
               ; reason = "symbolic links are not durable maintenance sources"
               })
        | Unix.S_CHR
        | Unix.S_BLK
        | Unix.S_FIFO
        | Unix.S_SOCK ->
        Ok references
    with
    | Sys_error reason -> Error (Durable_source_stat_failed { path; reason })
    | Unix.Unix_error (code, fn, arg) ->
      Error
        (Durable_source_stat_failed
           { path
           ; reason =
               Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
           })
  and scan_directory ?(is_foreign = fun _ -> false) ?(exclude_directory = fun _ -> None)
      read_file path references =
    match read_directory path with
    | Error _ as error -> error
    | Ok None -> Ok references
    | Ok (Some entries) ->
      entries
      |> Array.to_list
      |> List.sort String.compare
      |> List.fold_left
           (fun result name ->
              Result.bind result (fun current ->
                scan_entry ~is_foreign ~exclude_directory read_file (Filename.concat path name) current))
           (Ok references)
  in
  let context =
    { durable_context with
      record_kind_is_receipt = scope.record_kind_is_receipt
    ; official_envelope_recognizer = scope.official_envelope_recognizer
    ; submitted_evidence_blob_of_yojson = scope.submitted_evidence_blob_of_yojson
    }
  in
  let scan_source references = function
    | Tree_source root -> scan_directory (references_in_file ~mode ~context) root references
    | Classified_tree_source { root; policy } ->
      (* Pair names from this traversal. A fresh existence check can see
         a companion created after the listing and accidentally count a
         journal whose contents were never visited. *)
      let module Paths = Set.Make (String) in
      let pending = ref Paths.empty in
      let read_file ~ownership_root path =
        match policy.classify_file ~root ~path with
        | Record -> references_in_file ~mode ~context ~ownership_root path
        | Private_config -> Ok Live_reference_set.empty
        | Journal { wal_name; authority_name; fold } ->
          let sibling = Filename.concat (Filename.dirname path) in
          let wal_path = sibling wal_name in
          let authority_path = sibling authority_name in
          if not (Paths.mem path !pending)
          then (
            let peer = if String.equal path wal_path then authority_path else wal_path in
            pending := Paths.add peer !pending;
            Ok Live_reference_set.empty)
          else (
            let open Result.Syntax in
            pending := Paths.remove path !pending;
            let* authority = load_record ~ownership_root authority_path in
            let* wal = load_record ~ownership_root wal_path in
            let f result ~seq json =
              let* references = result in
              references_in_json ~mode ~context ~path:wal_path ~line:seq references json
            in
            match fold ~authority ~wal ~init:(Ok Live_reference_set.empty) ~f with
            | Ok result -> result
            | Error detail ->
              Error (Durable_source_parse_failed { path = wal_path; line = 1; detail }))
        | Receipt valid ->
          let open Result.Syntax in
          let* bytes = load_record ~ownership_root path in
          if valid bytes then Ok Live_reference_set.empty
          else
            Error
              (Durable_source_parse_failed
                 { path; line = 1; detail = "invalid receipt signature" })
      in
      let open Result.Syntax in
      let* scanned =
        scan_directory
          ~exclude_directory:(fun path -> policy.exclude_directory ~root ~path)
          read_file root references
      in
      (match Paths.min_elt_opt !pending with
       | None -> Ok scanned
       | Some path ->
         Error (Durable_source_read_failed { path; reason = "missing execution journal file" }))
    | Dated_tree_source { root; is_day_file; is_side_file } ->
      scan_directory
        ~is_foreign:(is_foreign_to_dated_tree ~root ~is_day_file ~is_side_file)
        (references_in_file ~mode ~context)
        root
        references
    | Payload_tree_source root -> scan_directory (references_in_payload_file ~mode) root references
    | Request_records_source root ->
      scan_directory (references_in_request_record ~context) root references
    | Optional_file path ->
      (match Unix.lstat path with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok references
       | exception Unix.Unix_error (code, fn, arg) ->
         Error (Durable_source_stat_failed { path; reason = unix_reason fn arg code })
       | _ -> scan_entry (references_in_file ~mode ~context) path references)
  in
  let open Result.Syntax in
  let* workspace =
    workspace_sources
      scope
      ~workspace_masc_dir:(Common.masc_dir_from_base_path ~base_path)
    |> List.fold_left
         (fun result source ->
            Result.bind result (fun progress -> scan_source progress source))
         (Ok Live_reference_set.empty)
  in
  scan_decoded_keeper_files ~mode ~base_path ~scope workspace
;;

let expand_artifact_manifests ~untyped_blobs ~on_untyped_warning ~store references =
  let rec expand expanded references = function
    | [] -> Ok (expanded, references)
    | reference :: rest when not (Tool_output.is_artifact_manifest_ref reference) ->
      expand expanded references rest
    | reference :: rest
      when Digest_set.mem reference.Tool_output.sha256 expanded ->
      expand expanded references rest
    | (reference : Tool_output.artifact_ref) :: rest ->
      let sha256 = reference.Tool_output.sha256 in
      let expanded = Digest_set.add sha256 expanded in
      (match Tool_blob_store.fetch store ~sha256 with
       | Error error ->
         Error
           (Artifact_manifest_read_failed
              { sha256; reason = Tool_blob_store.fetch_error_to_string error })
       | Ok None ->
         Error
           (Artifact_manifest_read_failed
              { sha256; reason = "referenced manifest blob is absent" })
       | Ok (Some payload) ->
         let decoded =
           try
             Yojson.Safe.from_string payload
             |> Tool_output.artifact_manifest_of_json
           with
           | Yojson.Json_error detail ->
             Tool_output.Invalid_artifact_manifest { detail }
         in
         (match decoded with
          | Tool_output.Decoded_artifact_manifest { artifact_refs; _ } ->
            let references, added =
              List.fold_left
                (fun (references, added) child ->
                   if Live_reference_set.mem (Artifact child) references
                   then references, added
                   else Live_reference_set.add (Artifact child) references, child :: added)
                (references, [])
                artifact_refs
            in
            expand expanded references (List.rev_append added rest)
          | Tool_output.Not_artifact_manifest ->
            Error
              (Artifact_manifest_invalid
                 { sha256; detail = "manifest MIME requires the canonical schema" })
          | Tool_output.Invalid_artifact_manifest { detail } ->
            Error (Artifact_manifest_invalid { sha256; detail })))
  in
  let open Result.Syntax in
  let artifacts =
    Live_reference_set.fold
      (fun reference artifacts ->
         match reference with
         | Artifact reference -> reference :: artifacts
         | History_media _ -> artifacts)
      references
      []
  in
  let* expanded, references = expand Digest_set.empty references (List.rev artifacts) in
  let rec probe_untyped expanded references = function
    | [] -> Ok references
    | { sha256; path; line } :: rest ->
      if Digest_set.mem sha256 expanded
      then probe_untyped expanded references rest
      else (
        let expanded = Digest_set.add sha256 expanded in
        match
          Tool_blob_store.fetch_bounded
            store
            ~sha256
            ~max_bytes:Tool_blob_store.max_served_bytes
        with
        | Error error ->
          on_untyped_warning
            (Unpinnable_malformed_blob_ref
               { path
               ; line
               ; detail =
                   Printf.sprintf
                     "blob %s, named without a media type, could not be read (%s); cannot verify whether it is an artifact manifest"
                     (Agent_core_sha256.to_hex sha256)
                     (Tool_blob_store.fetch_error_to_string error)
               });
          probe_untyped expanded references rest
        | Ok None ->
          on_untyped_warning
            (Unpinnable_malformed_blob_ref
               { path
               ; line
               ; detail =
                   Printf.sprintf
                     "blob %s, named without a media type, is absent; cannot verify whether it is an artifact manifest"
                     (Agent_core_sha256.to_hex sha256)
               });
          probe_untyped expanded references rest
        | Ok (Some payload) ->
          (match Yojson.Safe.from_string payload with
           | exception Yojson.Json_error _ ->
             (* Content-addressed SHA-256 verified payload is not JSON, so it
                cannot be a JSON artifact manifest. *)
             probe_untyped expanded references rest
           | json ->
             (match Tool_output.artifact_manifest_of_json json with
              | Tool_output.Decoded_artifact_manifest { artifact_refs; _ } ->
                let references, added =
                  List.fold_left
                    (fun (references, added) child ->
                       if Live_reference_set.mem (Artifact child) references
                       then references, added
                       else Live_reference_set.add (Artifact child) references, child :: added)
                    (references, [])
                    artifact_refs
                in
                let* expanded, references = expand expanded references (List.rev added) in
                probe_untyped expanded references rest
              | Tool_output.Not_artifact_manifest ->
                probe_untyped expanded references rest
              | Tool_output.Invalid_artifact_manifest { detail } ->
                on_untyped_warning
                  (Unpinnable_malformed_blob_ref
                     { path
                     ; line
                     ; detail =
                         Printf.sprintf
                           "blob %s, named without a media type, looks like an invalid artifact manifest: %s"
                           (Agent_core_sha256.to_hex sha256)
                           detail
                     });
                probe_untyped expanded references rest)))
  in
  probe_untyped expanded references untyped_blobs
;;

let candidate_snapshot_to_json candidates =
  `Assoc
    [ "schema_version", `Int 1
    ; ( "unreferenced_candidates"
      , `List
          (Digest_set.elements candidates
           |> List.map (fun sha256 -> `String (Agent_core_sha256.to_hex sha256))) )
    ]
;;

let candidate_snapshot_of_json ~path = function
  | `Assoc
      [ "schema_version", `Int 1
      ; "unreferenced_candidates", `List candidates
      ] ->
    let rec decode acc = function
      | [] -> Ok acc
      | `String sha256 :: rest ->
        (match Agent_core_sha256.of_hex sha256 with
         | Ok sha256 -> decode (Digest_set.add sha256 acc) rest
         | Error invalid ->
           Error
             (Candidate_snapshot_invalid
                { path
                ; detail =
                    Agent_core_sha256.hex_error_to_string invalid
                }))
      | _ ->
        Error
          (Candidate_snapshot_invalid
             { path; detail = "candidate hashes must be strings" })
    in
    decode Digest_set.empty candidates
  | _ ->
    Error
      (Candidate_snapshot_invalid
         { path
         ; detail =
             "expected exact schema_version=1 and unreferenced_candidates"
         })
;;

let load_candidate_snapshot ~base_path =
  let path = candidate_snapshot_path ~base_path in
  match Fs_compat.load_owned_regular_file ~ownership_root:base_path path with
  | Ok None -> Ok Digest_set.empty
  | Ok (Some payload) ->
    (try
       Yojson.Safe.from_string payload |> candidate_snapshot_of_json ~path
     with
    | Yojson.Json_error detail ->
      Error (Candidate_snapshot_invalid { path; detail }))
  | Error error ->
    Error
      (Candidate_snapshot_read_failed
         { path
         ; detail =
             Fs_compat.owned_regular_file_read_error_to_string error
         })
;;

let save_candidate_snapshot ~base_path candidates =
  let path = candidate_snapshot_path ~base_path in
  let parent = Filename.dirname path in
  let payload =
    candidate_snapshot_to_json candidates
    |> Yojson.Safe.pretty_to_string
  in
  let inspect_parent () =
    match
      Fs_compat.inspect_owned_directory_chain
        ~ownership_root:base_path
        parent
    with
    | Ok observation -> Ok observation
    | Error rejection ->
      Error
        (Fs_compat.owned_directory_chain_rejection_to_string rejection)
  in
  let open Result.Syntax in
  let* before =
    match inspect_parent () with
    | Error detail ->
      Error (Candidate_snapshot_write_failed { path; detail })
    | Ok Fs_compat.Owned_directory_missing ->
      Safe_ops.handle
        (fun () ->
           Fs_compat.mkdir_p parent;
           match inspect_parent () with
           | Ok (Fs_compat.Owned_directory stats) -> Ok stats
           | Ok Fs_compat.Owned_directory_missing ->
             Error
               (Candidate_snapshot_write_failed
                  { path; detail = "candidate snapshot parent was not created" })
           | Error detail ->
             Error (Candidate_snapshot_write_failed { path; detail }))
        (fun exn ->
           Error
             (Candidate_snapshot_write_failed
                { path; detail = Printexc.to_string exn }))
    | Ok (Fs_compat.Owned_directory stats) -> Ok stats
  in
  let* () =
    match Fs_compat.save_file_atomic_strict path payload with
    | Ok () -> Ok ()
    | Error detail ->
      Error (Candidate_snapshot_write_failed { path; detail })
  in
  match inspect_parent () with
  | Ok (Fs_compat.Owned_directory after)
    when before.st_dev = after.st_dev && before.st_ino = after.st_ino ->
    Ok ()
  | Ok (Fs_compat.Owned_directory _) ->
    Error
      (Candidate_snapshot_write_failed
         { path; detail = "candidate snapshot parent identity changed" })
  | Ok Fs_compat.Owned_directory_missing ->
    Error
      (Candidate_snapshot_write_failed
         { path; detail = "candidate snapshot parent disappeared" })
  | Error detail ->
    Error (Candidate_snapshot_write_failed { path; detail })
;;

type live_references =
  { references : Live_reference_set.t
  ; foreign_paths : string list
  ; foreign_digests : Digest_set.t
    (* What the files at [foreign_paths] name. Nothing in such a file says
       whether a digest names an artifact or history media, so it holds
       both. *)
  }

let collect_live_references ~mode_of ~base_path ~scope =
  let open Result.Syntax in
  let store = Tool_blob_store.create ~base_path in
  let warnings = ref [] in
  let untyped_blobs = ref [] in
  let foreign_paths = ref [] in
  let callbacks =
    { warn = (fun warning -> warnings := warning :: !warnings)
    ; record_untyped_blob = (fun entry -> untyped_blobs := entry :: !untyped_blobs)
    }
  in
  let* direct_live =
    scan_live_references
      ~mode:(mode_of callbacks)
      ~on_foreign_file:(fun path -> foreign_paths := path :: !foreign_paths)
      ~base_path
      ~scope
  in
  let foreign_paths = List.rev !foreign_paths in
  let foreign_digests =
    List.fold_left
      (fun found path ->
         match digests_in_foreign_file ~store ~ownership_root:base_path path with
         | Ok digests ->
           Digest_set.iter
             (fun sha256 -> callbacks.record_untyped_blob { sha256; path; line = 1 })
             digests;
           Digest_set.union found digests
         | Error detail ->
           callbacks.warn (Unpinnable_malformed_blob_ref { path; line = 1; detail });
           found)
      Digest_set.empty
      foreign_paths
  in
  let* references =
    expand_artifact_manifests
      ~untyped_blobs:(List.rev !untyped_blobs)
      ~on_untyped_warning:callbacks.warn
      ~store
      direct_live
  in
  Ok ({ references; foreign_paths; foreign_digests }, List.rev !warnings)
;;

let live_references_resilient ~base_path ~scope =
  collect_live_references
    ~mode_of:(fun callbacks -> Resilient_structured callbacks)
    ~base_path
    ~scope
;;

(* A strict scan has ended at any malformed reference of a record by now, so a
   warning here is about a foreign file. *)
let live_references ~base_path ~scope =
  let open Result.Syntax in
  let* live, warnings =
    collect_live_references ~mode_of:(fun _ -> Strict_structured) ~base_path ~scope
  in
  match
    List.find_map
      (function
        | Unpinnable_malformed_blob_ref { path; line; detail } ->
          Some (Durable_source_parse_failed { path; line; detail })
        | Pinned_legacy_blob_ref _ -> None)
      warnings
  with
  | Some error -> Error error
  | None -> Ok live
;;

let foreign_files live = live.foreign_paths

let fold_live_sha256 live ~init ~f =
  Digest_set.fold
    (fun sha256 acc -> f acc sha256)
    live.foreign_digests
    (Live_reference_set.fold
       (fun reference acc -> f acc (live_reference_sha256 reference))
       live.references
       init)
;;

(* History sources sort after every artifact and among themselves by digest,
   so the first element at or past [sha256] is the only one that can match. *)
let holds_history_media live ~sha256 =
  Digest_set.mem sha256 live.foreign_digests
  ||
  match
    Live_reference_set.find_first_opt
      (function
        | Artifact _ -> false
        | History_media stored ->
          Agent_core_sha256.compare stored.Agent_core_base.History.sha256 sha256 >= 0)
      live.references
  with
  | Some (History_media stored) ->
    Agent_core_sha256.equal stored.Agent_core_base.History.sha256 sha256
  | Some (Artifact _) | None -> false
;;

let run ~base_path ~scope ~mode =
  let open Result.Syntax in
  let store = Tool_blob_store.create ~base_path in
  let* unclassified =
    let* entries = unclassified_entries ~base_path scope in
    Ok (List.map unclassified_entry_to_string entries)
  in
  let* live_references = live_references ~base_path ~scope in
  let live =
    fold_live_sha256 live_references ~init:Digest_set.empty ~f:(fun hashes sha256 ->
      Digest_set.add sha256 hashes)
  in
  let* previous_candidates = load_candidate_snapshot ~base_path in
  let* blob_list =
    match Tool_blob_store.list_all store with
    | Ok blobs -> Ok blobs
    | Error error -> Error (Blob_listing_failed error)
  in
  let blobs =
    blob_list
    |> List.fold_left
         (fun acc sha256 -> Digest_set.add sha256 acc)
         Digest_set.empty
  in
  let current_candidates = Digest_set.diff blobs live in
  let* () = save_candidate_snapshot ~base_path current_candidates in
  let deletable =
    match mode with
    | Observe_only -> Digest_set.empty
    | Delete_previous_candidates ->
      if unclassified = []
      then Digest_set.inter previous_candidates current_candidates
      else Digest_set.empty
  in
  let* deleted =
    Digest_set.fold
      (fun sha256 result ->
         let* count = result in
         match Tool_blob_store.delete store ~sha256 with
         | Ok true -> Ok (count + 1)
         | Ok false -> Ok count
         | Error error -> Error (Blob_delete_failed error))
      deletable
      (Ok 0)
  in
  Ok
    { live_references = Digest_set.cardinal live
    ; blobs_observed = Digest_set.cardinal blobs
    ; candidates_recorded = Digest_set.cardinal current_candidates
    ; deleted
    ; unclassified
    ; foreign_files = foreign_files live_references
    }
;;
