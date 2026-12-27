open Result.Syntax
open World_memory_types

type batch_report =
  { upserted_facts : world_fact list
  ; edges_added : world_edge list
  ; digest : world_digest
  ; digest_changed : bool
  }

(* The shared ledger claim each proposer's source facts were classified
   into, read once per batch off the caller's domain (RFC
   world-promotion-joins-the-ledger-claim §3.1). A source fact maps to its
   ledger fact by its Keeper and its ordinary memory id. A promotion names a
   claim when its classified sources name exactly one claim and none sits in a
   conflict; otherwise it keeps the text identity. A ledger that cannot be read
   names no claim. *)
let shared_claims ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  match Workspace_memory_ledger.load ~base_path with
  | Error detail ->
    Log.Server.warn "world_memory promotions read no shared ledger: %s" detail;
    fun ~keeper_id:_ ~source_fact_ids:_ -> None
  | Ok ledger ->
    let by_source =
      List.fold_left
        (fun map (fact, disposition) ->
           match (fact : Workspace_memory_ledger.fact_ref) with
           | Workspace_memory_ledger.Ordinary { keeper_id; claim_sha256 } ->
             let memory_id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
             Hashtbl.replace map (keeper_id, memory_id) disposition;
             map
           | Workspace_memory_ledger.Source_bound _ -> map)
        (Hashtbl.create 1024)
        (Workspace_memory_ledger.dispositions ledger)
    in
    let corroborated = Hashtbl.create 1024 in
    List.iter
      (fun (provenance : Workspace_memory_ledger.claim_provenance) ->
         Hashtbl.replace corroborated provenance.claim_id
           (match provenance.stage with
            | Workspace_memory_ledger.Observed -> false
            | Workspace_memory_ledger.Consolidated | Workspace_memory_ledger.Crystallized -> true))
      (Workspace_memory_ledger.all_claim_provenance ledger);
    fun ~keeper_id ~source_fact_ids ->
      let dispositions =
        List.filter_map (fun source -> Hashtbl.find_opt by_source (keeper_id, source)) source_fact_ids
      in
      let in_conflict =
        List.exists
          (function
            | Workspace_memory_ledger.Conflict_member _ -> true
            | Workspace_memory_ledger.Claim_member _ | Workspace_memory_ledger.Excluded _ -> false)
          dispositions
      in
      let claims =
        List.filter_map
          (function
            | Workspace_memory_ledger.Claim_member claim_id -> Some claim_id
            | Workspace_memory_ledger.Conflict_member _ | Workspace_memory_ledger.Excluded _ -> None)
          dispositions
        |> List.sort_uniq String.compare
      in
      match in_conflict, claims with
      | false, [ claim_id ] ->
        Some { claim_id; corroborated = Option.value ~default:false (Hashtbl.find_opt corroborated claim_id) }
      | true, _ | false, ([] | _ :: _ :: _) -> None

let process_promotions_sync ~base_path ~now ~keeper_id promotions =
  let* upserted_facts, edges_added, digest, digest_changed =
    World_memory_promotion.apply ~base_path ~now ~keeper_id
      ~shared_claim:(shared_claims ~base_path) promotions
  in
  Ok { upserted_facts; edges_added; digest; digest_changed }
;;

let fold_shared_claims_sync ~base_path ~now =
  World_memory_promotion.fold ~base_path ~now ~shared_claim:(shared_claims ~base_path)
;;

let builtin_mcp_resource_inputs : World_memory_index.input list =
  [ { entry_id = "resource:world-memory-claims"
    ; kind = Mcp_resource
    ; title = "World Memory Claims"
    ; uri = "masc://world-memory/claims"
    ; summary = "Lock-free MVCC World Memory facts, edges, and provenance"
    ; facets = [ "mcp_resource"; "world_memory" ]
    ; sha256 = None
    }
  ; { entry_id = "resource:world-memory-digest"
    ; kind = Mcp_resource
    ; title = "World Memory Digest"
    ; uri = "masc://world-memory/digest"
    ; summary = "Immutable compiled World Memory digest revision"
    ; facets = [ "mcp_resource"; "world_memory" ]
    ; sha256 = None
    }
  ; { entry_id = "resource:world-memory-index"
    ; kind = Mcp_resource
    ; title = "World Memory Unified Index"
    ; uri = "masc://world-memory/index"
    ; summary = "Unified index of workspace Wiki pages, published Artifacts, and MCP Resources"
    ; facets = [ "mcp_resource"; "world_memory" ]
    ; sha256 = None
    }
  ; { entry_id = "resource:world-memory-log"
    ; kind = Mcp_resource
    ; title = "World Memory Change Log"
    ; uri = "masc://world-memory/log"
    ; summary = "Sequential audit trail of World Memory mutations"
    ; facets = [ "mcp_resource"; "world_memory" ]
    ; sha256 = None
    }
  ]
;;

(* Collect all Wiki pages under .masc/wiki/ and explicitly published workspace
   artifacts under .masc/artifacts/ (NEVER internal .masc/tool_blobs/ shards)
   inside ONE off-domain Domain_pool job so zero filesystem I/O runs on the
   main Eio domain. The sync prunes every row that is not named here, so a
   folder that does not list is an error, not an empty one, and a file that is
   there and did not open is answered apart: its entry id and the reason. *)
let collect_index_inputs_off_domain ~base_path
  : (World_memory_index.input list * (string * string) list, string) result
  =
  Domain_pool_ref.submit_io_or_inline ~name:"world_curator.collect_index_inputs" (fun () ->
    let* paths =
      match Tool_wiki.list_pages ~base_path with
      | paths -> Ok paths
      | exception Sys_error detail -> Error detail
    in
    let wiki =
      List.filter_map
        (fun path ->
           let file = Filename.basename path in
           let topic =
             if Filename.check_suffix file ".md" then Filename.chop_suffix file ".md" else file
           in
           let entry_id = "wiki:" ^ topic in
           (* Re-verify lstat S_REG + O_NOFOLLOW + max_page_bytes at read time so
              a symlink swap between list_pages and read can never disclose host
              files or cause unbounded memory allocation. *)
           match Tool_wiki.read_page path with
           | Error Tool_wiki.Gone -> None
           | Error (Tool_wiki.Unopened reason) -> Some (Either.Right (entry_id, reason))
           | Ok raw ->
             let sha = Agent_core_sha256.hex raw in
             let title, summary, facets =
               match Tool_wiki.parse_frontmatter raw with
               | Ok fm ->
                 ( (fm.title :> string)
                 , (fm.summary :> string)
                 , List.map (fun (t : Tool_wiki.Tag.t) -> (t :> string)) fm.tags )
               | Error _ -> topic, "Workspace wiki page", [ "wiki" ]
             in
             Some
               (Either.Left
                  { World_memory_index.entry_id
                  ; kind = Wiki_page
                  ; title
                  ; uri = "masc://wiki/" ^ topic
                  ; summary
                  ; facets
                  ; sha256 = Some sha
                  }))
        paths
    in
    let artifacts_dir =
      Filename.concat (Filename.concat base_path Common.masc_dirname) "artifacts"
    in
    let* names =
      match Unix.lstat artifacts_dir with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
      | exception Unix.Unix_error (error, operation, _) ->
        Error
          (Printf.sprintf "%s: %s: %s" artifacts_dir operation (Unix.error_message error))
      | (_ : Unix.stats) ->
        (match Sys.readdir artifacts_dir with
         | names ->
           Ok
             (Array.to_list names
              |> List.filter (fun name -> not (String.starts_with ~prefix:"." name))
              |> List.sort String.compare)
         | exception Sys_error detail -> Error detail)
    in
    let artifacts =
      List.filter_map
        (fun name ->
           let full = Filename.concat artifacts_dir name in
           let entry_id = "artifact:" ^ name in
           match Unix.lstat full with
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
           | exception Unix.Unix_error (error, operation, _) ->
             Some
               (Either.Right
                  (entry_id, Printf.sprintf "%s: %s" operation (Unix.error_message error)))
           | { Unix.st_kind = Unix.S_REG; st_size; st_mtime; _ } ->
             let fingerprint =
               Printf.sprintf "%s|%d|%.6f" name st_size st_mtime
               |> Agent_core_sha256.digest_string
               |> Agent_core_sha256.to_hex
             in
             Some
               (Either.Left
                  { World_memory_index.entry_id
                  ; kind = Artifact
                  ; title = name
                  ; uri = "masc://artifacts/" ^ name
                  ; summary = Printf.sprintf "Published workspace artifact (%d bytes)" st_size
                  ; facets = [ "artifact"; "published" ]
                  ; sha256 = Some fingerprint
                  })
           | { Unix.st_kind =
                 (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK)
             ; _
             } -> None)
        names
    in
    let read, unread = List.partition_map Fun.id (wiki @ artifacts) in
    Ok (read @ builtin_mcp_resource_inputs, unread))
;;

let sync_wiki_and_artifacts_sync_detailed ~base_path ~now () =
  let* inputs, unread = collect_index_inputs_off_domain ~base_path in
  List.iter
    (fun (entry_id, reason) ->
       Log.Server.warn "world_memory curator index sync kept %s, which did not open: %s"
         entry_id reason)
    unread;
  let* upserted, _, digest, digest_changed =
    World_memory_index.sync ~base_path ~now ~actor:"world_curator"
      ~unread:(List.map fst unread) inputs
    |> Result.map_error World_memory_db.error_to_string
  in
  Ok (upserted, digest, digest_changed)
;;

let sync_wiki_and_artifacts_sync ~base_path ~now () =
  let* upserted, digest, (_ : bool) =
    sync_wiki_and_artifacts_sync_detailed ~base_path ~now ()
  in
  Ok (upserted, digest)
;;

type msg =
  | Promotions of
      { keeper_id : string
      ; promotions : Librarian_lifecycle.world_promotion list
      }
  | Sync_index
  | Fold_shared_claims
  | Flush of unit Eio.Promise.u

(* [fold_queued] is true while a [Fold_shared_claims] waits in the mailbox: a
   fold reads the ledger when it runs, so one queued fold answers every
   ledger change made before it starts. *)
type t =
  { mailbox : msg Eio.Stream.t
  ; fold_queued : bool Atomic.t
  }

let start ~sw ~base_path ~now ~on_updated =
  let mailbox = Eio.Stream.create 256 in
  let fold_queued = Atomic.make false in
  let notify () =
    try on_updated () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Log.Server.warn "world_memory curator on_updated callback failed: %s"
        (Printexc.to_string exn)
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      let handle_message = function
        | Promotions { keeper_id; promotions } ->
          (match process_promotions_sync ~base_path ~now:(now ()) ~keeper_id promotions with
           | Ok report when report.digest_changed -> notify ()
           | Ok _ -> ()
           | Error err ->
             Log.Server.warn "world_memory curator promotion batch failed (%s): %s"
               keeper_id (World_memory_db.error_to_string err))
        | Sync_index ->
          (match sync_wiki_and_artifacts_sync_detailed ~base_path ~now:(now ()) () with
           | Ok (_, _, true) -> notify ()
           | Ok (_, _, false) -> ()
           | Error detail ->
             Log.Server.warn "world_memory curator index sync failed: %s" detail)
        | Fold_shared_claims ->
          Atomic.set fold_queued false;
          (match fold_shared_claims_sync ~base_path ~now:(now ()) with
           | Ok (_, true) -> notify ()
           | Ok (_, false) -> ()
           | Error err ->
             Log.Server.warn "world_memory curator shared claim fold failed: %s"
               (World_memory_db.error_to_string err))
        | Flush reply -> Eio.Promise.resolve reply ()
      in
      let msg = Eio.Stream.take mailbox in
      (try handle_message msg with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Server.warn "world_memory curator fiber recovered from exception: %s"
           (Printexc.to_string exn);
         (match msg with
          | Flush reply -> ignore (Eio.Promise.try_resolve reply () : bool)
          | Promotions _ | Sync_index | Fold_shared_claims -> ()));
      loop ()
    in
    loop ());
  { mailbox; fold_queued }
;;

let enqueue_promotions t ~keeper_id promotions =
  match promotions with
  | [] -> ()
  | _ :: _ -> Eio.Stream.add t.mailbox (Promotions { keeper_id; promotions })
;;

let enqueue_index_sync t = Eio.Stream.add t.mailbox Sync_index

let enqueue_shared_claim_fold t =
  if Atomic.compare_and_set t.fold_queued false true
  then Eio.Stream.add t.mailbox Fold_shared_claims
;;

let flush t =
  let done_, resolve = Eio.Promise.create () in
  Eio.Stream.add t.mailbox (Flush resolve);
  Eio.Promise.await done_
;;
