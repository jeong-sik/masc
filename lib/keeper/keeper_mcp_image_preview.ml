(* A small per-call gallery, independent of the number of images the
   connector supplies to the model. Bound the decoding work as well as
   storage and the operator's first-page envelope. *)
let max_candidates = 8
let max_gallery_bytes = min Attachment_store.default_max_bytes Tool_blob_store.max_served_bytes

module Digest_set = Set.Make (Agent_core_sha256)

let prepare ~remaining (image : Keeper_mcp_content.shared_image) =
  let open Option.Syntax in
  let* declared = Attachment_store.mime_of_string image.media_type in
  if Attachment_store.media_kind_of_mime declared <> Attachment_store.Image
     || String.length image.encoded > ((remaining + 2) / 3) * 4
  then None
  else
    let* bytes = Result.to_option (Base64.decode image.encoded) in
    if String.length bytes > remaining || Keeper_raster_payload.detect bytes <> Some declared
    then None
    else Some (Attachment_store.mime_to_string declared, Tool_blob_store.prepare_payload ~bytes)

let retain ~base_path ~keeper_name ~retained images =
  let run () =
    let store = Tool_blob_store.create ~base_path in
    let budget = min (Attachment_store.max_bytes ()) max_gallery_bytes in
    let persist (mime, payload) =
      let sha256 = Tool_blob_store.prepared_sha256 payload in
      let matches (ref_ : Tool_output.artifact_ref) =
        Agent_core_sha256.equal ref_.sha256 sha256 && String.equal ref_.mime mime &&
        ref_.bytes = String.length (Tool_blob_store.prepared_bytes payload) in
      match List.find_opt matches retained with
      | Some reference -> Some reference
      | None ->
        Cancel_safe.protect ~on_exn:(fun _ -> None) (fun () ->
          Some (Tool_blob_store.put_prepared_durable_reuse store ~payload ~mime))
    in
    let rec collect slots remaining seen kept skipped = function
      | [] -> List.rev kept, skipped
      | _ :: _ when slots = 0 || remaining = 0 -> List.rev kept, true
      | image :: rest ->
        let next = collect (slots - 1) in
        match prepare ~remaining image with
        | None -> next remaining seen kept true rest
        | Some ((_, payload) as prepared) ->
          let hash = Tool_blob_store.prepared_sha256 payload in
          if Digest_set.mem hash seen then next remaining seen kept skipped rest
          else
            let seen = Digest_set.add hash seen in
            match persist prepared with
            | None -> next remaining seen kept true rest
            | Some reference ->
              next (remaining - reference.bytes) seen
                (Tool_output.with_preview reference "" :: kept) skipped rest
    in
    let kept, skipped = collect max_candidates budget Digest_set.empty [] false images in
    if skipped then Log.Keeper.emit Log.Warn ~keeper_name "Some MCP image previews were unavailable";
    kept
  in
  match images with
  | [] -> []
  | _ :: _ ->
    Cancel_safe.protect
      ~on_exn:(fun _ ->
        Log.Keeper.emit Log.Warn ~keeper_name "MCP image previews unavailable";
        [])
      (fun () -> Eio_guard.run_in_systhread ~label:"mcp-image-previews" run)

let decode json =
  let raster mime =
    match Attachment_store.mime_of_string mime with
    | Some kind -> Attachment_store.media_kind_of_mime kind = Attachment_store.Image
                   && String.equal mime (Attachment_store.mime_to_string kind)
    | None -> false in
  let rec loop slots remaining seen kept = function
    | [] -> List.rev kept
    | _ :: _ when slots = 0 -> []
    | item :: rest ->
      match Tool_output.normalized_artifact_ref_of_json item with
      | Tool_output.Decoded_normalized_artifact_ref ref_
        when ref_.bytes > 0 && ref_.bytes <= remaining && String.equal ref_.preview ""
             && raster ref_.mime && not (Digest_set.mem ref_.sha256 seen) ->
        loop (slots - 1) (remaining - ref_.bytes) (Digest_set.add ref_.sha256 seen)
          (ref_ :: kept) rest
      | Tool_output.Decoded_normalized_artifact_ref _
      | Tool_output.Invalid_normalized_artifact_ref _
      | Tool_output.Not_normalized_artifact_ref -> [] in
  match json with
  | `List items -> loop max_candidates max_gallery_bytes Digest_set.empty [] items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> []
