module Context = Keeper_librarian_context
module Readership = Keeper_librarian_context_readership

open Result.Syntax

type index =
  { generation : string
  ; revision : int
  ; pocket_count : int
  ; source_count : int
  ; artifact : Tool_output.artifact_ref
  }

let filename_suffix = ".working-context-recall.json"

let path ~keepers_dir ~keeper_name =
  Filename.concat keepers_dir (keeper_name ^ filename_suffix)

let index_json index =
  `Assoc
    [ "generation", `String index.generation
    ; "revision", `Int index.revision
    ; "pocket_count", `Int index.pocket_count
    ; "source_count", `Int index.source_count
    ; "artifact", Tool_output.normalized_artifact_ref_to_json index.artifact
    ]

let index_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"working context recall index"
      ~required:["generation"; "revision"; "pocket_count"; "source_count"; "artifact"]
      json
  in
  match List.assoc "generation" fields, List.assoc "revision" fields,
     List.assoc "pocket_count" fields,
     List.assoc "source_count" fields,
     Tool_output.normalized_artifact_ref_of_json (List.assoc "artifact" fields) with
   | `String generation, `Int revision, `Int pocket_count, `Int source_count,
     Tool_output.Decoded_normalized_artifact_ref artifact
     when String.trim generation <> "" && String.equal generation (String.trim generation)
          && revision > 0 && pocket_count >= 0 && source_count >= 0 ->
     Ok { generation; revision; pocket_count; source_count; artifact }
   | _, _, _, _,
     ( Tool_output.Not_normalized_artifact_ref
     | Tool_output.Invalid_normalized_artifact_ref _
     | Tool_output.Decoded_normalized_artifact_ref _ ) ->
     Error "invalid working context recall index fields"

let read file =
  if not (Sys.file_exists file) then Ok None
  else try Result.map Option.some (index_of_json (Yojson.Safe.from_file file)) with
    | Sys_error detail | Yojson.Json_error detail -> Error detail

let with_current ~keepers_dir ~keeper_name (snapshot : Context.snapshot) publish =
  File_lock_eio.with_lock (Context.path ~keepers_dir ~keeper_id:keeper_name) (fun () ->
    match Context.read ~keepers_dir ~keeper_id:keeper_name with
    | Error detail -> Error detail
    | Ok None -> Error "working context no longer exists"
    | Ok (Some current) when Context.version current <> Context.version snapshot ->
      Error "working context version changed before publication"
    | Ok (Some _) -> publish ())

(* What a committed snapshot holds for this Keeper now. The artifact and the
   counts beside it are built from the readable pockets only, so the pockets
   the capture withholds from the Librarian are the ones withheld here. *)
type publish_outcome =
  | Published
  | Withheld_no_readable_pocket of { warn : bool }
  | Publish_failed of string

type shown =
  | Nothing_stored
  | Nothing_readable of { warn : bool }
  | Readable of Context.snapshot

let should_warn_withheld ~base_path ~keeper_name withheld_reasons =
  let has_integrity_or_authority_failure =
    List.exists
      (function
        | Readership.Schedule_history_unavailable
        | Rejection_authority_unavailable
        | Event_source_undecodable
        | Invalid_event_time
        | Invalid_verdict -> true
        | Board_source_unreadable
        | Superseded_rejection
        | Schedule_superseded -> false)
      withheld_reasons
  in
  if has_integrity_or_authority_failure then true
  else if
    List.exists
      (function
        | Readership.Board_source_unreadable -> true
        | Schedule_history_unavailable
        | Rejection_authority_unavailable
        | Event_source_undecodable
        | Invalid_event_time
        | Invalid_verdict
        | Superseded_rejection
        | Schedule_superseded -> false)
      withheld_reasons
  then
    (* Board_source_unreadable also covers unreadable/missing Keeper meta. *)
    match Keeper_meta_store.read_effective_meta (Workspace.default_config base_path) keeper_name with
    | Ok (Some _) -> false
    | Ok None | Error _ -> true
  else false

let shown ~base_path ~keeper_name (snapshot : Context.snapshot) =
  match snapshot.pockets with
  | [] -> Nothing_stored
  | _ :: _ ->
    let readable, withheld_reasons =
      Readership.shown (Readership.reader ~base_path ~keeper_name) snapshot in
    (match readable.pockets with
     | [] ->
       Nothing_readable { warn = should_warn_withheld ~base_path ~keeper_name withheld_reasons }
     | _ :: _ -> Readable readable)

let nothing_readable = "no stored working context pocket is readable by this Keeper now"

(* Unobserved sources cannot authorize next steps. The live Keeper receives
   admitted original inputs separately; this artifact supplies context only. *)
let artifact_body (snapshot : Context.snapshot) =
  let* rendered = Context.render { Context.empty with previous = Some snapshot } in
  match rendered with
  | Some body -> Ok body
  | None ->
    Prompt_registry.render_prompt_template Prompt_names.keeper_context_librarian_empty_artifact []
    |> Result.map String.trim

let pocket_source_count (snapshot : Context.snapshot) =
  List.fold_left (fun count (pocket : Context.pocket) -> count + List.length pocket.sources)
    0 snapshot.pockets

let prepare_index ~base_path ~keeper_name (snapshot : Context.snapshot) =
  let prepare readable =
    match artifact_body readable with
    | Error detail -> Error (Publish_failed detail)
    | Ok body ->
      try
        let artifact = Tool_blob_store.put_durable_reuse
            (Tool_blob_store.create ~base_path) ~bytes:body ~mime:"text/plain" in
        Ok { generation = snapshot.generation; revision = snapshot.revision;
          pocket_count = List.length readable.pockets;
          source_count = pocket_source_count readable; artifact }
      with Sys_error detail -> Error (Publish_failed detail)
  in
  match shown ~base_path ~keeper_name snapshot with
  | Nothing_readable { warn } -> Error (Withheld_no_readable_pocket { warn })
  | Nothing_stored -> prepare snapshot
  | Readable readable -> prepare readable

(* Every writer takes the snapshot, index and pin locks in that order.
   Dated history is durable before the current pin can move. The callback
   decides once, after those waits, whether to publish. *)
let with_index ~base_path ~keepers_dir ~keeper_name index f =
  let file = path ~keepers_dir ~keeper_name in
  let bytes = Yojson.Safe.to_string (index_json index) ^ "\n" in
  File_lock_eio.with_lock file (fun () ->
    Keeper_recall_artifact.with_retention ~config:(Workspace.default_config base_path)
      ~keeper_id:keeper_name ~kind:Librarian ~now:(Time_compat.now ()) index.artifact
      (fun pin ->
        let publish () =
          let* () = pin () in
          Fs_compat.save_file_atomic_strict file bytes
        in
        f publish))

let publication = function Ok () -> Published | Error detail -> Publish_failed detail

let publish_classified ~base_path ~keepers_dir ~keeper_name snapshot =
  match prepare_index ~base_path ~keeper_name snapshot with
  | Error outcome -> outcome
  | Ok index ->
    try
      with_current ~keepers_dir ~keeper_name snapshot (fun () ->
        with_index ~base_path ~keepers_dir ~keeper_name index (fun publish -> publish ())
        |> Result.join)
      |> publication
    with Sys_error detail -> Publish_failed detail

(* A committed snapshot is authority for ordinary recall repair. Therefore
   withdrawal must precede the snapshot itself. Once committed, finish the
   pin and index without a second decision about that same revision. *)
let commit_if ~confirm ~base_path ~keepers_dir ~keeper_id ?observed_sources
    ?execution_basis ~expected_version ~sources pockets =
  let store snapshot write =
    let commit publish =
      if not (confirm ()) then Ok None else
      let* written = write () in
      let outcome =
        try publish () with Sys_error detail -> Publish_failed detail
      in
      Ok (Some (Context.version written, outcome))
    in
    if not (confirm ()) then Ok None else
    match prepare_index ~base_path ~keeper_name:keeper_id snapshot with
    | Error outcome -> commit (fun () -> outcome)
    | Ok index ->
      match with_index ~base_path ~keepers_dir ~keeper_name:keeper_id index
              (fun publish -> commit (fun () -> publication (publish ()))) with
      | Ok result -> result
      | Error detail ->
        (* Retention was unavailable before the callback. A valid snapshot
           can still be repaired later. A failed write is never retried. *)
        commit (fun () -> Publish_failed detail)
  in
  Context.commit_with ~store ?observed_sources ?execution_basis ~keepers_dir ~keeper_id
    ~expected_version ~sources pockets

let publish ~base_path ~keepers_dir ~keeper_name (snapshot : Context.snapshot) =
  match publish_classified ~base_path ~keepers_dir ~keeper_name snapshot with
  | Published -> Ok ()
  | Withheld_no_readable_pocket _ -> Error nothing_readable
  | Publish_failed detail -> Error detail

let notice key =
  Prompt_registry.render_prompt_template key []
  |> Result.map (fun text -> Some (String.trim text))


let render_with ~before_retain ?(before_retire = fun () -> ())
    ?(after_repair_publish = fun () -> ())
    ?(artifact_reader_available = true) ~base_path ~keepers_dir ~keeper_name () =
  let unavailable detail =
    Log.Keeper.warn ~keeper_name
      "working context recall unavailable; original intake continues: %s" detail;
    notice Prompt_names.keeper_context_librarian_unavailable
  in
  (* Consult the authority first: an old or corrupt derived index cannot turn
     confirmed empty state into an unavailable state, nor authorize its pointer. *)
  if not artifact_reader_available then notice Prompt_names.keeper_context_librarian_unavailable
  else try
  let config = Workspace.default_config base_path in
  let observed_pin =
    Keeper_recall_artifact.observe_current ~config ~keeper_id:keeper_name ~kind:Librarian
  in
  let empty () =
    before_retire ();
    let retirement =
      try Result.bind observed_pin (fun observed ->
        Keeper_recall_artifact.retire_current ~config ~keeper_id:keeper_name
          ~kind:Librarian observed) with
      | Eio.Cancel.Cancelled _ as error -> raise error
      | Sys_error detail -> Error detail
      | Unix.Unix_error (code, fn, arg) ->
        Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    in
    (match retirement with
     | Ok () -> ()
     | Error detail -> Log.Keeper.warn ~keeper_name
         "working context recall pin retirement failed: %s" detail);
    notice Prompt_names.keeper_context_librarian_empty
  in
  match Context.read ~keepers_dir ~keeper_id:keeper_name with
  | Ok None -> empty ()
  | Error detail -> unavailable detail
  | Ok (Some current) ->
    match shown ~base_path ~keeper_name current with
    | Nothing_stored -> empty ()
    | Nothing_readable { warn = true } -> unavailable nothing_readable
    | Nothing_readable { warn = false } ->
      Log.Keeper.debug ~keeper_name
        "working context recall unavailable (withheld by readership); original intake continues: %s"
        nothing_readable;
      notice Prompt_names.keeper_context_librarian_unavailable
    | Readable readable_context ->
      (* The body is managed guidance over the readable pockets. Guidance that
         does not render is an explicit Error, as it is for the notices, and
         not unavailable context storage. *)
      let* body = artifact_body readable_context in
      (* Which pockets are readable can change while the revision stays, so
         the revision alone does not say the index is current. It is current
         while it points at the bytes the readable pockets render to now. *)
      let readable_sha256 = Agent_core_sha256.digest_string body in
      let names_readable_bytes (index : index) =
        Context.version current = (index.generation, index.revision)
        && Agent_core_sha256.equal index.artifact.sha256 readable_sha256
      in
      let repair () =
        (* The index is a projection, not authority. Repair it without a new
           model pass, even when pending inputs have not changed. Publication
           rechecks generation/revision under the owner lock.
           The index read back is taken on the condition a stored one is.
           Another publication of this revision may have read the pockets
           while a source that is unreadable now still was readable, and it
           can write its index right after this one. *)
        Result.bind (publish ~base_path ~keepers_dir ~keeper_name current) (fun () ->
          after_repair_publish ();
          match read (path ~keepers_dir ~keeper_name) with
          | Ok (Some repaired) when names_readable_bytes repaired -> Ok repaired
          | Ok _ -> Error "working context changed during artifact repair"
          | Error detail -> Error detail)
      in
      let current_index = match read (path ~keepers_dir ~keeper_name) with
        | Ok (Some index) when names_readable_bytes index -> Ok index
        | Ok None | Ok (Some _) | Error _ -> repair ()
      in
      match current_index with
      | Error detail -> unavailable detail
      | Ok index ->
        before_retain ();
        let store = Tool_blob_store.create ~base_path in
        let readable = match Tool_blob_store.fetch store ~sha256:index.artifact.sha256 with
          | Ok (Some _) ->
            (* Refresh history ownership only while this exact index is current. *)
            Result.map (fun () -> index)
              (with_current ~keepers_dir ~keeper_name current (fun () ->
                let file = path ~keepers_dir ~keeper_name in
                File_lock_eio.with_lock file (fun () ->
                  match read file with
                  | Ok (Some observed) when observed = index ->
                    Keeper_recall_artifact.retain ~config:(Workspace.default_config base_path)
                      ~keeper_id:keeper_name ~kind:Librarian ~now:(Time_compat.now ()) index.artifact
                  | Ok _ -> Error "working context index changed before retention"
                  | Error detail -> Error detail)))
          | Ok None | Error _ ->
            repair () in
        (match readable with
         | Error detail -> unavailable detail
         | Ok index ->
           let* guidance = Prompt_registry.render_prompt_template
               Prompt_names.keeper_context_librarian_recall
               ["revision", string_of_int index.revision;
                "pocket_count", string_of_int index.pocket_count;
                "source_count", string_of_int index.source_count;
                "sha256", Agent_core_sha256.to_hex index.artifact.sha256] in
           let* preview = Prompt_registry.render_prompt_template
               Prompt_names.keeper_context_librarian_preview [] in
           Ok (Some (String.trim guidance ^ "\n" ^
             Tool_output.encode_for_agent_core
               (Tool_output.Stored (Tool_output.with_preview index.artifact (String.trim preview))))))

  with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | Sys_error detail -> unavailable detail
  | Unix.Unix_error (code, fn, arg) ->
    unavailable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))

let render =
  render_with ~before_retain:(fun () -> ()) ~before_retire:(fun () -> ())
    ~after_repair_publish:(fun () -> ())

module For_testing = struct
  let render = render_with
end
