open Result.Syntax

let fail class_ message = Keeper_tool_execution.failure ~class_ message

let stored_file_key = "artifact"

let names_stored_file : Yojson.Safe.t -> bool = function
  | `Assoc fields -> List.mem_assoc stored_file_key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false

let stored_text ~base_path (file : Keeper_peer_artifact_ref.t) =
  let sha256 = (file :> Agent_core_sha256.t) in
  (* The whole file is read and hashed: a host thread's work. *)
  match Systhread_host.run ~label:"artifact-publish-read" (fun () ->
      Tool_blob_store.fetch_bounded (Tool_blob_store.create ~base_path) ~sha256
        ~max_bytes:Tool_blob_store.max_served_bytes) with
  | Ok (Some text) when not (String.is_valid_utf_8 text) ->
    Error (Tool_result.Policy_rejection, "The stored file is not UTF-8 text.")
  | Ok (Some text) when String.equal (String.trim text) "" ->
    Error (Tool_result.Policy_rejection, "The stored file has no text.")
  | Ok (Some text) -> Ok text
  | Ok None ->
    Error ( Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Absent
          , Printf.sprintf "No stored file has the sha256 %s." (Agent_core_sha256.to_hex sha256) )
  | Error (Tool_blob_store.Too_large { path = (_ : string); actual; maximum }) ->
    Error ( Tool_result.Policy_rejection
          , Printf.sprintf "The stored file has %d bytes; a document has at most %d." actual maximum )
  | Error (( Tool_blob_store.Owned_read_failed _ | Tool_blob_store.Invalid_max_bytes _
           | Tool_blob_store.Integrity_mismatch _ ) as error) ->
    Error ( Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Unreadable
          , Tool_blob_store.fetch_error_to_string error )

let rejected message = Tool_result.Policy_rejection, message

(* [stand_in] makes the field that takes the place of the stored file's name.
   Arguments that name no file stay as they are. *)
let in_place_of_the_file ~base_path (args : Yojson.Safe.t) stand_in =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt stored_file_key fields with
     | None -> Ok args
     | Some (_ : Yojson.Safe.t) when List.mem_assoc "content" fields ->
       Error (rejected "Give the text as content or name a stored file as artifact, not both.")
     | Some named ->
       let* file = Keeper_peer_artifact_ref.of_json named |> Result.map_error rejected in
       let* text = stored_text ~base_path file in
       let* field = stand_in file text in
       Ok (`Assoc (field :: List.remove_assoc stored_file_key fields)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Ok args

(* The text of a stored file stands in the request as its content, so one
   reader decides what a request may say. *)
let request_of_args ~base_path args =
  let* args =
    in_place_of_the_file ~base_path args (fun (_ : Keeper_peer_artifact_ref.t) text ->
      Ok ("content", `String text)) in
  Published_artifact.request_of_json args |> Result.map_error rejected

(* The store keeps no media type of a file. *)
let stored_mime = "application/octet-stream"

let shown ~base_path ~keeper_name args =
  in_place_of_the_file ~base_path args (fun file text ->
    (* A preview can split a secret at either cut or fold a header into
       the next line. Mask the whole document while those boundaries remain. *)
    let redaction =
      Keeper_secret_redaction.snapshot_with_additional_secret_files_waiting
        ~redact_identity_scalars:true ~additional_secret_files:[] ~base_path ~keeper_name in
    let preview =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Keeper_secret_redaction.redact_approval_text redaction text
        |> Tool_blob_store.make_preview) in
    let* reference =
      Tool_output.make_artifact_ref ~sha256:(file :> Agent_core_sha256.t)
        ~bytes:(String.length text)
        ~preview ~mime:stored_mime
      |> Result.map_error (fun error -> rejected (Tool_output.make_error_to_string error)) in
    Ok (stored_file_key, Tool_output.normalized_artifact_ref_to_json reference))

let handle_with_manifest ~persist_manifest ~public_base ~base_path ~author ~args =
  let start_time = Tool_timing.start () in
  match request_of_args ~base_path args with
  | Error (class_, message) -> fail class_ message
  | Ok request ->
    match Published_artifact_store.publish ~base_path ~author request with
    | Ok (artifact, revision) ->
      (* Publication has committed. Preserve its receipt before model delivery;
         a normalized body reference needs a durable result manifest too. *)
      Eio.Cancel.protect (fun () ->
        let media_refs =
          Published_artifact.extract_media_refs
            request.Published_artifact.format
            request.Published_artifact.content
        in
        let missing_media_refs = Workspace_media.known_missing ~base_path media_refs in
        let data =
          `Assoc (Keeper_artifact_discovery.latest_read_field ~id:artifact.id ::
            Published_artifact.publication_fields ~media_refs ~missing_media_refs
              ~public_base ~id:artifact.id revision)
        in
        let result = Tool_result.make_ok ~tool_name:"keeper_artifact_publish"
            ~start_time ~data ()
          |> Tool_result.with_retained_artifacts [revision.body] in
        match persist_manifest ~base_path result with
        | Ok result -> Keeper_tool_execution.of_tool_result result
        | Error (error : Tool_bridge.externalization_error) ->
          Log.Keeper.error "published report result manifest unavailable: %s" error.message;
          Keeper_tool_execution.failure_data ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Proven_post_effect
            ~message:"The report was published, but its result manifest could not be stored. Open revision_url or read the recorded artifact; do not publish it again."
            data
          |> Keeper_tool_execution.with_retained_artifacts [revision.body])
    | Error (Published_artifact_store.Invalid message) -> fail Tool_result.Policy_rejection message
    | Error (Published_artifact_store.Missing as error)
    | Error (Published_artifact_store.Conflict _ as error) ->
      fail Tool_result.Workflow_rejection (Published_artifact_store.error_message error)
    | Error (Published_artifact_store.Unavailable _ as error) ->
      fail Tool_result.Runtime_failure (Published_artifact_store.public_error_message error)
    | Error (Published_artifact_store.Commit_uncertain { id; revision; message = _ } as error) ->
      let recovery = "Read this artifact revision before retrying publication; the write may have committed." in
      Keeper_tool_execution.failure_data ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Effect_outcome_unknown
        ~message:(Published_artifact_store.public_error_message error)
        (`Assoc (["error", `String "commit_uncertain";
                  "id", `String id; "revision", `Int revision;
                  "url", `String (Published_artifact.url ~revision id);
                  "recovery", `String recovery]
                 @ Published_artifact.public_link_fields ~public_base ~revision id))

let handle = handle_with_manifest
    ~persist_manifest:(Tool_bridge.attach_artifact_manifest ~projection:Tool_output.Inline_with_reference)

module For_testing = struct
  let handle_with_manifest = handle_with_manifest
end
