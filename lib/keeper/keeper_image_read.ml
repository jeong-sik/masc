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
   what the store still holds: no metadata at all (the bytes were never stored,
   or they only ever reached a store this lookup does not read) versus metadata
   whose ephemeral pin expired, which is eviction. The two used to collapse into
   one "not found" answer, so a single failure could not name its cause. *)
type absent_cause =
  | Never_stored
  | Ephemeral_pin_evicted
  | Cause_unreadable

let absent_cause ~config ~(meta : Keeper_meta_contract.keeper_meta) sha256 =
  let store = Attachment_store.create ~base_path:config.Workspace.base_path in
  match Attachment_store.get_meta_by_sha256 store ~sha256 with
  | Ok None -> Never_stored
  | Ok (Some { retention = Attachment_store.Durable; _ }) -> Cause_unreadable
  | Ok (Some { retention = Attachment_store.Ephemeral _; _ }) ->
    if Attachment_store.has_ephemeral_pin store ~keeper:meta.name ~sha256
    then Cause_unreadable
    else Ephemeral_pin_evicted
  | Error _ -> Cause_unreadable

let absent_cause_note = function
  | Never_stored ->
    "cause: the attachment store holds no metadata for this sha256, so the bytes \
     were never stored there (or only in a store this lookup does not read)."
  | Ephemeral_pin_evicted ->
    "cause: the attachment store still holds metadata for this sha256, but its \
     ephemeral pin for this Keeper is gone, which is eviction (the bytes are no \
     longer readable by this Keeper)."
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
  | Error _ ->
    Error
      (load_error
         (Keeper_blob_lookup_failure.Malformed_sha256, "invalid_artifact")
         (Store.load_error_to_string (Store.Malformed_handle raw)))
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
        let* artifact = Keeper_vision_tool.store_kept ~base_path:config.Workspace.base_path ~keeper_name:meta.name bytes
          |> Result.map_error (fun detail -> Tool_result.Runtime_failure, "artifact_store_failed", detail) in
        Ok (bytes, media_type, dimensions, Store.to_string artifact)
      in
      match prepared with
      | Error (class_, code, detail) -> failed class_ code detail
      | Ok (bytes, media_type, dimensions, artifact) ->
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
