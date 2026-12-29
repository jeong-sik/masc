(** Keeper_chat_media_store — where model-generated media is stored.

    Model-generated media streamed by AGENT_CORE as
    [MediaDelta { media_type; source }] is stored durably in
    {!Attachment_store} under [<masc_dir>/attachments/] and surfaced via
    canonical [/api/v1/attachments/att_<sha256>] URLs. Non-allowlisted model-generated formats (e.g.
    FLAC, AAC, PCM, video) are preserved via {!Attachment_store.put_opaque} as
    downloadable evidence rather than dropped.
    {!Tool_blob_sweep.sweep_attachments} (also run by
    {!Tool_blob_sweep.reclaim}) deletes unreferenced blobs; the server's daily
    sweep runs neither ([Server_tool_blob_sweep]). The voice-clip TTL sweep
    only owns [<masc_dir>/audio]. *)

type persist_error =
  | Unsupported_source_type of Agent_core.Types.media_source_kind
  | Invalid_base64 of string
  | Media_too_large of { size_bytes : int; max_bytes : int }
  | Write_failed of string

let normalize s = String.lowercase_ascii (String.trim s)

let max_raw_bytes () =
  Env_config_keeper.KeeperGeneratedMedia.max_bytes ()

let max_wire_bytes () =
  let raw_cap = max_raw_bytes () in
  ((raw_cap + 2) / 3 * 4) + 4096

let validate_raw_size data =
  let size_bytes = String.length data in
  let max_bytes = max_raw_bytes () in
  if size_bytes > max_bytes
  then Error (size_bytes, max_bytes)
  else Ok ()

let put_attachment_meta ~base_dir ~media_type ~data =
  let store = Attachment_store.create ~base_path:base_dir in
  let declared_mime =
    let m = normalize media_type in
    if String.equal m "" then None else Some m
  in
  let put_with ?declared () =
    Attachment_store.put
      ~max_bytes:(max_raw_bytes ())
      ?declared_mime:declared
      ~origin:Attachment_store.Model_generated
      ~created_by:"keeper"
      ~retention:Attachment_store.Durable
      store
      ~bytes:data
  in
  match put_with ?declared:declared_mime () with
  | Ok meta -> Ok meta
  | Error (Attachment_store.Mime_mismatch _) ->
    (* If the provider mislabeled a supported image/audio/document (e.g. JPEG
       bytes labeled image/png), trust magic-byte sniffing instead of dropping
       the generated media. *)
    put_with ()
  | Error (Attachment_store.Unsupported_or_unknown_format _ | Attachment_store.Encrypted_document _) ->
    (* Preserve non-allowlisted model-generated media (e.g. FLAC, AAC, PCM,
       video, an encrypted document) opaquely so generated evidence is never
       dropped; HTTP serves opaque binaries strictly with
       [Content-Disposition: attachment]. *)
    Attachment_store.put_opaque
      ~max_bytes:(max_raw_bytes ())
      ?declared_mime
      ~origin:Attachment_store.Model_generated
      ~created_by:"keeper"
      ~retention:Attachment_store.Durable
      store
      ~bytes:data
  | Error
      (( Attachment_store.Empty_payload
       | Attachment_store.Payload_too_large _
       | Attachment_store.Forbidden_mime _
       | Attachment_store.Stored_format_conflict
       | Attachment_store.Invalid_keeper_name _
       | Attachment_store.Store_io_failed _ ) as err) -> Error err

let persist_result ~base_dir ~media_type ~data =
  match validate_raw_size data with
  | Error (size_bytes, max_bytes) ->
      Error
        (Printf.sprintf "generated media too large: size_bytes=%d max_bytes=%d"
           size_bytes
           max_bytes)
  | Ok () ->
      (match put_attachment_meta ~base_dir ~media_type ~data with
       | Ok meta -> Ok (meta.sha256, Attachment_store.url_of_id meta.id)
       | Error err -> Error (Attachment_store.put_error_to_string err))

let persist_error_to_string = function
  | Unsupported_source_type source_type ->
      Printf.sprintf "unsupported media source_type: %s"
        (Llm_provider.Types.media_source_kind_to_string source_type)
  | Invalid_base64 msg ->
      "invalid base64 media payload: " ^ msg
  | Media_too_large { size_bytes; max_bytes } ->
      Printf.sprintf "generated media too large: size_bytes=%d max_bytes=%d"
        size_bytes
        max_bytes
  | Write_failed msg ->
      "failed to persist generated media: " ^ msg

let raw_data_of_source = function
  | Llm_provider.Types.Base64 data -> (
      match Base64.decode data with
      | Ok raw -> Ok raw
      | Error (`Msg msg) -> Error (Invalid_base64 msg))
  | (Llm_provider.Types.Url _ | Llm_provider.Types.File_id _) as source ->
      Error (Unsupported_source_type (Llm_provider.Types.media_source_kind_of_source source))

let persist_media_source_meta ~base_dir ~media_type ~source =
  match raw_data_of_source source with
  | Error err -> Error err
  | Ok raw ->
      (match validate_raw_size raw with
       | Error (size_bytes, max_bytes) ->
           Error (Media_too_large { size_bytes; max_bytes })
       | Ok () -> (
           match put_attachment_meta ~base_dir ~media_type ~data:raw with
           | Ok meta -> Ok meta
           | Error (Attachment_store.Payload_too_large { actual; maximum }) ->
               Error (Media_too_large { size_bytes = actual; max_bytes = maximum })
           | Error
               (( Attachment_store.Empty_payload
                | Attachment_store.Unsupported_or_unknown_format _
                | Attachment_store.Forbidden_mime _
                | Attachment_store.Mime_mismatch _
                | Attachment_store.Encrypted_document _
                | Attachment_store.Stored_format_conflict
                | Attachment_store.Invalid_keeper_name _
                | Attachment_store.Store_io_failed _ ) as err) ->
               Error (Write_failed (Attachment_store.put_error_to_string err))))

let persist_media_source_result ~base_dir ~media_type ~source =
  Result.map
    (fun (meta : Attachment_store.meta) ->
       meta.sha256, Attachment_store.url_of_id meta.id)
    (persist_media_source_meta ~base_dir ~media_type ~source)
