open Result.Syntax

module Draft = Artifact_draft
module Discussion = Artifact_discussion
module Artifacts = Published_artifact_store

module Block_id_map = Map.Make (struct
    type t = Draft_block.Block_id.t
    let compare = Draft_block.Block_id.compare
  end)

let dirname = "artifact_drafts"

let root ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname

let path ~base_path artifact_id =
  Filename.concat (root ~base_path) (artifact_id ^ ".json")

let file_exists_safe p =
  try Sys.file_exists p with Sys_error _ -> false

let is_known_keeper ~base_path name =
  let raw = Keeper_id.Keeper_name.to_string name in
  if Keeper_registry.is_registered ~base_path raw then true
  else
    let cfg =
      Filename.concat
        (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
        (raw ^ ".toml")
    in
    let runtime =
      Filename.concat
        (Common.keepers_runtime_dir_of_base ~base_path)
        (raw ^ ".json")
    in
    file_exists_safe cfg || file_exists_safe runtime

type store_unavailable =
  | Fs_read of Fs_compat.owned_regular_file_read_error
  | Journal_admission of
      { role : Fs_compat.owned_private_jsonl_role
      ; error : Fs_compat.owned_regular_file_read_error
      }
  | Journal_tx of Fs_compat.private_jsonl_transaction_error
  | Attachment_read of Attachment_store.get_error
  | Journal_undecodable of string
  | Store_io of string

let journal_admission_message = "shared draft path is not an owned regular file"

let store_unavailable_to_string = function
  | Fs_read err -> Fs_compat.owned_regular_file_read_error_to_string err
  | Journal_admission _ -> journal_admission_message
  | Journal_tx err -> Fs_compat.private_jsonl_transaction_error_to_string err
  | Attachment_read err -> Attachment_store.get_error_to_string err
  | Journal_undecodable reason -> "shared draft journal is undecodable: " ^ reason
  | Store_io msg -> msg

type open_error =
  | Open_invalid of string
  | Html_publication
  | Open_publication_moved of { latest : int }
  | Unsupported_markdown of
      { line : int
      ; structure : Draft_block_markdown.unsupported_structure
      }
  | Open_parse_error of Draft_block_markdown.parse_error
  | Open_artifact_error of Artifacts.error
  | Open_unavailable of store_unavailable
  | Open_commit_uncertain

let open_error_message = function
  | Open_invalid msg -> msg
  | Html_publication ->
    "HTML publications are read-only and cannot be opened as a block draft"
  | Open_publication_moved { latest } ->
    Printf.sprintf
      "artifact publication moved to revision %d; open the latest revision instead"
      latest
  | Unsupported_markdown { line; structure } ->
    Printf.sprintf "line %d: unsupported markdown structure (%s)" line
      (Draft_block_markdown.unsupported_structure_to_string structure)
  | Open_parse_error err ->
    (match err with
     | Draft_block_markdown.Invalid_body { line; error } ->
       Printf.sprintf "line %d: %s" line
         (Draft_block.body_error_to_string error)
     | Draft_block_markdown.Invalid_utf8 ->
       "published markdown is not valid UTF-8"
     | Draft_block_markdown.Unsupported_markdown { line; structure } ->
       Printf.sprintf "line %d: unsupported markdown structure (%s)" line
         (Draft_block_markdown.unsupported_structure_to_string structure))
  | Open_artifact_error err -> Artifacts.error_message err
  | Open_unavailable err -> store_unavailable_to_string err
  | Open_commit_uncertain ->
    "draft creation may have committed; read the current draft before retrying"

type read_error =
  | Read_invalid of string
  | Read_missing
  | Read_generation_changed of Draft.target
  | Read_unavailable of store_unavailable

let read_error_message = function
  | Read_invalid msg -> msg
  | Read_missing -> "shared draft not found"
  | Read_generation_changed _ ->
    "shared draft generation changed; reopen the document"
  | Read_unavailable err -> store_unavailable_to_string err

type thread_view =
  { thread : Discussion.thread
  ; anchor_state : Discussion.anchor_state
  }

type full_view =
  { draft : Draft.t
  ; blocks : Draft.block list
  ; content : string
  ; threads : thread_view list
  }

type delta_view =
  { target : Draft.target
  ; base_publication : int
  ; base_sha256 : string
  ; delta : Draft.delta
  ; threads : thread_view list
  ; exports : Draft.export_record list
  }

type read_view =
  | Full of full_view
  | Delta of delta_view

type discuss_error =
  | Discuss_invalid of string
  | Discuss_missing
  | Discuss_generation_changed of Draft.target
  | Discuss_conflict of string
  | Discuss_proposal_parse_error of Draft_block_markdown.parse_error
  | Discuss_anchor_unavailable of Discussion.anchor_state
  | Discuss_unavailable of store_unavailable
  | Discuss_commit_uncertain

let anchor_state_message = function
  | Discussion.Anchored _ -> "anchor resolved"
  | Discussion.Anchor_lost ->
    "quoted text is no longer present in the target block"
  | Discussion.Anchor_ambiguous count ->
    Printf.sprintf "quoted text matches %d places in the target block" count
  | Discussion.Block_gone -> "target block was deleted"

let discuss_error_message = function
  | Discuss_invalid msg | Discuss_conflict msg -> msg
  | Discuss_proposal_parse_error err ->
    "accepted proposal produced invalid markdown: "
    ^ Draft_block_markdown.parse_error_to_string err
  | Discuss_missing -> "shared draft not found"
  | Discuss_generation_changed _ ->
    "shared draft generation changed; reopen the document"
  | Discuss_anchor_unavailable state -> anchor_state_message state
  | Discuss_unavailable err -> store_unavailable_to_string err
  | Discuss_commit_uncertain ->
    "discussion command may have committed; read the current draft before retrying"

type discuss_result =
  { view : full_view
  ; event : Discussion.event
  ; replayed : bool
  }

type mention_delivery_unavailable =
  | Broadcast_error of Workspace_broadcast.broadcast_error
  | Lookup_failed of string

type mention_delivery_status =
  | Delivered of Workspace_broadcast.mention_delivery
  | Delivery_not_recorded
  | Delivery_status_unavailable of mention_delivery_unavailable

let mention_delivery_status_to_json = function
  | Delivered md -> Workspace_broadcast.mention_delivery_to_yojson md
  | Delivery_not_recorded ->
    `Assoc
      [ "kind", `String "not_recorded"
      ; "reason", `String "no delivery record found"
      ]
  | Delivery_status_unavailable _ ->
    `Assoc
      [ "kind", `String "lookup_unavailable"
      ; "reason", `String "Mention delivery status is unavailable."
      ]

let format_comment_mention_body ~artifact_id ~thread_id ~block_id ~body_text =
  Printf.sprintf "[artifact:%s thread:%s block:%s] %s"
    artifact_id thread_id (Draft_block.Block_id.to_string block_id) body_text

let dispatch_discussion_mentions ~config ~artifact_id ~(threads : thread_view list) ~event =
  match event with
  | Discussion.Answered _ -> []
  | Discussion.Command { request; actor; mentions; at = _; applied_revision = _ } ->
    if mentions = [] then []
    else
      let target_meta =
        match request.command with
        | Discussion.Comment { anchor; body; proposal = _ } ->
          Some (request.id, anchor.block, Draft_block.inline_to_string body)
        | Discussion.Reply { thread_id; body } ->
          List.find_opt
            (fun (tv : thread_view) -> String.equal tv.thread.id thread_id)
            threads
          |> Option.map (fun (tv : thread_view) ->
            thread_id, tv.thread.anchor.block, Draft_block.inline_to_string body)
        | Discussion.Resolve _
        | Discussion.Reopen _
        | Discussion.Accept _
        | Discussion.Reject _ -> None
      in
      (match target_meta with
       | None -> []
       | Some (thread_id, block_id, body_text) ->
         let content =
           format_comment_mention_body ~artifact_id ~thread_id ~block_id ~body_text
         in
         let recipients =
           List.map
             (fun (m : Discussion.mention_receipt) ->
                { Workspace_broadcast.keeper = m.keeper
                ; request_id = m.request_id
                })
             mentions
         in
         let deliveries =
           Workspace_broadcast.broadcast_to_keepers config
             ~from_agent:actor ~content ~recipients
         in
         List.map
           (fun (d : Workspace_broadcast.keeper_delivery) ->
              let receipt =
                { Discussion.keeper = d.keeper; request_id = d.request_id }
              in
              let status =
                match d.result with
                | Ok bd -> Delivered bd.mention_delivery
                | Error err ->
                  Delivery_status_unavailable (Broadcast_error err)
              in
              receipt, status)
           deliveries)

let lookup_mention_statuses ~config ~artifact_id ~(threads : thread_view list) =
  let lookup_one ~thread_id ~block_id ~from_agent ~body_text (m : Discussion.mention_receipt) =
    let content =
      format_comment_mention_body ~artifact_id ~thread_id ~block_id ~body_text
    in
    let status =
      match
        Workspace_broadcast.find_broadcast ~recipient:m.keeper
          ~request_id:m.request_id config ~from_agent ~content
      with
      | Ok (Some d) -> Delivered d.mention_delivery
      | Ok None -> Delivery_not_recorded
      | Error err -> Delivery_status_unavailable (Broadcast_error err)
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn ->
        Delivery_status_unavailable (Lookup_failed (Printexc.to_string exn))
    in
    m.request_id, mention_delivery_status_to_json status
  in
  List.concat_map
    (fun (tv : thread_view) ->
       let t = tv.thread in
       let block_id = t.anchor.block in
       let comment_statuses =
         List.map
           (lookup_one ~thread_id:t.id ~block_id ~from_agent:t.author
              ~body_text:(Draft_block.inline_to_string t.body))
           t.mentions
       in
       let reply_statuses =
         List.concat_map
           (fun (r : Discussion.reply) ->
              List.map
                (lookup_one ~thread_id:t.id ~block_id ~from_agent:r.actor
                   ~body_text:(Draft_block.inline_to_string r.body))
                r.mentions)
           t.replies
       in
       comment_statuses @ reply_statuses)
    threads

type publish_result =
  | Published of
      { publication : Published_artifact.revision
      ; draft : Draft.t
      ; already_current : bool
      }
  | Publication_moved of { latest : int }
  | Base_uncertain of { publication : int }
  | Publish_invalid of string
  | Publish_missing
  | Publish_generation_changed of Draft.target
  | Publish_artifact_error of Artifacts.error
  | Publish_unavailable of store_unavailable

let valid_actor actor =
  if String.trim actor <> "" && String.is_valid_utf_8 actor then Ok ()
  else Error "actor must be nonblank UTF-8"

let protect_io ~unavailable f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error msg -> Error (unavailable (Store_io msg))
  | Unix.Unix_error (err, op, _) ->
    Error (unavailable (Store_io (op ^ ": " ^ Unix.error_message err)))

let directory ~base_path =
  Fs_compat.read_owned_directory_if_present
    ~owner_uid:(Unix.geteuid ())
    ~ownership_root:base_path
    (root ~base_path)
  |> Result.map_error (fun err -> Fs_read err)

let prepare ~base_path =
  let* _ = directory ~base_path in
  let* _ =
    Keeper_fs_durable_directory.ensure
      ~before_prepare:(fun () -> ())
      ~before_directory_fsync:(fun _ -> ())
      ~ownership_root:base_path
      (root ~base_path)
    |> Result.map_error (fun _ ->
      Store_io "shared draft directory could not be prepared")
  in
  let* _ = directory ~base_path in
  Ok ()

let load_history ~base_path artifact_id =
  let file = path ~base_path artifact_id in
  let* read =
    Fs_compat.read_owned_private_jsonl_durable_locked_result
      ~owner_uid:(Unix.geteuid ())
      ~ownership_root:base_path
      ~permissions:Fs_compat.Owned_regular
      file
      ~after:None
    |> Result.map_error (function
      | Fs_compat.Owned_admission_failed { role; error } ->
        Journal_admission { role; error }
      | Owned_private_permissions_required _ ->
        Store_io journal_admission_message
      | Owned_transaction_failed err ->
        Journal_tx err)
  in
  let snapshot = Fs_compat.snapshot_of_read read in
  if Fs_compat.Private_jsonl_cursor.is_missing snapshot.cursor then
    Ok (snapshot, None)
  else
    (* A journal that exists but does not decode is stored state this build
       cannot read (a pre-v3 draft, or a damaged line), not a storage outage:
       retrying never changes it. The reason may quote stored content, so it
       goes to the server log and stays out of public replies. *)
    let undecodable reason =
      Log.Misc.warn "shared draft %s journal is undecodable: %s" artifact_id
        reason;
      Error (Journal_undecodable reason)
    in
    match Draft.fold_jsonl read.bytes with
    | Error reason -> undecodable reason
    | Ok history ->
      let cur = Draft.current history in
      if String.equal cur.target.artifact_id artifact_id then
        Ok (snapshot, Some history)
      else undecodable "draft filename identity mismatch"

type append_outcome =
  | Appended
  | Retry
  | Uncertain
  | Failed of Fs_compat.private_jsonl_transaction_error

let rec classify_append_error = function
  | Fs_compat.Cursor_mismatch _ | Transaction_content_changed _ -> Retry
  | Rewrite_published_durability_unknown _ -> Uncertain
  | Transaction_append_failed { rollback_failures = _ :: _; _ } -> Uncertain
  | Transaction_append_failed { rollback_failures = []; _ } as err ->
    Failed err
  | Transaction_settlement_failed
      { primary = Transaction_succeeded (Snapshot_succeeded _); _ } ->
    Uncertain
  | (Transaction_settlement_failed
       { primary = Transaction_failed inner; _ } as settlement) ->
    (match classify_append_error inner with
     | Uncertain -> Uncertain
     | Appended | Retry | Failed _ -> Failed settlement)
  | (Transaction_settlement_failed
       { primary =
           Transaction_succeeded
             (Read_succeeded _ | Cursor_succeeded _ | Cursor_precondition_succeeded _)
       ; _
       }
    | Stable_lock_contended _
    | Unexpected_stable_lock_permissions _
    | Invalid_stable_lock_state _
    | Unexpected_transaction_file_kind _
    | Ambiguous_transaction_file_identity _
    | Transaction_path_binding_changed _
    | Incomplete_transaction_tail _
    | Invalid_transaction_suffix
    | Private_jsonl_operation_failed _
    | Rewrite_stage_failed _) as err ->
    Failed err

let notify_draft_written ~base_path ~artifact_id =
  Dashboard_observation_commit.written
    ~base_path
    ~scope:(`Artifact artifact_id)
    `Artifact_draft

let append_entry ~base_path ~artifact_id ~(snapshot : Fs_compat.private_jsonl_snapshot) entry =
  let line = Draft.entry_to_jsonl_line entry in
  match
    Fs_compat.append_private_jsonl_durable_locked_at_snapshot_result
      (path ~base_path artifact_id)
      ~expected:snapshot
      line
  with
  | Ok _ ->
    notify_draft_written ~base_path ~artifact_id;
    Appended
  | Error err ->
    let outcome = classify_append_error err in
    (match outcome with
     | Uncertain -> notify_draft_written ~base_path ~artifact_id
     | Appended | Retry | Failed _ -> ());
    outcome

let block_source_map (draft : Draft.t) =
  List.fold_left
    (fun acc (b : Draft.block) ->
       Block_id_map.add b.id (Draft_block_markdown.render_body b.body) acc)
    Block_id_map.empty draft.blocks

let project_threads (draft : Draft.t) =
  let* threads = Discussion.threads draft.discussion in
  let sources = block_source_map draft in
  Ok
    (List.map
       (fun (thread : Discussion.thread) ->
          let block_source = Block_id_map.find_opt thread.anchor.block sources in
          let anchor_state =
            Discussion.resolve_anchor ~block_source thread.anchor
          in
          { thread; anchor_state })
       threads)

let build_full_view ?blocks (draft : Draft.t) =
  let* content = Draft.render_markdown draft in
  let* threads = project_threads draft in
  let selected =
    match blocks with
    | None -> draft.blocks
    | Some wanted ->
      List.filter
        (fun (b : Draft.block) ->
           List.exists (Draft_block.Block_id.equal b.id) wanted)
        draft.blocks
  in
  Ok { draft; blocks = selected; content; threads }

let check_body_size ?(max_bytes = Tool_blob_store.max_served_bytes) content =
  if String.length content > max_bytes then
    Error (Draft.save_unavailable_message Draft.Body_too_large)
  else Ok ()

let open_draft ?is_keeper ~base_path ~actor ~artifact_id ~revision () =
  protect_io ~unavailable:(fun m -> Open_unavailable m) (fun () ->
    let* () =
      valid_actor actor |> Result.map_error (fun m -> Open_invalid m)
    in
    let* () =
      if Published_artifact.valid_id artifact_id then Ok ()
      else Error (Open_invalid Published_artifact.invalid_id_message)
    in
    let* () =
      if revision >= 1 then Ok ()
      else Error (Open_invalid "revision must be a positive integer")
    in
    let* art, base, content =
      Artifacts.read ~base_path ~id:artifact_id ~revision:(Some revision)
      |> Result.map_error (fun e -> Open_artifact_error e)
    in
    let* () =
      match base.Published_artifact.format with
      | Published_artifact.Html -> Error Html_publication
      | Published_artifact.Markdown -> Ok ()
    in
    let latest_rev_of (artifact : Published_artifact.t) fallback =
      List.fold_left
        (fun best (r : Published_artifact.revision) -> max best r.revision)
        fallback artifact.revisions
    in
    let* existing_dir =
      directory ~base_path |> Result.map_error (fun m -> Open_unavailable m)
    in
    let* existing_before_prepare =
      match existing_dir with
      | None -> Ok None
      | Some _ ->
        let* _, existing =
          load_history ~base_path artifact_id
          |> Result.map_error (fun m -> Open_unavailable m)
        in
        Ok existing
    in
    match existing_before_prepare with
    | Some history ->
      build_full_view (Draft.current history)
      |> Result.map_error (fun m -> Open_unavailable (Store_io m))
    | None ->
      let initial_latest = latest_rev_of art base.revision in
      let* () =
        if base.revision = initial_latest then Ok ()
        else Error (Open_publication_moved { latest = initial_latest })
      in
      let* () =
        prepare ~base_path |> Result.map_error (fun m -> Open_unavailable m)
      in
      let keeper_pred =
        match is_keeper with
        | Some pred -> pred
        | None -> is_known_keeper ~base_path
      in
      let rec attempt () =
        let* snapshot, existing =
          load_history ~base_path artifact_id
          |> Result.map_error (fun m -> Open_unavailable m)
        in
        match existing with
        | Some history ->
          build_full_view (Draft.current history)
          |> Result.map_error (fun m -> Open_unavailable (Store_io m))
        | None ->
          let* latest_art, latest_pub, _ =
            Artifacts.read ~base_path ~id:artifact_id ~revision:None
            |> Result.map_error (fun e -> Open_artifact_error e)
          in
          let current_latest = latest_rev_of latest_art latest_pub.revision in
          if base.revision <> current_latest then
            Error (Open_publication_moved { latest = current_latest })
          else
            let* nodes =
              Draft_block_markdown.parse ~is_keeper:keeper_pred content
              |> Result.map_error (function
                | Draft_block_markdown.Unsupported_markdown { line; structure } ->
                  Unsupported_markdown { line; structure }
                | (Draft_block_markdown.Invalid_body _
                  | Draft_block_markdown.Invalid_utf8) as err ->
                  Open_parse_error err)
            in
            let at = Types_core.now_iso () in
            let blocks = Draft.blocks_of_doc_nodes ~actor ~at nodes in
            let target = { Draft.artifact_id; generation = Random_id.uuid_v7 () } in
            let* entry, history =
              Draft.open_entry ~target ~base_publication:base.revision
                ~base_sha256:base.body.sha256 ~blocks ~actor ~at
              |> Result.map_error (fun m -> Open_invalid m)
            in
            let* view =
              build_full_view (Draft.current history)
              |> Result.map_error (fun m -> Open_unavailable (Store_io m))
            in
            let* () =
              check_body_size view.content
              |> Result.map_error (fun m -> Open_invalid m)
            in
            (match append_entry ~base_path ~artifact_id ~snapshot entry with
             | Appended -> Ok view
             | Retry -> attempt ()
             | Uncertain -> Error Open_commit_uncertain
             | Failed err -> Error (Open_unavailable (Journal_tx err)))
      in
      attempt ())

let read
    ?require_generation
    ?since_generation
    ?since
    ?blocks
    ~base_path
    ~artifact_id
    () =
  protect_io ~unavailable:(fun m -> Read_unavailable m) (fun () ->
    let* () =
      if Published_artifact.valid_id artifact_id then Ok ()
      else Error (Read_invalid Published_artifact.invalid_id_message)
    in
    let* dir =
      directory ~base_path |> Result.map_error (fun m -> Read_unavailable m)
    in
    match dir with
    | None -> Error Read_missing
    | Some _ ->
      let* _, history_opt =
        load_history ~base_path artifact_id
        |> Result.map_error (fun m -> Read_unavailable m)
      in
      let* history =
        match history_opt with
        | None -> Error Read_missing
        | Some h -> Ok h
      in
      let draft = Draft.current history in
      let* () =
        match require_generation with
        | None -> Ok ()
        | Some gen ->
          if String.equal gen draft.target.generation then Ok ()
          else Error (Read_generation_changed draft.target)
      in
      let generation_matches_for_delta =
        match since_generation with
        | None -> true
        | Some gen -> String.equal gen draft.target.generation
      in
      match since with
      | Some since_rev when generation_matches_for_delta ->
        (match Draft.delta history ~since:since_rev with
         | Some delta ->
           let* threads =
             project_threads draft
             |> Result.map_error (fun m -> Read_unavailable (Store_io m))
           in
           Ok
             (Delta
                { target = draft.target
                ; base_publication = draft.base_publication
                ; base_sha256 = draft.base_sha256
                ; delta
                ; threads
                ; exports = draft.exports
                })
         | None ->
           let* view =
             build_full_view ?blocks draft
             |> Result.map_error (fun m -> Read_unavailable (Store_io m))
           in
           Ok (Full view))
      | Some _ | None ->
        let* view =
          build_full_view ?blocks draft
          |> Result.map_error (fun m -> Read_unavailable (Store_io m))
        in
        Ok (Full view))

let ensure_attachments_durable ~base_path ~actor ~actor_is_keeper attachments =
  if attachments = [] then Ok ()
  else
    let store = Attachment_store.create ~base_path in
    let rec loop = function
      | [] -> Ok ()
      | att :: rest ->
        let id = Draft_block.Attachment_id.to_string att in
        if actor_is_keeper then
          match Attachment_store.can_keeper_read store ~keeper:actor ~id_or_sha256:id with
          | Error err ->
            Error (`Unavailable (Attachment_read err))
          | Ok false -> Error (`Invalid (Draft.Attachment_unreadable att))
          | Ok true ->
            (match Attachment_store.promote_to_durable store ~id with
             | Error err ->
               Error (`Unavailable (Attachment_read err))
             | Ok None -> Error (`Invalid (Draft.Attachment_unreadable att))
             | Ok (Some _) -> loop rest)
        else
          match Attachment_store.get_meta store ~id with
          | Error err ->
            Error (`Unavailable (Attachment_read err))
          | Ok None -> Error (`Invalid (Draft.Attachment_unreadable att))
          | Ok (Some meta) ->
            (match meta.Attachment_store.retention with
             | Attachment_store.Durable -> loop rest
             | Attachment_store.Ephemeral _ ->
               Error (`Invalid (Draft.Attachment_unreadable att)))
    in
    loop attachments

let save_impl ~max_bytes ?(actor_is_keeper = false) ~base_path ~actor (save : Draft.save) =
  let unavailable diagnostic = Draft.Unavailable (Draft.Storage_failure diagnostic) in
  let load_unavailable = function
    | Journal_undecodable reason ->
      Draft.Unavailable (Draft.Journal_undecodable reason)
    | (Fs_read _ | Journal_admission _ | Journal_tx _ | Attachment_read _
      | Store_io _) as err ->
      unavailable (store_unavailable_to_string err)
  in
  match valid_actor actor with
  | Error _ -> Draft.Unavailable Draft.Invalid_actor
  | Ok () ->
    if not (Published_artifact.valid_id save.target.artifact_id) then
      Draft.Unavailable Draft.Invalid_artifact_id
    else
      let run () =
        match directory ~base_path with
        | Error err -> unavailable (store_unavailable_to_string err)
        | Ok None -> Draft.Unavailable Draft.Draft_missing
        | Ok (Some _) ->
          let rec attempt () =
            match load_history ~base_path save.target.artifact_id with
            | Error err -> load_unavailable err
            | Ok (_, None) -> Draft.Unavailable Draft.Draft_missing
            | Ok (snapshot, Some history) ->
              let at = Types_core.now_iso () in
              (match Draft.apply_save history ~actor ~at save with
               | `Return res -> res
               | `Commit (entry, next_history, res) ->
                 (match Draft.render_markdown (Draft.current next_history) with
                  | Error msg -> unavailable msg
                  | Ok rendered ->
                    (match check_body_size ~max_bytes rendered with
                     | Error _ -> Draft.Unavailable Draft.Body_too_large
                     | Ok () ->
                       let atts = Draft.attachments_of_save save in
                       (match
                          ensure_attachments_durable
                            ~base_path ~actor ~actor_is_keeper atts
                        with
                        | Error (`Invalid inv) -> Draft.Invalid inv
                        | Error (`Unavailable err) ->
                          unavailable (store_unavailable_to_string err)
                        | Ok () ->
                          (match
                             append_entry ~base_path
                               ~artifact_id:save.target.artifact_id
                               ~snapshot entry
                           with
                           | Appended -> res
                           | Retry -> attempt ()
                           | Uncertain -> Draft.Commit_uncertain
                           | Failed err ->
                             unavailable
                               (store_unavailable_to_string (Journal_tx err)))))))
          in
          attempt ()
      in
      (try run () with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | Sys_error msg -> unavailable msg
       | Unix.Unix_error (err, op, _) ->
         unavailable (op ^ ": " ^ Unix.error_message err))

let save = save_impl ~max_bytes:Tool_blob_store.max_served_bytes

let mint_mentions command =
  Discussion.mentions_of_command command
  |> List.map (fun keeper ->
    { Discussion.keeper
    ; request_id = Workspace_request_id.(create () |> to_string)
    })

let discuss ?is_keeper ?(actor_is_keeper = false) ~base_path ~actor ~(target : Draft.target) request =
  protect_io ~unavailable:(fun m -> Discuss_unavailable m) (fun () ->
    let* () =
      valid_actor actor |> Result.map_error (fun m -> Discuss_invalid m)
    in
    let* () =
      if Published_artifact.valid_id target.artifact_id then Ok ()
      else Error (Discuss_invalid Published_artifact.invalid_id_message)
    in
    let* dir =
      directory ~base_path
      |> Result.map_error (fun m -> Discuss_unavailable m)
    in
    match dir with
    | None -> Error Discuss_missing
    | Some _ ->
      let keeper_pred =
        match is_keeper with
        | Some pred -> pred
        | None -> is_known_keeper ~base_path
      in
      let rec attempt () =
        let* snapshot, history_opt =
          load_history ~base_path target.artifact_id
          |> Result.map_error (fun m -> Discuss_unavailable m)
        in
        let* history =
          match history_opt with
          | None -> Error Discuss_missing
          | Some h -> Ok h
        in
        let draft = Draft.current history in
        let* () =
          if Draft.equal_target target draft.target then Ok ()
          else Error (Discuss_generation_changed draft.target)
        in
        let* existing =
          Discussion.check draft.discussion ~actor request
          |> Result.map_error (fun m -> Discuss_conflict m)
        in
        match existing with
        | Some event ->
          let* view =
            build_full_view draft
            |> Result.map_error (fun m -> Discuss_unavailable (Store_io m))
          in
          Ok { view; event; replayed = true }
        | None ->
          let* updated_block, mentions =
            match request.command with
            | Discussion.Comment { anchor; body = _; proposal = _ } ->
              let block_source =
                Draft.find_block draft anchor.block
                |> Option.map (fun (b : Draft.block) ->
                  Draft_block_markdown.render_body b.body)
              in
              (match Discussion.resolve_anchor ~block_source anchor with
               | Discussion.Anchored _ ->
                 Ok (None, mint_mentions request.command)
               | (Discussion.Anchor_lost | Discussion.Anchor_ambiguous _ | Discussion.Block_gone) as state ->
                 Error (Discuss_anchor_unavailable state))
            | Discussion.Reply _ ->
              Ok (None, mint_mentions request.command)
            | Discussion.Resolve _ | Discussion.Reopen _ | Discussion.Reject _ ->
              Ok (None, [])
            | Discussion.Accept thread_id ->
              let* thread_opt =
                Discussion.find_thread draft.discussion thread_id
                |> Result.map_error (fun m -> Discuss_conflict m)
              in
              let* thread =
                match thread_opt with
                | Some t -> Ok t
                | None -> Error (Discuss_conflict "discussion thread not found")
              in
              let* proposal =
                match thread.proposal with
                | Some p -> Ok p
                | None ->
                  Error (Discuss_conflict "discussion thread has no proposal")
              in
              let* target_block =
                match Draft.find_block draft thread.anchor.block with
                | Some b -> Ok b
                | None -> Error (Discuss_anchor_unavailable Discussion.Block_gone)
              in
              let block_source =
                Draft_block_markdown.render_body target_block.body
              in
              let* new_source =
                Discussion.apply_proposal_to_source ~block_source thread.anchor ~proposal
                |> Result.map_error (fun state -> Discuss_anchor_unavailable state)
              in
              let* parsed_bodies =
                Draft_block_markdown.parse_flat ~is_keeper:keeper_pred new_source
                |> Result.map_error (fun err ->
                  Discuss_proposal_parse_error err)
              in
              let* new_body =
                match parsed_bodies with
                | [ single ] -> Ok single
                | [] | _ :: _ :: _ ->
                  Error
                    (Discuss_conflict
                       "accepted proposal must resolve to a single block")
              in
              let* () =
                match
                  ensure_attachments_durable
                    ~base_path ~actor ~actor_is_keeper
                    (Draft_block.attachments_of_body new_body)
                with
                | Ok () -> Ok ()
                | Error (`Invalid inv) ->
                  Error (Discuss_invalid (Draft.invalid_to_string inv))
                | Error (`Unavailable err) -> Error (Discuss_unavailable err)
              in
              Ok (Some { target_block with body = new_body }, [])
          in
          let at = Types_core.now_iso () in
          let* entry, next_history, event =
            Draft.apply_discussion history ~actor ~at ~mentions ?updated_block request
            |> Result.map_error (fun m -> Discuss_conflict m)
          in
          let* view =
            build_full_view (Draft.current next_history)
            |> Result.map_error (fun m -> Discuss_unavailable (Store_io m))
          in
          let* () =
            check_body_size view.content
            |> Result.map_error (fun m -> Discuss_invalid m)
          in
          (match
             append_entry ~base_path ~artifact_id:target.artifact_id ~snapshot entry
           with
           | Appended -> Ok { view; event; replayed = false }
           | Retry -> attempt ()
           | Uncertain -> Error Discuss_commit_uncertain
           | Failed err -> Error (Discuss_unavailable (Journal_tx err)))
      in
      attempt ())

let link_update_field key = function
  | Published_artifact.Unspecified -> []
  | Published_artifact.Clear -> [ key, `Null ]
  | Published_artifact.Set value -> [ key, `String value ]

let link_unchanged update published =
  match update with
  | Published_artifact.Unspecified -> true
  | Published_artifact.Clear -> Option.is_none published
  | Published_artifact.Set value -> Option.equal String.equal (Some value) published

let make_revise_request
    ~artifact_id
    ~expected_revision
    ~title
    ~summary
    ~content
    ~task_id
    ~goal_id =
  let base_fields =
    [ "id", `String artifact_id
    ; "expected_revision", `Int expected_revision
    ; "title", `String title
    ; "summary", `String summary
    ; "format", `String "markdown"
    ; "content", `String content
    ]
  in
  Published_artifact.request_of_json
    (`Assoc
       (base_fields
        @ link_update_field "task_id" task_id
        @ link_update_field "goal_id" goal_id))

let publish_impl
    ~after_publish
    ~base_path
    ~actor
    ~(target : Draft.target)
    ~draft_revision
    ?title
    ?summary
    ?(task_id = Published_artifact.Unspecified)
    ?(goal_id = Published_artifact.Unspecified)
    () =
  let run () =
    match valid_actor actor with
    | Error msg -> Publish_invalid msg
    | Ok () ->
      if not (Published_artifact.valid_id target.artifact_id) then
        Publish_invalid Published_artifact.invalid_id_message
      else if draft_revision < 0 then
        Publish_invalid "draft_revision must be non-negative"
      else
        match directory ~base_path with
        | Error msg -> Publish_unavailable msg
        | Ok None -> Publish_missing
        | Ok (Some _) ->
          (match load_history ~base_path target.artifact_id with
           | Error msg -> Publish_unavailable msg
           | Ok (_, None) -> Publish_missing
           | Ok (initial_snapshot, Some initial_history) ->
             let initial_draft = Draft.current initial_history in
             if not (Draft.equal_target target initial_draft.target) then
               Publish_generation_changed initial_draft.target
             else if draft_revision > initial_draft.rev then
               Publish_invalid "draft_revision is ahead of current draft"
             else
               match Draft.render_at_rev initial_history draft_revision with
               | Error msg -> Publish_invalid msg
               | Ok rendered_content ->
                 let rendered_sha256 =
                   Agent_core_sha256.(digest_string rendered_content |> to_hex)
                 in
                 let rec record_published_line
                     (snapshot : Fs_compat.private_jsonl_snapshot)
                     history
                     (pub_rev : Published_artifact.revision) =
                   let draft = Draft.current history in
                   if not (Draft.equal_target target draft.target) then
                     Base_uncertain { publication = pub_rev.revision }
                   else if draft.base_publication >= pub_rev.revision then
                     Published
                       { publication = pub_rev
                       ; draft
                       ; already_current = false
                       }
                   else
                     match
                       Draft.apply_published history
                         ~publication:pub_rev.revision
                         ~base_sha256:pub_rev.body.sha256
                         ~draft_revision
                         ~actor
                         ~at:(Types_core.now_iso ())
                     with
                     | Error _ -> Base_uncertain { publication = pub_rev.revision }
                     | Ok (entry, next_history) ->
                       (match
                          append_entry ~base_path ~artifact_id:target.artifact_id
                            ~snapshot entry
                        with
                        | Appended ->
                          Published
                            { publication = pub_rev
                            ; draft = Draft.current next_history
                            ; already_current = false
                            }
                        | Retry ->
                          (match load_history ~base_path target.artifact_id with
                           | Ok (next_snap, Some next_h) ->
                             record_published_line next_snap next_h pub_rev
                           | Ok (_, None) | Error _ ->
                             Base_uncertain { publication = pub_rev.revision })
                        | Uncertain | Failed _ ->
                          Base_uncertain { publication = pub_rev.revision })
                 in
                 (match
                    Artifacts.read ~base_path ~id:target.artifact_id ~revision:None
                  with
                  | Error err -> Publish_artifact_error err
                  | Ok (_, latest, _) ->
                    (* Compared with what is published, not with what was
                       omitted: a call sent again after [Base_uncertain] names
                       the same title and links, and the draft may already
                       carry the base the first call recorded. *)
                    let metadata_unchanged =
                      Option.fold ~none:true ~some:(String.equal latest.title) title
                      && Option.fold ~none:true ~some:(String.equal latest.summary) summary
                      && link_unchanged task_id latest.task_id
                      && link_unchanged goal_id latest.goal_id
                    in
                    if latest.revision = initial_draft.base_publication + 1
                       && String.equal latest.body.sha256 rendered_sha256
                       && metadata_unchanged
                    then
                      (* Idempotent recovery after Base_uncertain: publication
                         already landed; only record the Published line in the
                         draft journal without publishing another revision. A
                         call that names other metadata is not that call sent
                         again: someone else published this body, and the names
                         given here would be dropped. *)
                      record_published_line initial_snapshot initial_history latest
                    else if latest.revision = initial_draft.base_publication
                            && String.equal latest.body.sha256 initial_draft.base_sha256
                            && String.equal latest.body.sha256 rendered_sha256
                            && metadata_unchanged
                    then
                      Published
                        { publication = latest
                        ; draft = initial_draft
                        ; already_current = true
                        }
                    else if latest.revision <> initial_draft.base_publication
                            || not (String.equal latest.body.sha256 initial_draft.base_sha256)
                    then Publication_moved { latest = latest.revision }
                    else
                      let effective_title =
                        match title with Some t -> t | None -> latest.title
                      in
                      let effective_summary =
                        match summary with Some s -> s | None -> latest.summary
                      in
                      (match
                         make_revise_request
                           ~artifact_id:target.artifact_id
                           ~expected_revision:initial_draft.base_publication
                           ~title:effective_title
                           ~summary:effective_summary
                           ~content:rendered_content
                           ~task_id
                           ~goal_id
                       with
                       | Error msg -> Publish_invalid msg
                       | Ok req ->
                         (match Artifacts.publish ~base_path ~author:actor req with
                          | Error (Artifacts.Conflict { actual; _ }) ->
                            Publication_moved { latest = actual }
                          | Error
                              ((Artifacts.Invalid _
                               | Artifacts.Missing
                               | Artifacts.Unavailable _
                               | Artifacts.Commit_uncertain _) as err) ->
                            Publish_artifact_error err
                          | Ok (_, published_rev) ->
                            (match after_publish () with
                             | Error _ ->
                               Base_uncertain { publication = published_rev.revision }
                             | Ok () ->
                               record_published_line
                                 initial_snapshot initial_history published_rev)))))
  in
  try run () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error msg -> Publish_unavailable (Store_io msg)
  | Unix.Unix_error (err, op, _) ->
    Publish_unavailable (Store_io (op ^ ": " ^ Unix.error_message err))

let publish
    ~base_path
    ~actor
    ~target
    ~draft_revision
    ?title
    ?summary
    ?task_id
    ?goal_id
    () =
  publish_impl
    ~after_publish:(fun () -> Ok ())
    ~base_path
    ~actor
    ~target
    ~draft_revision
    ?title
    ?summary
    ?task_id
    ?goal_id
    ()

type export_result =
  | Exported of
      { format : Export_format.t
      ; draft_revision : int
      ; attachment : Attachment_store.meta
      ; record : Artifact_draft.export_record
      ; exports : Artifact_draft.export_record list
      }
  | No_table
  | Unsupported_hwpx_export of { reason : string }
  | Export_invalid of string
  | Export_missing
  | Export_generation_changed of Artifact_draft.target
  | Export_refused of Document_renderer.refusal
  | Export_unavailable of Document_renderer.unavailable
  | Export_store_unavailable of store_unavailable

let max_export_append_retries = 5

let image_ext_of_supported_mime = function
  | Attachment_store.Image_png -> Some ".png"
  | Attachment_store.Image_jpeg -> Some ".jpg"
  | Attachment_store.Image_webp -> Some ".webp"
  | Attachment_store.Image_gif -> Some ".gif"
  | Attachment_store.Document _
  | Attachment_store.Text _
  | Attachment_store.Audio_mpeg
  | Attachment_store.Audio_wav
  | Attachment_store.Audio_ogg
  | Attachment_store.Audio_midi
  | Attachment_store.Audio_mp4
  | Attachment_store.Audio_webm
  | Attachment_store.Video_mp4
  | Attachment_store.Video_webm
  | Attachment_store.Video_quicktime -> None

let hwpx_image_ext_of_supported_mime = function
  | Attachment_store.Image_png -> Some ".png"
  | Attachment_store.Image_jpeg -> Some ".jpg"
  | Attachment_store.Image_webp
  | Attachment_store.Image_gif
  | Attachment_store.Document _
  | Attachment_store.Text _
  | Attachment_store.Audio_mpeg
  | Attachment_store.Audio_wav
  | Attachment_store.Audio_ogg
  | Attachment_store.Audio_midi
  | Attachment_store.Audio_mp4
  | Attachment_store.Audio_webm
  | Attachment_store.Video_mp4
  | Attachment_store.Video_webm
  | Attachment_store.Video_quicktime -> None

let non_image_media_label ~id ~caption ~filename =
  let cap = String.trim (Draft_block.inline_to_string caption) in
  match cap, filename with
  | "", Some fn when String.trim fn <> "" -> String.trim fn
  | "", (Some _ | None) -> id
  | c, Some fn when String.trim fn <> "" -> Printf.sprintf "%s (%s)" c (String.trim fn)
  | c, (Some _ | None) -> c

let youtube_export_url (yt : Draft_block.youtube_embed) =
  let base =
    "https://www.youtube.com/watch?v=" ^ Draft_block.Youtube_id.to_string yt.id
  in
  match yt.start_sec with
  | None -> base
  | Some sec -> Printf.sprintf "%s&t=%ds" base sec

let escape_export_alt s =
  let len = String.length s in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    match s.[i] with
    | '[' -> Buffer.add_string buf "\\["
    | ']' -> Buffer.add_string buf "\\]"
    | '\n' | '\r' -> Buffer.add_char buf ' '
    | c -> Buffer.add_char buf c
  done;
  Buffer.contents buf

let load_durable_media ~store att_id =
  let id = Draft_block.Attachment_id.to_string att_id in
  match Attachment_store.get_meta store ~id with
  | Error err ->
    Error (`Store_unavailable (Attachment_read err))
  | Ok None ->
    Error (`Invalid (Printf.sprintf "referenced attachment %s not found" id))
  | Ok (Some meta) ->
    (match meta.Attachment_store.retention with
     | Attachment_store.Ephemeral _ ->
       Error (`Invalid (Printf.sprintf "referenced attachment %s is ephemeral" id))
     | Attachment_store.Durable ->
       (match meta.Attachment_store.kind with
        | Attachment_store.Image ->
          (match Attachment_store.get_bytes store ~id with
           | Error err ->
             Error (`Store_unavailable (Attachment_read err))
           | Ok None ->
             Error (`Invalid (Printf.sprintf "referenced attachment %s bytes missing" id))
           | Ok (Some bytes) -> Ok (`Image (id, meta, bytes)))
        | Attachment_store.Document
        | Attachment_store.Audio
        | Attachment_store.Video -> Ok (`Non_image (id, meta))))

let build_markdown_export_tar ~store (blocks : Draft.block list) =
  let* nodes =
    Draft.doc_nodes_of_blocks blocks
    |> Result.map_error (fun msg -> `Invalid msg)
  in
  let media_seen = Hashtbl.create 8 in
  let media_entries = ref [] in
  let register_media rel_path bytes =
    if not (Hashtbl.mem media_seen rel_path) then begin
      Hashtbl.add media_seen rel_path ();
      media_entries := (rel_path, bytes) :: !media_entries
    end
  in
  let rec render_node (node : Draft_block_markdown.doc_node) =
    match node.body with
    | Draft_block.Toggle { summary } ->
      let heading = "### " ^ Draft_block.inline_to_string summary in
      let rec render_children acc = function
        | [] -> Ok (List.rev acc)
        | child :: rest ->
          let* rendered = render_node child in
          render_children (rendered :: acc) rest
      in
      let* children_md = render_children [] node.children in
      Ok (String.concat "\n\n" (heading :: children_md))
    | Draft_block.Callout { tone; text } ->
      let label =
        match tone with
        | Draft_block.Note -> "Note"
        | Draft_block.Warning -> "Warning"
        | Draft_block.Decision -> "Decision"
      in
      let body_text = Draft_block.inline_to_string text in
      let lines = String.split_on_char '\n' body_text in
      let quoted =
        match lines with
        | [] -> Printf.sprintf "> **%s**" label
        | first :: rest ->
          let head =
            if String.equal first "" then Printf.sprintf "> **%s**" label
            else Printf.sprintf "> **%s:** %s" label first
          in
          let tail =
            List.map
              (fun line -> if String.equal line "" then ">" else "> " ^ line)
              rest
          in
          String.concat "\n" (head :: tail)
      in
      Ok quoted
    | Draft_block.Media { attachment; caption } ->
      let* loaded = load_durable_media ~store attachment in
      (match loaded with
       | `Image (id, meta, bytes) ->
         (match Option.bind (Attachment_store.sniff_mime bytes) image_ext_of_supported_mime with
          | Some ext ->
            let rel_path = "media/" ^ id ^ ext in
            register_media rel_path bytes;
            let alt = escape_export_alt (Draft_block.inline_to_string caption) in
            Ok (Printf.sprintf "![%s](%s)" alt rel_path)
          | None ->
            Ok (non_image_media_label ~id ~caption ~filename:meta.Attachment_store.filename))
       | `Non_image (id, meta) ->
         Ok (non_image_media_label ~id ~caption ~filename:meta.Attachment_store.filename))
    | Draft_block.Youtube yt -> Ok (youtube_export_url yt)
    | Draft_block.Heading _
    | Draft_block.Paragraph _
    | Draft_block.Bullets _
    | Draft_block.Numbered _
    | Draft_block.Checklist _
    | Draft_block.Table _
    | Draft_block.Code _
    | Draft_block.Quote _
    | Draft_block.Math _
    | Draft_block.Divider -> Ok (Draft_block_markdown.render_body node.body)
  in
  let rec render_all acc = function
    | [] -> Ok (String.concat "\n\n" (List.rev acc))
    | node :: rest ->
      let* part = render_node node in
      render_all (part :: acc) rest
  in
  let* md = render_all [] nodes in
  let entries = ("document.md", md) :: List.rev !media_entries in
  Document_renderer_tar.create_export_tar entries
  |> Result.map_error (fun msg -> `Invalid msg)

let build_xlsx_export_tar (blocks : Draft.block list) =
  let tables =
    List.filter_map
      (fun (b : Draft.block) ->
         match b.body with
         | Draft_block.Table { header; rows } ->
           let render_row cells =
             List.map (fun cell -> `String (Draft_block.inline_to_string cell)) cells
           in
           let all_rows =
             `List (render_row header)
             :: List.map (fun r -> `List (render_row r)) rows
           in
           Some all_rows
         | Draft_block.Heading _
         | Draft_block.Paragraph _
         | Draft_block.Bullets _
         | Draft_block.Numbered _
         | Draft_block.Checklist _
         | Draft_block.Code _
         | Draft_block.Quote _
         | Draft_block.Callout _
         | Draft_block.Toggle _
         | Draft_block.Media _
         | Draft_block.Youtube _
         | Draft_block.Math _
         | Draft_block.Divider -> None)
      blocks
  in
  match tables with
  | [] -> Error `No_table
  | _ :: _ ->
    let json =
      `List
        (List.mapi
           (fun idx rows ->
              `Assoc
                [ "name", `String (Printf.sprintf "Sheet %d" (idx + 1))
                ; "rows", `List rows
                ])
           tables)
    in
    Document_renderer_tar.create_export_tar
      [ "tables.json", Yojson.Safe.to_string json ]
    |> Result.map_error (fun msg -> `Invalid msg)

let build_hwpx_export_tar ~store ~title (blocks : Draft.block list) =
  if blocks = [] then
    Error (`Unsupported_hwpx "draft has no blocks to export")
  else
    let media_seen = Hashtbl.create 8 in
    let media_entries = ref [] in
    let register_media rel_path bytes =
      if not (Hashtbl.mem media_seen rel_path) then begin
        Hashtbl.add media_seen rel_path ();
        media_entries := (rel_path, bytes) :: !media_entries
      end
    in
    let push_block scaffold_rev count json =
      json :: scaffold_rev, count + 1
    in
    let rec step scaffold_rev count pictures_rev = function
      | [] -> Ok (List.rev scaffold_rev, List.rev pictures_rev)
      | (b : Draft.block) :: rest ->
        (match b.body with
         | Draft_block.Heading { level; text } ->
           let lvl =
             match level with
             | Draft_block.H1 -> 1
             | Draft_block.H2 -> 2
             | Draft_block.H3 -> 3
           in
           let item =
             `Assoc
               [ "type", `String "heading"
               ; "level", `Int lvl
               ; "text", `String (Draft_block.inline_to_string text)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Paragraph text ->
           let item =
             `Assoc
               [ "type", `String "paragraph"
               ; "text", `String (Draft_block.inline_to_string text)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Bullets items ->
           let scaffold_rev, count =
             List.fold_left
               (fun (acc, idx) inline ->
                  let item =
                    `Assoc
                      [ "type", `String "paragraph"
                      ; "text", `String ("- " ^ Draft_block.inline_to_string inline)
                      ]
                  in
                  push_block acc idx item)
               (scaffold_rev, count)
               items
           in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Numbered items ->
           let _, scaffold_rev, count =
             List.fold_left
               (fun (n, acc, idx) inline ->
                  let item =
                    `Assoc
                      [ "type", `String "paragraph"
                      ; "text", `String (Printf.sprintf "%d. %s" n (Draft_block.inline_to_string inline))
                      ]
                  in
                  let acc, idx = push_block acc idx item in
                  n + 1, acc, idx)
               (1, scaffold_rev, count)
               items
           in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Checklist items ->
           let scaffold_rev, count =
             List.fold_left
               (fun (acc, idx) (ci : Draft_block.check_item) ->
                  let mark = if ci.checked then "[x] " else "[ ] " in
                  let item =
                    `Assoc
                      [ "type", `String "paragraph"
                      ; "text", `String (mark ^ Draft_block.inline_to_string ci.text)
                      ]
                  in
                  push_block acc idx item)
               (scaffold_rev, count)
               items
           in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Table { header; rows } ->
           let row_json cells =
             `List (List.map (fun c -> `String (Draft_block.inline_to_string c)) cells)
           in
           let item =
             `Assoc
               [ "type", `String "table"
               ; "rows", `List (row_json header :: List.map row_json rows)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Code { language; text } ->
           let prefix =
             match language with
             | Some l when String.trim l <> "" -> Printf.sprintf "[%s]\n" (String.trim l)
             | Some _ | None -> ""
           in
           let item =
             `Assoc [ "type", `String "paragraph"; "text", `String (prefix ^ text) ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Quote text ->
           let item =
             `Assoc
               [ "type", `String "paragraph"
               ; "text", `String ("> " ^ Draft_block.inline_to_string text)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Callout { tone; text } ->
           let tag =
             match tone with
             | Draft_block.Note -> "[NOTE] "
             | Draft_block.Warning -> "[WARNING] "
             | Draft_block.Decision -> "[DECISION] "
           in
           let item =
             `Assoc
               [ "type", `String "paragraph"
               ; "text", `String (tag ^ Draft_block.inline_to_string text)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Toggle { summary } ->
           let item =
             `Assoc
               [ "type", `String "heading"
               ; "level", `Int 3
               ; "text", `String (Draft_block.inline_to_string summary)
               ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Media { attachment; caption } ->
           let* loaded = load_durable_media ~store attachment in
           (match loaded with
            | `Image (id, meta, bytes) ->
              (match Option.bind (Attachment_store.sniff_mime bytes) hwpx_image_ext_of_supported_mime with
               | Some ext ->
                 let rel_path = "media/" ^ id ^ ext in
                 register_media rel_path bytes;
                 let cap = String.trim (Draft_block.inline_to_string caption) in
                 let item =
                   `Assoc [ "type", `String "paragraph"; "text", `String cap ]
                 in
                 let pic =
                   `Assoc [ "block_index", `Int count; "path", `String rel_path ]
                 in
                 let scaffold_rev, count = push_block scaffold_rev count item in
                 step scaffold_rev count (pic :: pictures_rev) rest
               | None ->
                 Error
                   (`Unsupported_hwpx
                      (Printf.sprintf
                         "HWPX export only supports PNG and JPEG images; %s is %s"
                         id
                         meta.Attachment_store.mime_type)))
            | `Non_image (id, meta) ->
              let label =
                non_image_media_label ~id ~caption ~filename:meta.Attachment_store.filename
              in
              let item =
                `Assoc [ "type", `String "paragraph"; "text", `String label ]
              in
              let scaffold_rev, count = push_block scaffold_rev count item in
              step scaffold_rev count pictures_rev rest)
         | Draft_block.Youtube yt ->
           let item =
             `Assoc [ "type", `String "paragraph"; "text", `String (youtube_export_url yt) ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Math text ->
           let item =
             `Assoc [ "type", `String "paragraph"; "text", `String text ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest
         | Draft_block.Divider ->
           let item =
             `Assoc [ "type", `String "paragraph"; "text", `String "---" ]
           in
           let scaffold_rev, count = push_block scaffold_rev count item in
           step scaffold_rev count pictures_rev rest)
    in
    let* scaffold_blocks, pictures = step [] 0 [] blocks in
    let title_fields =
      let trimmed = String.trim title in
      if String.equal trimmed "" then [] else [ "title", `String trimmed ]
    in
    let scaffold_json =
      `Assoc
        (("version", `String "1")
         :: title_fields
         @ [ "blocks", `List scaffold_blocks ])
    in
    let spec_json =
      `Assoc [ "scaffold", scaffold_json; "pictures", `List pictures ]
    in
    let entries =
      ("hwpx.json", Yojson.Safe.to_string spec_json) :: List.rev !media_entries
    in
    Document_renderer_tar.create_export_tar entries
    |> Result.map_error (fun msg -> `Invalid msg)

let export_filename ~title ~artifact_id ~format =
  let raw_base =
    let trimmed = String.trim title in
    if String.equal trimmed "" then artifact_id else trimmed
  in
  let stripped =
    if Filename.check_suffix (String.lowercase_ascii raw_base) ".markdown" then
      String.sub raw_base 0 (String.length raw_base - String.length ".markdown")
    else if Filename.check_suffix (String.lowercase_ascii raw_base) ".md" then
      String.sub raw_base 0 (String.length raw_base - String.length ".md")
    else raw_base
  in
  let safe_base =
    match Attachment_store.sanitize_filename stripped with
    | Some s -> s
    | None -> artifact_id
  in
  safe_base ^ Export_format.extension format

let export_draft
    ?runner
    ?expected_generation
    ?draft_revision
    ~base_path
    ~actor
    ~artifact_id
    ~format
    () =
  let run () =
    match valid_actor actor with
    | Error msg -> Export_invalid msg
    | Ok () ->
      if not (Published_artifact.valid_id artifact_id) then
        Export_invalid Published_artifact.invalid_id_message
      else
        match directory ~base_path with
        | Error err -> Export_store_unavailable err
        | Ok None -> Export_missing
        | Ok (Some _) ->
          (match load_history ~base_path artifact_id with
           | Error err -> Export_store_unavailable err
           | Ok (_, None) -> Export_missing
           | Ok (initial_snapshot, Some initial_history) ->
             let initial_draft = Draft.current initial_history in
             let gen_ok =
               match expected_generation with
               | None -> true
               | Some gen -> String.equal gen initial_draft.target.generation
             in
             if not gen_ok then
               Export_generation_changed initial_draft.target
             else
               let effective_rev =
                 match draft_revision with
                 | None -> initial_draft.rev
                 | Some r -> r
               in
               if effective_rev < 0 || effective_rev > initial_draft.rev then
                 Export_invalid "draft_revision out of range"
               else
                 match Draft.blocks_at_rev initial_history effective_rev with
                 | None -> Export_invalid "draft revision snapshot unavailable"
                 | Some blocks ->
                   let title =
                     match Artifacts.read ~base_path ~id:artifact_id ~revision:None with
                     | Ok (_, latest, _) -> latest.title
                     | Error _ -> artifact_id
                   in
                   let store = Attachment_store.create ~base_path in
                   let tar_res =
                     match format with
                     | Export_format.Docx | Export_format.Pptx | Export_format.Pdf ->
                       build_markdown_export_tar ~store blocks
                     | Export_format.Xlsx -> build_xlsx_export_tar blocks
                     | Export_format.Hwpx -> build_hwpx_export_tar ~store ~title blocks
                   in
                   (match tar_res with
                    | Error `No_table -> No_table
                    | Error (`Unsupported_hwpx reason) ->
                      Unsupported_hwpx_export { reason }
                    | Error (`Invalid msg) -> Export_invalid msg
                    | Error (`Store_unavailable err) -> Export_store_unavailable err
                    | Ok input_tar ->
                      (match
                         Document_renderer.export_document
                           ?runner
                           ~base_path
                           ~format
                           ~input_tar
                           ()
                       with
                       | Error (Document_renderer.Export_refused reason) ->
                         Export_refused reason
                       | Error (Document_renderer.Export_unavailable reason) ->
                         Export_unavailable reason
                       | Ok (exported_bytes, _sha, _renderer) ->
                         let declared_mime =
                           Document_format.wire_mime
                             (Export_format.to_document_format format)
                         in
                         let filename =
                           export_filename ~title ~artifact_id ~format
                         in
                         (match
                            Attachment_store.put
                              store
                              ~declared_mime
                              ~filename
                              ~origin:Attachment_store.Tool_capture
                              ~created_by:actor
                              ~retention:Attachment_store.Durable
                              ~bytes:exported_bytes
                          with
                          | Error err ->
                            Export_store_unavailable
                              (Store_io (Attachment_store.put_error_to_string err))
                          | Ok meta ->
                            (match Draft_block.Attachment_id.of_string meta.id with
                             | Error msg -> Export_store_unavailable (Store_io msg)
                             | Ok attachment_id ->
                               let rec record_exported_line
                                   attempts
                                   (snapshot : Fs_compat.private_jsonl_snapshot)
                                   history =
                                 let cur = Draft.current history in
                                 if not (Draft.equal_target initial_draft.target cur.target) then
                                   Export_generation_changed cur.target
                                 else
                                   let at = Types_core.now_iso () in
                                   match
                                     Draft.apply_exported
                                       history
                                       ~format
                                       ~attachment:attachment_id
                                       ~draft_revision:effective_rev
                                       ~actor
                                       ~at
                                   with
                                   | Error msg -> Export_store_unavailable (Store_io msg)
                                   | Ok (entry, next_history) ->
                                     (match
                                        append_entry
                                          ~base_path
                                          ~artifact_id
                                          ~snapshot
                                          entry
                                      with
                                      | Appended ->
                                        let record =
                                          { Draft.format
                                          ; attachment = attachment_id
                                          ; draft_revision = effective_rev
                                          ; actor
                                          ; at
                                          }
                                        in
                                        Exported
                                          { format
                                          ; draft_revision = effective_rev
                                          ; attachment = meta
                                          ; record
                                          ; exports = (Draft.current next_history).exports
                                          }
                                      | Retry when attempts < max_export_append_retries ->
                                        (match load_history ~base_path artifact_id with
                                         | Ok (next_snap, Some next_h) ->
                                           record_exported_line (attempts + 1) next_snap next_h
                                         | Ok (_, None) -> Export_missing
                                         | Error err -> Export_store_unavailable err)
                                      | Retry ->
                                        Export_store_unavailable
                                          (Store_io "export ledger append contended after retries")
                                      | Uncertain ->
                                        Export_store_unavailable
                                          (Store_io "export ledger append outcome uncertain")
                                      | Failed err ->
                                        Export_store_unavailable (Journal_tx err))
                               in
                               record_exported_line 0 initial_snapshot initial_history)))))
  in
  try run () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error msg -> Export_store_unavailable (Store_io msg)
  | Unix.Unix_error (err, op, _) ->
    Export_store_unavailable (Store_io (op ^ ": " ^ Unix.error_message err))

let validate_all_files ~base_path =
  let dir = root ~base_path in
  match Unix.lstat dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (code, call, arg) ->
    Error (Printf.sprintf "%s: %s %s: %s" dir call arg (Unix.error_message code))
  | stat when stat.Unix.st_kind <> Unix.S_DIR ->
    Error (dir ^ ": not a directory")
  | _ ->
    (match Sys.readdir dir with
     | exception Sys_error detail -> Error (dir ^ ": " ^ detail)
     | entries ->
       let json_names =
         Array.to_list entries
         |> List.filter (fun name -> Filename.check_suffix name ".json")
         |> List.sort String.compare
       in
       Ok
         (List.map
            (fun name ->
               let file = Filename.concat dir name in
               let expected_id =
                 String.sub name 0 (String.length name - String.length ".json")
               in
               let verdict =
                 match Unix.lstat file with
                 | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                 | exception exn -> Error (Printexc.to_string exn)
                 | st when st.Unix.st_kind <> Unix.S_REG ->
                   Error "not a regular file"
                 | _ ->
                   (match Fs_compat.load_file file with
                    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                    | exception exn -> Error (Printexc.to_string exn)
                    | bytes ->
                      let* history = Draft.fold_jsonl bytes in
                      let cur = Draft.current history in
                      if String.equal cur.target.artifact_id expected_id then Ok ()
                      else Error "draft filename identity mismatch")
               in
               file, verdict)
            json_names))

module For_testing = struct
  let save_with_body_limit ~max_bytes = save_impl ~max_bytes ~actor_is_keeper:false

  let publish_with_draft_append_hook
      ~after_publish
      ~base_path
      ~actor
      ~target
      ~draft_revision
      ?title
      ?summary
      ?task_id
      ?goal_id
      () =
    publish_impl
      ~after_publish
      ~base_path
      ~actor
      ~target
      ~draft_revision
      ?title
      ?summary
      ?task_id
      ?goal_id
      ()
end
