module Store = Multimodal.Vision_artifact_store

type source = Path of string | Artifact of Store.handle

open Result.Syntax

let source_of_args = function
  | `Assoc [ ("path", `String path) ] when String.trim path <> "" -> Ok (Path path)
  | `Assoc [ ("artifact", `String handle) ] when String.trim handle <> "" ->
      Ok (Artifact (Store.of_string (String.trim handle)))
  | `Assoc [ ("attachment_id", `String handle) ] when String.trim handle <> "" ->
      Ok (Artifact (Store.of_string (String.trim handle)))
  | _ -> Error "Provide exactly one non-empty string: path or artifact (att_<sha256> or 64-hex hash)."

let load_error (kind, code) detail =
  Keeper_blob_lookup_failure.failure_class kind, code, detail

(* Why an attachment handle this Keeper cannot read is missing, told apart by
   what the store still holds: an eviction marker with no metadata (the LRU
   prune removed pin, metadata and bytes), metadata whose ephemeral pin is
   gone (eviction for its owner), metadata reserved for another Keeper (a
   retention boundary, not eviction), or nothing at all (most likely never
   stored, though a purge leaves no trace either). These used to collapse into
   one "not found" answer that claimed "never stored". *)
type absent_cause =
  | Never_stored
  | Ephemeral_evicted
  | Ephemeral_pin_evicted
  | Ephemeral_owned_by_other of string
  | Cause_unreadable

let absent_cause ~config ~(meta : Keeper_meta_contract.keeper_meta) sha256 =
  let store = Attachment_store.create ~base_path:config.Workspace.base_path in
  match Attachment_store.get_meta_by_sha256 store ~sha256 with
  | Ok None ->
    if Attachment_store.evicted_marker_exists store ~sha256
    then Ephemeral_evicted
    else Never_stored
  | Ok (Some { retention = Attachment_store.Durable; _ }) -> Cause_unreadable
  | Ok (Some { retention = Attachment_store.Ephemeral { keeper = owner }; _ }) ->
    (match Attachment_store.check_ephemeral_pin store ~keeper:meta.name ~sha256 with
     | Ok true -> Cause_unreadable
     | Ok false when String.equal owner meta.name -> Ephemeral_pin_evicted
     | Ok false -> Ephemeral_owned_by_other owner
     | Error _ -> Cause_unreadable)
  | Error _ -> Cause_unreadable

let absent_cause_note = function
  | Never_stored ->
    "cause: the attachment store holds neither metadata nor an eviction \
     marker for this sha256, so the bytes were most likely never stored in \
     the attachment store this lookup reads (or a purge removed every trace; \
     this lookup cannot fully prove never-stored)."
  | Ephemeral_evicted ->
    "cause: this sha256's ephemeral attachment was evicted by the store's \
     LRU prune, which removed its pin and, with no pin left, its metadata \
     and bytes as well (the eviction marker remains). The bytes are no \
     longer readable: re-run the tool that originally produced the image \
     instead of retrying this handle - a successful fresh read is re-stored \
     durably and will not rotate away mid-conversation."
  | Ephemeral_pin_evicted ->
    "cause: the attachment store still holds metadata for this sha256 as this \
     Keeper's ephemeral attachment, but this Keeper's ephemeral pin for it is \
     gone - the LRU prune evicted it (the pin read succeeded and found it \
     absent, so this is not a read failure). If no other Keeper still pins \
     the bytes they were deleted with the pin; either way this Keeper cannot \
     read them. Re-run the tool that originally produced the image instead \
     of retrying this handle - a successful fresh read is re-stored durably \
     and will not rotate away mid-conversation."
  | Ephemeral_owned_by_other owner ->
    Printf.sprintf
      "cause: the attachment store still holds this sha256 as an ephemeral \
       attachment reserved for Keeper %s, and this Keeper holds no ephemeral \
       pin on it, so this Keeper cannot read the bytes. That is a retention \
       boundary, not eviction: ask Keeper %s to read the image once (which \
       re-stores it durably) or obtain the bytes from the source that named \
       this handle."
      owner owner
  | Cause_unreadable ->
    "cause: not determined from the attachment store (it holds metadata this \
     Keeper could still read, or reading it failed)."

(* An artifact handle names an attachment of this Keeper first. A handle the
   attachment store does not hold for this Keeper is then looked up in the
   Agent Core media store, where the history keeps its images: an image handle
   of an ended turn names one by the SHA-256 of its raw bytes. *)
let load_artifact ~config ~(meta : Keeper_meta_contract.keeper_meta) handle =
  let raw = Store.to_string handle in
  match Attachment_store.parse_id_or_sha256 raw with
  | Error reason ->
    Error
      (load_error
         (Keeper_blob_lookup_failure.Malformed_sha256, "invalid_artifact")
         (Printf.sprintf
            "%s (%s)"
            (Store.load_error_to_string (Store.Malformed_handle raw))
            reason))
  | Ok sha256 ->
    let base_path = config.Workspace.base_path in
    (match
       Keeper_vision_tool.load_artifact
         ~dir:(Keeper_vision_tool.vision_store_dir ~base_path ~keeper_name:meta.name ())
         (Store.of_string sha256)
     with
     | Ok bytes -> Ok bytes
     | Error (Store.Malformed_handle _ as error) ->
       Error
         (load_error (Keeper_blob_lookup_failure.Malformed_sha256, "invalid_artifact")
            (Store.load_error_to_string error))
     | Error ((Store.Hash_mismatch _ | Store.Read_failed _) as error) ->
       Error
         (load_error (Keeper_blob_lookup_failure.Unreadable, "artifact_load_failed")
            (Store.load_error_to_string error))
     | Error (Store.Missing_artifact _ as missing) ->
       (match
          Keeper_vision_tool.load_history_media ~base_path
            ~max_bytes:(Keeper_vision_tool.max_image_bytes ()) sha256
        with
        | Ok (Some bytes) -> Ok bytes
        | Ok None ->
          let cause = absent_cause ~config ~meta sha256 in
          Error
            (load_error (Keeper_blob_lookup_failure.Absent, "artifact_not_found")
               (Printf.sprintf
                  "%s; the history media store holds no blob %s (%s). If this \
                   sha256 is a lane observation's receipt.output_sha256, it \
                   digests the whole observation, not its image: pass the \
                   attachment_id that a screen tool result named as stored \
                   media instead."
                  (Store.load_error_to_string missing) sha256
                  (absent_cause_note cause)))
        | Error (Tool_blob_store.Too_large _ as error) ->
          Error
            ( Tool_result.Policy_rejection
            , "image_too_large"
            , Tool_blob_store.fetch_error_to_string error )
        | Error (Tool_blob_store.Invalid_sha256 _ as error) ->
          Error
            (load_error (Keeper_blob_lookup_failure.Malformed_sha256, "invalid_artifact")
               (Tool_blob_store.fetch_error_to_string error))
        | Error
            ((Tool_blob_store.Owned_read_failed _ | Tool_blob_store.Invalid_max_bytes _
             | Tool_blob_store.Integrity_mismatch _) as error) ->
          Error
            (load_error (Keeper_blob_lookup_failure.Unreadable, "artifact_load_failed")
               (Tool_blob_store.fetch_error_to_string error))))

let handle ?turn_sandbox_factory ~config ~(meta : Keeper_meta_contract.keeper_meta)
    ~args () =
  let start_time = Tool_timing.start () in
  let failed class_ code detail =
    Keeper_tool_execution.failure_data ~class_ ~message:detail
      (`Assoc [ "ok", `Bool false; "error", `String code; "detail", `String detail ])
  in
  match source_of_args args with
  | Error detail -> failed Tool_result.Policy_rejection "invalid_args" detail
  | Ok source ->
      let bytes = match source with
        | Path path ->
            Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix
              ?turn_sandbox_factory ~config ~meta ~path
              ~max_bytes:(Keeper_vision_tool.max_image_bytes () + 1) ()
            |> Result.map_error (function
                 | Keeper_sandbox_read_backend.Missing_file detail ->
                   Tool_result.Workflow_rejection, "path_not_found", detail
                 | Keeper_sandbox_read_backend.Not_a_file detail ->
                   Tool_result.Workflow_rejection, "path_not_a_file", detail
                 | Keeper_sandbox_read_backend.Read_refused detail ->
                   Tool_result.Workflow_rejection, "path_read_refused", detail
                 | Keeper_sandbox_read_backend.Read_failed detail ->
                   Tool_result.Runtime_failure, "sandbox_image_read_failed", detail)
        | Artifact handle -> load_artifact ~config ~meta handle
      in
      let prepared =
        let* bytes = bytes in
        let* () = Keeper_vision_tool.validate_image_size bytes
          |> Result.map_error (fun detail -> Tool_result.Policy_rejection, "image_too_large", detail) in
        let* media_type = Keeper_vision_tool.sniff_image_media_type bytes
          |> Result.map_error (fun detail -> Tool_result.Policy_rejection, "invalid_media_type", detail) in
        let* dimensions = match Keeper_image_dimensions.image_dimensions bytes with
          | Some (width, height) when width <= 0 || height <= 0 ->
              Error (Tool_result.Policy_rejection, "invalid_image", "Image dimensions must be positive.")
          | dimensions -> Ok dimensions
        in
        (* Persist verified bytes as a durable attachment in Attachment_store so
           rotating ephemeral captures never invalidate this conversation. *)
        let* stored = Keeper_vision_tool.store_kept ~base_path:config.Workspace.base_path ~keeper_name:meta.name bytes
          |> Result.map_error (fun detail -> Tool_result.Runtime_failure, "artifact_store_failed", detail) in
        Ok (bytes, media_type, dimensions, stored)
      in
      match prepared with
      | Error (class_, code, detail) -> failed class_ code detail
      | Ok (bytes, media_type, dimensions, stored) ->
          let artifact = Store.to_string stored.Keeper_vision_tool.handle in
          let sha256 = Agent_core_sha256.(digest_string bytes |> to_hex) in
          let attachment_id = Attachment_store.id_prefix ^ sha256 in
          let url = Attachment_store.url_of_id attachment_id in
          let data = `Assoc
            ([ "ok", `Bool true
             ; "attachment_id", `String attachment_id
             ; "url", `String url
             ; "artifact", `String artifact
             ; "sha256", `String sha256
             ; "media_type", `String media_type
             ; "bytes", `Int (String.length bytes)
             ; "visual_input", `Bool true ]
             @ (match dimensions with
                | Some (width, height) -> ["width", `Int width; "height", `Int height]
                | None -> [])
             @ match source with Path path -> [ "source_path", `String path ] | Artifact _ -> [])
          in
          Tool_result.make_ok ~tool_name:"keeper_image_read" ~start_time
            ~data ~content_blocks:
              [ Llm_provider.Types.Text (Yojson.Safe.to_string data)
              ; Llm_provider.Types.image_block ~media_type ~source:(Llm_provider.Types.Base64 (Base64.encode_exn bytes)) ] ()
          |> Keeper_tool_execution.of_tool_result
          (* A sandbox file becomes an attachment here; an artifact or
             attachment was already one, so the call only quotes it. *)
          |> Keeper_tool_execution.with_made_attachments
               (match source with Path _ -> [ stored.attachment ] | Artifact _ -> [])

let admission_hook ~accepts_image_input = function
  | Agent_core.Hooks.PreToolUse { tool_name = "keeper_image_read"; _ }
    when not accepts_image_input ->
      Agent_core.Hooks.Block
        "The selected runtime does not declare image input support. Use keeper_analyze_image for a delegated text reading. No pixels were read or sent."
  | Agent_core.Hooks.PreToolUse { tool_name = "keeper_analyze_image"; _ }
    when accepts_image_input ->
      Agent_core.Hooks.Block
        "The selected runtime natively supports vision input. Inspect images directly with keeper_image_read instead of delegating to keeper_analyze_image."
  | Agent_core.Hooks.PreToolUse _
  | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
  | Agent_core.Hooks.AfterTurn _ | Agent_core.Hooks.AfterRestoredTurn _ | Agent_core.Hooks.PostToolUse _
  | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
  | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ ->
      Agent_core.Hooks.Continue
