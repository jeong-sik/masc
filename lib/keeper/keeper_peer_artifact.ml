(* Peer binary handoff uses the workspace blob store, never peer host paths. *)
open Result.Syntax

let reference = Keeper_peer_artifact_ref.of_json

(* Every export is stored with this one media type, so a reference needs no
   copy of it: the sha256 alone finds the bytes. *)
let mime = "application/octet-stream"

type fetched = { blob : Tool_output.artifact_ref; content : string }

type fetch_error = Absent of Keeper_peer_artifact_ref.t | Unreadable of string

let fetch_error_to_string = function
  | Absent artifact ->
    Printf.sprintf "Exported artifact %s is absent"
      (Agent_core_sha256.to_hex (artifact :> Agent_core_sha256.t))
  | Unreadable detail -> detail

let fetch_error_class = function
  | Absent _ ->
    Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Absent
  | Unreadable _ ->
    Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Unreadable

let fetch ~config (artifact : Keeper_peer_artifact_ref.t) =
  let sha256 = (artifact :> Agent_core_sha256.t) in
  let* content = Tool_blob_store.fetch (Tool_blob_store.create ~base_path:config.Workspace.base_path)
      ~sha256 |> Result.map_error (fun error -> Unreadable (Tool_blob_store.fetch_error_to_string error)) in
  match content with
  | None -> Error (Absent artifact)
  | Some content ->
    Tool_output.make_artifact_ref ~sha256 ~bytes:(String.length content) ~preview:"" ~mime
    |> Result.map (fun blob -> { blob; content })
    |> Result.map_error (fun error -> Unreadable (Tool_output.make_error_to_string error))

let materialize ~base_path ~(artifact : Keeper_peer_artifact_ref.t) ~path ~fetch ~read ~write =
  let carried_data = function None -> [] | Some data -> ["write_result", data] in
  let persist_result ~blobs ~effect_disposition ~retained_artifacts result =
    let roots = blobs @ retained_artifacts
      @ Tool_output.normalized_artifact_refs_in_json (Tool_result.data result)
      @ (match Tool_result.metadata result with None -> []
         | Some metadata -> Tool_output.normalized_artifact_refs_in_json metadata) in
    let execution = match Tool_bridge.attach_artifact_manifest ~base_path result with
      | Ok manifested -> Keeper_tool_execution.of_tool_result
          ~failure_effect_disposition:effect_disposition manifested
      | Error error ->
        (* The old writer manifest describes a different payload. Keep its
           metadata as evidence, never as this failed publication's binding. *)
        Keeper_tool_execution.failure_data ~class_:Tool_result.Runtime_failure
          ~effect_disposition
          ~message:("Peer artifact result manifest could not be stored: " ^ error.message
                    ^ ". The recorded effect phase remains authoritative; do not blindly repeat the write.")
          (`Assoc (["result", Tool_result.data result;
                    "result_message", `String (Tool_result.message result)]
                   @ match Tool_result.metadata result with
                     | None -> [] | Some metadata -> ["producer_metadata", metadata]))
    in
    Keeper_tool_execution.with_retained_artifacts roots execution
  in
  let failure ~class_ ~blobs ?metadata ?write_result ?file_change_evidence ?(retained_artifacts = []) ~effect_disposition detail =
    Tool_result.make_err ~tool_name:"keeper_artifact_transfer" ~start_time:(Tool_timing.start ())
      ~class_ ~effect_disposition ?metadata
      ~data:(`Assoc (["path", `String path;
                "artifact", Keeper_peer_artifact_ref.to_json artifact] @ carried_data write_result
        @ (match file_change_evidence with
           | None -> []
           | Some evidence -> ["write_evidence", Keeper_file_change_evidence.to_yojson evidence])))
      detail
    |> persist_result ~blobs ~effect_disposition ~retained_artifacts
  in
  match fetch () with
  | Error error ->
    failure ~class_:(fetch_error_class error) ~blobs:[] ~effect_disposition:Tool_result.Proven_pre_effect
      (fetch_error_to_string error)
  | Ok { blob; content = expected } ->
    (* From here on every result this call builds, and a verified writer
       success, keeps the fetched blob in this call's ledger row: the call
       names it by sha256 alone, which the blob GC does not count. *)
    let blobs = [ blob ] in
    (* Read one byte past the expected length: a matching prefix is not proof
       that the recipient has exactly this artifact. The fetched string
       bounds the allocation. *)
    let observe () = read ~max_bytes:(String.length expected + 1) in
    let receipt ?metadata ?write_result ?(retained_artifacts = []) ~recovered () =
      Tool_result.make_ok ~tool_name:"keeper_artifact_transfer" ~start_time:(Tool_timing.start ()) ?metadata
        ~data:(`Assoc (["ok", `Bool true; "path", `String path;
                 "mode", `String "overwrite"; "bytes", `Int (String.length expected);
                 "write_attempted", `Bool recovered;
                 "verified", `Bool true; "recovered", `Bool recovered;
                 "artifact", Keeper_peer_artifact_ref.to_json artifact] @ carried_data write_result)) ()
      |> persist_result ~blobs ~retained_artifacts
        ~effect_disposition:(if recovered then Tool_result.Proven_post_effect else Tool_result.Proven_pre_effect)
    in
    let after_write result =
      match result.Keeper_tool_execution.disposition with
      | Tool_result.Deferred _
      | Tool_result.Failed (Tool_result.Policy_rejection | Tool_result.Workflow_rejection
                         | Tool_result.Dependency_unavailable | Tool_result.Operator_cancelled) -> result
      | Tool_result.Failed Tool_result.Runtime_failure ->
        (match result.failure_effect_disposition with
         | Tool_result.Proven_pre_effect -> result
         | Tool_result.Effect_outcome_unknown | Tool_result.Proven_post_effect ->
           (match observe () with
            | Ok actual when String.equal actual expected ->
              receipt ?metadata:result.metadata ?write_result:result.data ~retained_artifacts:result.retained_artifacts
                ~recovered:true ()
            | Ok _ | Error _ -> result))
      | Tool_result.Completed () ->
        (match observe () with
         | Ok actual when String.equal actual expected ->
           Keeper_tool_execution.with_retained_artifacts (blobs @ result.retained_artifacts) result
         | Ok _ ->
           failure ~class_:Tool_result.Runtime_failure ~blobs ?metadata:result.metadata ?write_result:result.data ~retained_artifacts:result.retained_artifacts
             ?file_change_evidence:result.file_change_evidence
             ~effect_disposition:Tool_result.Proven_post_effect
             "Artifact write completed, but recipient bytes differ. Inspect the recipient; do not blindly repeat the write."
         | Error error ->
           failure ~class_:Tool_result.Runtime_failure ~blobs ?metadata:result.metadata ?write_result:result.data ~retained_artifacts:result.retained_artifacts
             ?file_change_evidence:result.file_change_evidence
             ~effect_disposition:Tool_result.Proven_post_effect
             ("Artifact write completed, but recipient verification failed: "
              ^ Keeper_sandbox_read_backend.read_error_to_string error))
    in
    match observe () with
    | Ok actual when String.equal actual expected -> receipt ~recovered:false ()
    | Ok _ | Error (Keeper_sandbox_read_backend.Missing_file _) -> after_write (write blob)
    | Error (Keeper_sandbox_read_backend.Not_a_file detail
            | Keeper_sandbox_read_backend.Read_refused detail) ->
      Keeper_tool_execution.failure ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect detail
      |> Keeper_tool_execution.with_retained_artifacts blobs
    | Error (Keeper_sandbox_read_backend.Read_failed detail) ->
      failure ~class_:Tool_result.Runtime_failure ~blobs ~effect_disposition:Tool_result.Proven_pre_effect detail

(* MASC does not know where a sandbox file came from: the Keeper may have
   written it, copied it from a share or fetched it. So it is kept as a
   capture, which only a post that names it carries out, and it stays pinned
   to this Keeper alone until such a post promotes it. A format the store
   cannot read, such as an archive, is kept as a download; [put_opaque] still
   refuses active markup. *)
let attach ~base_path ~keeper ~name bytes =
  let store = Attachment_store.create ~base_path in
  let origin = Attachment_store.Tool_capture in
  let retention = Attachment_store.Ephemeral { keeper } in
  let stored =
    match Attachment_store.put ~filename:name ~origin ~created_by:keeper ~retention store ~bytes with
    | Ok meta -> Ok meta
    | Error (Attachment_store.Unsupported_or_unknown_format _) ->
      Attachment_store.put_opaque ~filename:name ~origin ~created_by:keeper ~retention store ~bytes
    | Error
        (( Attachment_store.Empty_payload | Payload_too_large _ | Forbidden_mime _ | Mime_mismatch _
         | Encrypted_document _ | Stored_format_conflict | Invalid_keeper_name _ | Store_io_failed _ ) as error) ->
      Error error
  in
  match stored with
  | Ok meta ->
    Keeper_tool_execution.success_data (Attachment_store.meta_to_wire_json meta)
    |> Keeper_tool_execution.with_made_attachments [ meta ]
  | Error error ->
    let class_ =
      match error with
      | Attachment_store.Payload_too_large _ | Forbidden_mime _ -> Tool_result.Policy_rejection
      | Empty_payload | Unsupported_or_unknown_format _ | Stored_format_conflict | Mime_mismatch _ | Encrypted_document _ ->
        Tool_result.Workflow_rejection
      | Invalid_keeper_name _ | Store_io_failed _ -> Tool_result.Runtime_failure
    in
    let effect_disposition =
      match error with
      | Attachment_store.Store_io_failed _ -> Tool_result.Effect_outcome_unknown
      | Payload_too_large _ | Forbidden_mime _ | Empty_payload | Unsupported_or_unknown_format _
      | Mime_mismatch _ | Stored_format_conflict | Encrypted_document _ | Invalid_keeper_name _ ->
        Tool_result.Proven_pre_effect
    in
    Keeper_tool_execution.failure ~class_ ~effect_disposition
      (Attachment_store.put_error_to_string error)

let handle ~config ~meta ~turn_sandbox_factory ~write ~args =
  let fail class_ detail = Keeper_tool_execution.failure ~class_ detail in
  (* A complete binary transfer reads one byte past the configured ceiling. *)
  let ceiling = Env_config_keeper.KeeperPeerArtifact.max_bytes () in
  let read_sandbox path = Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?turn_sandbox_factory
      ~config ~meta ~path ~max_bytes:(ceiling + 1) () in
  let base_path = config.Workspace.base_path and keeper = meta.Keeper_meta_contract.name in
  let uid = meta.keeper_id in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let audit_shared ~storage ~directory ~direction ?name ?sandbox_path ?bytes ?sha256 ?write_status ~outcome () =
    let fields =
      [ "storage", `String storage
      ; "directory", `String (String.concat "/" directory)
      ; "direction", `String direction
      ]
      @ (match name with Some n -> [ "name", `String n ] | None -> [])
      @ (match sandbox_path with Some p -> [ "sandbox_path", `String p ] | None -> [])
      @ (match bytes with Some b -> [ "bytes", `Int b ] | None -> [])
      @ (match sha256 with Some s -> [ "sha256", `String s ] | None -> [])
      @ (match write_status with Some w -> [ "write_status", `String w ] | None -> [])
    in
    try
      Audit_log.log_action config ~agent_id:keeper ~trace_id
        ~action:Audit_log.(Shared_storage Transfer)
        ~details:(`Assoc fields) ~outcome ()
    with
    | Eio.Cancel.Cancelled _ as exn ->
        let bt = Printexc.get_raw_backtrace () in
        Printexc.raise_with_backtrace exn bt
    | exn ->
        Log.Keeper.warn "shared storage transfer audit write failed keeper=%s storage=%s: %s"
          keeper storage (Printexc.to_string exn)
  in
  let with_host ?(on_error = fun _ -> ()) folder access run =
    let result =
      let* room = Keeper_host_exchange.select ~base_path ~keeper ~uid ~access folder in
      run room in
    match result with
    | Ok execution -> execution
    | Error reason ->
        on_error reason;
        let class_, effect_disposition =
          match reason with
          | Keeper_host_exchange.Publication_incomplete ->
              Tool_result.Runtime_failure, Tool_result.Proven_post_effect
          | Publication_uncertain -> Runtime_failure, Effect_outcome_unknown
          | Storage_error Denied -> Policy_rejection, Proven_pre_effect
          | Storage_error (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                          | Change_unconfirmed | Folder_unavailable | Registration_changed | Keeper_changed)
          | Invalid_name | Unavailable | Unsupported_file | Too_large | Different_file ->
              Workflow_rejection, Proven_pre_effect
        in
        Keeper_tool_execution.failure ~class_ ~effect_disposition (Keeper_host_exchange.error_message reason) in
  let describe (entry : Keeper_host_exchange.entry) =
    `Assoc ["name", `String entry.name; "bytes", `Int entry.bytes; "sha256", `String entry.sha256] in
  match Keeper_peer_artifact_request.of_json args with
  | Error detail -> fail Tool_result.Policy_rejection detail
  | Ok Storage_list ->
      (match Keeper_storage.visible ~base_path ~keeper ~uid with
       | Error reason -> fail Tool_result.Workflow_rejection (Keeper_storage.error_message reason)
       | Ok folders ->
           let describe (name, access) =
             `Assoc ["name", `String name; "access", `String (Keeper_storage.access_name access)]
           in
           Keeper_tool_execution.success_data (`Assoc ["storages", `List (List.map describe folders)]))
  | Ok (Host_list folder) ->
      let on_error reason =
        match folder, reason with
        | Keeper_host_exchange.Shared { storage; directory },
          Keeper_host_exchange.Storage_error Keeper_storage.Denied ->
            audit_shared ~storage ~directory ~direction:"storage_files"
              ~outcome:(Audit_log.Failure "not_allowed") ()
        | Keeper_host_exchange.Private, _
        | Keeper_host_exchange.Shared _,
          (Keeper_host_exchange.Invalid_name | Unavailable | Unsupported_file
          | Too_large | Different_file | Publication_incomplete | Publication_uncertain
          | Storage_error (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                          | Change_unconfirmed | Registration_changed | Keeper_changed
                          | Folder_unavailable)) -> ()
      in
      with_host ~on_error folder Read (fun room ->
      let* listing = Keeper_host_exchange.incoming room ~max_bytes:ceiling in
      let files = List.map (fun (name, bytes) ->
        `Assoc ["name", `String name; "bytes", `Int bytes]) listing.files in
      let names xs = `List (List.map (fun name -> `String name) xs) in
      let fields = ["files", `List files; "unavailable", names listing.unavailable] in
      let fields = match folder with
        | Private -> fields
        | Shared _ -> ("directories", names listing.directories) :: fields in
      Ok (Keeper_tool_execution.success_data (`Assoc fields)))
  | Ok (To_host { folder; path; name }) ->
      let log_to ?bytes ?sha256 outcome =
        match folder with
        | Keeper_host_exchange.Private -> ()
        | Keeper_host_exchange.Shared { storage; directory } ->
            audit_shared ~storage ~directory ~direction:"to_storage" ~name
              ~sandbox_path:path ?bytes ?sha256 ~outcome ()
      in
      let on_error reason =
        log_to (Audit_log.Failure (Keeper_host_exchange.error_code reason))
      in
      with_host ~on_error folder Read_write (fun room ->
      match read_sandbox path with
      | Error (Keeper_sandbox_read_backend.Missing_file detail) ->
        log_to (Audit_log.Failure "sandbox_missing_file");
        Ok (fail Tool_result.Workflow_rejection detail)
      | Error (Keeper_sandbox_read_backend.Not_a_file detail) ->
        log_to (Audit_log.Failure "sandbox_not_a_file");
        Ok (fail Tool_result.Workflow_rejection detail)
      | Error (Keeper_sandbox_read_backend.Read_refused detail) ->
        log_to (Audit_log.Failure "sandbox_read_refused");
        Ok (fail Tool_result.Workflow_rejection detail)
      | Error (Read_failed detail) ->
        log_to (Audit_log.Failure "sandbox_read_failed");
        Ok (fail Tool_result.Runtime_failure detail)
      | Ok bytes when String.length bytes > ceiling -> Error Keeper_host_exchange.Too_large
      | Ok content ->
        let* entry = Keeper_host_exchange.send room ~name ~content in
        log_to ~bytes:entry.bytes ~sha256:entry.sha256 Audit_log.Success;
        Ok (Keeper_tool_execution.success_data (describe entry)))
  | Ok (From_host { folder; path; name; digest }) ->
      let log_from ?bytes ?sha256 ?write_status outcome =
        match folder with
        | Keeper_host_exchange.Private -> ()
        | Keeper_host_exchange.Shared { storage; directory } ->
            audit_shared ~storage ~directory ~direction:"from_storage" ~name
              ~sandbox_path:path ?bytes ?sha256 ?write_status ~outcome ()
      in
      let on_error reason =
        log_from (Audit_log.Failure (Keeper_host_exchange.error_code reason))
      in
      with_host ~on_error folder Read (fun room ->
      let* content = Keeper_host_exchange.receive room ~name ~max_bytes:ceiling in
      let actual = Agent_core_sha256.digest_string content in
      let observed = Agent_core_sha256.to_hex actual in
      if Option.for_all (fun (digest : Keeper_peer_artifact_ref.t) ->
          Agent_core_sha256.equal actual (digest :> Agent_core_sha256.t)) digest then (
        let exec = write (`Assoc ["mode", `String "overwrite"; "path", `String path; "content", `String content]) in
        let write_status, outcome =
          match exec.Keeper_tool_execution.disposition with
          | Tool_result.Completed () -> "completed", Audit_log.Success
          | Tool_result.Deferred _ -> "deferred", Audit_log.Failure "sandbox_write_deferred"
          | Tool_result.Failed _ -> "failed", Audit_log.Failure "sandbox_write_failed"
        in
        log_from ~bytes:(String.length content) ~sha256:observed ~write_status outcome;
        Ok exec)
      else (
        log_from ~bytes:(String.length content) ~sha256:observed (Audit_log.Failure "sha256_mismatch");
        Ok (fail Tool_result.Workflow_rejection "The host file does not match the supplied sha256.")))
  | Ok (Keeper_peer_artifact_request.Export { path }) ->
    (match read_sandbox path with
     | Error (Keeper_sandbox_read_backend.Missing_file detail)
     | Error (Keeper_sandbox_read_backend.Not_a_file detail) ->
       fail Tool_result.Workflow_rejection detail
     | Error (Keeper_sandbox_read_backend.Read_refused detail) ->
       fail Tool_result.Workflow_rejection detail
     | Error (Keeper_sandbox_read_backend.Read_failed detail) ->
       fail Tool_result.Runtime_failure detail
     | Ok bytes when String.length bytes > ceiling ->
       fail Tool_result.Policy_rejection
         (Printf.sprintf
            "Exported artifact is larger than %d bytes; export a smaller file \
             or raise peer_artifact.max_bytes in runtime.toml"
            ceiling)
     | Ok bytes ->
       (try
          let blob = Tool_blob_store.put_durable
              (Tool_blob_store.create ~base_path:config.Workspace.base_path) ~bytes ~mime in
          (* The result names the blob by sha256 alone, which the blob GC does
             not count as a reference. This call's ledger row keeps it alive
             through the retained artifact for as long as the ledger keeps the
             row (the operator retention window). *)
          Tool_result.make_ok ~tool_name:"keeper_artifact_transfer" ~start_time:(Tool_timing.start ())
            ~data:(`Assoc ["artifact", Keeper_peer_artifact_ref.(to_json (of_blob blob))]) ()
          |> Keeper_tool_execution.of_tool_result
          |> Keeper_tool_execution.with_retained_artifacts [ blob ]
        with Sys_error detail -> fail Tool_result.Runtime_failure detail))
  | Ok (Keeper_peer_artifact_request.Attach { path; name }) ->
    (* One attached file must fit both the store's largest per-kind limit and
       the Keeper's whole temporary budget: a bigger one would push out every
       other unposted file and then be pushed out by the next. The read stops
       one byte past that; the peer-artifact ceiling is for exports. *)
    let limit =
      Int.min
        (Int.max (Attachment_store.max_bytes ()) (Attachment_store.max_video_bytes ()))
        Attachment_store.default_ephemeral_max_bytes
    in
    (match
       Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?turn_sandbox_factory
         ~config ~meta ~path ~max_bytes:(limit + 1) ()
     with
     | Error (Keeper_sandbox_read_backend.Missing_file detail)
     | Error (Keeper_sandbox_read_backend.Not_a_file detail)
     | Error (Keeper_sandbox_read_backend.Read_refused detail) ->
       fail Tool_result.Workflow_rejection detail
     | Error (Keeper_sandbox_read_backend.Read_failed detail) ->
       fail Tool_result.Runtime_failure detail
     | Ok bytes when String.length bytes > limit ->
       Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Printf.sprintf
            "The file is larger than %d bytes, the most one Keeper can hold \
             unposted; nothing was stored"
            limit)
     | Ok bytes ->
       (* The text of a post is redacted, so a text file it carries is too. The
          file can be as large as [limit], so a worker scans it, with the copy of
          the patterns that belongs to its domain. *)
       let redaction =
         Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name:keeper
       in
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         Keeper_chat_store_redaction.text_file_bytes
           (Keeper_secret_redaction.copy_for_current_domain redaction)
           bytes)
       |> attach ~base_path ~keeper ~name)
  | Ok (Keeper_peer_artifact_request.Materialize { path; artifact }) ->
    materialize ~base_path:config.Workspace.base_path ~artifact ~path ~fetch:(fun () -> fetch ~config artifact)
      ~read:(fun ~max_bytes ->
        Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?turn_sandbox_factory
          ~config ~meta ~path ~max_bytes ())
      ~write:(fun blob ->
        write (`Assoc ["path", `String path; "mode", `String "overwrite";
                      "content_artifact", Tool_output.normalized_artifact_ref_to_json blob]))
