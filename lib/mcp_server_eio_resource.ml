(** Mcp_server_eio_resource — Resource reading handler

    Extracted from mcp_server_eio.ml.
    Handles resources/read JSON-RPC method for MASC resources.
*)

(* The wiki resource ids. The topic form carries the separator so a name
   like [wikifoo] is not read as the topic [foo]. *)
let wiki_index_id = "wiki"
let wiki_index_json_id = "wiki.json"
let wiki_topic_prefix = "wiki/"

(* The wiki's append-only log is one of its two own files, so it is not in
   [Tool_wiki.list_pages]. It is read as [masc://wiki/log]. [log] is a
   reserved page name, so no page can take that URI. *)
let wiki_log_topic = Filename.chop_suffix Wiki_journal.log_file ".md"

let make_response = Mcp_transport_protocol.make_response

let public_tool_help_schemas () =
  Config.visible_tool_schemas ()

(* Resource projections use the synchronous Workspace/Fs_compat APIs.  Keep
   those reads off the cooperative Eio domain; Session actor access remains on
   the calling fiber because it may yield through the registry mailbox. *)
let run_blocking_resource_io f = Systhread_host.run ~label:"mcp-resource-io" f

let run_blocking_resource_result f =
  run_blocking_resource_io (fun () ->
    try f () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Sys_error detail -> Error (Mcp_error_code.Internal_error, detail)
    | Unix.Unix_error (err, fn, arg) ->
      Error (Mcp_error_code.Internal_error, Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message err)))
;;

type resource_target =
  | Tool_help_index
  | Tool_help of string
  | Status_markdown
  | Status_json
  | Tasks_markdown
  | Tasks_json
  | Who_markdown
  | Who_json
  | Messages_markdown
  | Messages_json
  | Events_markdown
  | Events_json
  | Wiki_index_markdown
  | Wiki_index_json
  | Wiki_page_markdown of string
  | Wiki_page_json of string
  | World_memory_claims
  | World_memory_digest
  | World_memory_index
  | World_memory_fact of string
  | World_memory_log
  | Keeper_memory of string
  | Keeper_memory_health of string
  | Attachment of string
  | Unknown of string

let world_memory_claims_uri = "masc://world-memory/claims"
let world_memory_digest_uri = "masc://world-memory/digest"
let world_memory_index_uri = "masc://world-memory/index"
let world_memory_log_uri = "masc://world-memory/log"

let parse_resource_target resource_id =
  match resource_id with
  | "tool-help-index" -> Tool_help_index
  | s when String.starts_with ~prefix:"tool-help/" s ->
    let prefix_len = String.length "tool-help/" in
    Tool_help (String.sub s prefix_len (String.length s - prefix_len))
  | "status" -> Status_markdown
  | "status.json" -> Status_json
  | "tasks" -> Tasks_markdown
  | "tasks.json" -> Tasks_json
  | "who" -> Who_markdown
  | "who.json" -> Who_json
  | "messages" -> Messages_markdown
  | "messages.json" -> Messages_json
  | "events" -> Events_markdown
  | "events.json" -> Events_json
  | s when String.equal s wiki_index_id -> Wiki_index_markdown
  | s when String.equal s wiki_index_json_id -> Wiki_index_json
  | s when String.starts_with ~prefix:wiki_topic_prefix s ->
    let prefix_len = String.length wiki_topic_prefix in
    let rest = String.sub s prefix_len (String.length s - prefix_len) in
    if String.equal rest "" then Wiki_index_markdown
    else if Filename.check_suffix rest ".json" then
      let topic = Filename.chop_suffix rest ".json" in
      if String.equal topic "" then Wiki_index_json else Wiki_page_json topic
    else
      Wiki_page_markdown rest
  | "world-memory/claims" -> World_memory_claims
  | "world-memory/digest" -> World_memory_digest
  | "world-memory/index" -> World_memory_index
  | "world-memory/log" -> World_memory_log
  | s ->
    (match String.split_on_char '/' s with
     | [ "world-memory"; "facts"; raw_id ] when raw_id <> "" ->
       World_memory_fact (Uri.pct_decode raw_id)
     | [ "keepers"; raw_keeper; "memory" ] when raw_keeper <> "" ->
       Keeper_memory (Uri.pct_decode raw_keeper)
     | [ "keepers"; raw_keeper; "memory"; "health" ] when raw_keeper <> "" ->
       Keeper_memory_health (Uri.pct_decode raw_keeper)
     | [ "attachments"; raw_id ] when raw_id <> "" ->
       Attachment (Uri.pct_decode raw_id)
     | _ -> Unknown resource_id)
;;

let session_resource_notifier : (uri:string -> unit) option Atomic.t = Atomic.make None

let register_session_resource_notifier fn =
  Atomic.set session_resource_notifier (Some fn)
;;

let notify_resource_updated uris =
  List.iter
    (fun uri ->
       let notification =
         Mcp_transport_protocol.jsonrpc_notification
           "notifications/resources/updated"
           ~params:(`Assoc [ "uri", `String uri ])
       in
       Mcp_subscriptions.notify_resource_updated ~uri notification;
       match Atomic.get session_resource_notifier with
       | Some notify -> notify ~uri
       | None -> ())
    uris
;;

let notify_world_memory_updated () =
  notify_resource_updated
    [ world_memory_claims_uri
    ; world_memory_digest_uri
    ; world_memory_index_uri
    ; world_memory_log_uri
    ]
;;

let parse_keeper_name keeper =
  match Keeper_id.Keeper_name.of_string keeper with
  | Ok name -> Ok name
  | Error msg ->
    Error
      ( Mcp_error_code.Invalid_params
      , Printf.sprintf "Invalid keeper name: %S (%s)" keeper msg )
;;

let briefing_to_json = function
  | Error detail -> `Assoc [ "status", `String "unavailable"; "detail", `String detail ]
  | Ok Workspace_memory_briefing.Missing -> `Assoc [ "status", `String "pending" ]
  | Ok (Workspace_memory_briefing.Current summary) ->
    `Assoc
      [ "status", `String "current"
      ; "text", `String summary.text
      ; "source_ids", `List (List.map (fun id -> `String id) summary.source_ids)
      ]
  | Ok (Workspace_memory_briefing.Stale summary) ->
    `Assoc
      [ "status", `String "stale"
      ; "text", `String summary.text
      ; "source_ids", `List (List.map (fun id -> `String id) summary.source_ids)
      ]
;;

let authorize_world_memory_log_reader (sender : Request_principal.t) =
  match sender.role with
  | Masc_domain.Admin -> Ok ()
  | Masc_domain.Worker | Masc_domain.Player ->
    Error
      ( Mcp_error_code.Insufficient_scope
      , "World memory change log resource requires admin permission" )
;;

(* Whether the caller of this request reads what the Keeper of this name keeps
   to itself. Every row below that belongs to one Keeper is shown by this
   answer (RFC keeper-events-reach-their-readers D7). *)
let reads_keeper ~(sender : Request_principal.t) keeper =
  Keeper_access.check_in_process
    ~caller:(Keeper_access.Caller sender.caller)
    ~scope:Keeper_access_scope.Private_read
    ~keeper
;;

let reads_scope ~sender (scope : World_memory_types.scope) =
  match World_memory_types.private_scope_owner scope with
  | None -> true
  | Some owner -> reads_keeper ~sender owner
;;

(* The evidence of a change names whose fact it is. A row written before
   changes kept their evidence does not, so it is shown to nobody. *)
let reads_change ~sender (event : World_memory_types.change_event) =
  match event.evidence with
  | Some (World_memory_types.Fact_written { previous; current }) ->
    reads_scope ~sender current.version_scope
    && Option.fold
         ~none:true
         ~some:(fun (version : World_memory_types.fact_version) ->
           reads_scope ~sender version.version_scope)
         previous
  | Some
      (World_memory_types.Edge_written
        { from_scope; to_scope; from_fact_id = (_ : string); to_fact_id = (_ : string) }) ->
    reads_scope ~sender from_scope && reads_scope ~sender to_scope
  | None ->
    (match event.kind with
     | World_memory_types.Index_upserted | World_memory_types.Digest_committed -> true
     | World_memory_types.Fact_upserted
     | World_memory_types.Fact_lifecycle_changed
     | World_memory_types.Edge_added -> false)
;;

let reads_fact_ref ~sender (fact_ref : Workspace_memory_ledger.fact_ref) =
  match fact_ref with
  | Workspace_memory_ledger.Ordinary { keeper_id; _ }
  | Workspace_memory_ledger.Source_bound { keeper_id; _ } -> reads_keeper ~sender keeper_id
;;

(* The curator's log entry about one classified fact carries its reference; an
   entry about a claim, a conflict or the briefing carries none. *)
let reads_ledger_change ~sender (entry : Workspace_memory_log.change_entry) =
  match Json_util.assoc_member_opt "fact" entry.payload with
  | None -> true
  | Some fact_ref ->
    (match Workspace_memory_ledger.fact_ref_of_json fact_ref with
     | Ok fact_ref -> reads_fact_ref ~sender fact_ref
     | Error (_ : string) -> false)
;;

(* Storage read/decode errors have no narrower variant in [Mcp_error_code.t]
   than [Internal_error] (unlike malformed URIs or unknown keepers, which use
   [Invalid_params]). *)
let read_world_memory_mvcc_claims_json ~sender ~base_path =
  match World_memory_store.read_snapshot ~include_inactive:false ~base_path () with
  | Ok { facts; edges; digest = digest_opt; _ } ->
    let visible_facts =
      facts
      |> List.filter (fun (f : World_memory_types.world_fact) -> reads_scope ~sender f.scope)
      |> List.map (World_memory_types.scrub_fact ~reads_keeper:(reads_keeper ~sender))
    in
    let visible_ids =
      List.fold_left
        (fun acc (f : World_memory_types.world_fact) ->
           Set_util.StringSet.add f.fact_id acc)
        Set_util.StringSet.empty
        visible_facts
    in
    let visible_edges =
      List.filter
        (fun (e : World_memory_types.world_edge) ->
           Set_util.StringSet.mem e.from_fact_id visible_ids
           && Set_util.StringSet.mem e.to_fact_id visible_ids)
        edges
    in
    let digest_json =
      match digest_opt with
      | None -> `Assoc [ "status", `String "pending" ]
      | Some d ->
        `Assoc
          [ "status", `String "current"
          ; "digest_revision", `Int d.digest_revision
          ; "digest_sha256", `String d.digest_sha256
          ; "text", `String d.rendered
          ]
    in
    Ok
      (`Assoc
         [ "status", `String "available"
         ; "backend", `String "sqlite_wal_mvcc"
         ; "fact_count", `Int (List.length visible_facts)
         ; "claims", `List (List.map World_memory_types.world_fact_to_json visible_facts)
         ; "edges", `List (List.map World_memory_types.world_edge_to_json visible_edges)
         ; "briefing", digest_json
         ])
  | Error err ->
    Error (Mcp_error_code.Internal_error, World_memory_store.error_to_string err)
;;

let read_world_memory_digest_json ~base_path =
  match World_memory_store.latest_digest ~base_path with
  | Error err -> Error (Mcp_error_code.Internal_error, World_memory_store.error_to_string err)
  | Ok None ->
    Ok
      (`Assoc
         [ "status", `String "missing"
         ; "backend", `String "sqlite_wal_mvcc"
         ; "digest", `Null
         ])
  | Ok (Some digest) ->
    Ok
      (`Assoc
         [ "status", `String "available"
         ; "backend", `String "sqlite_wal_mvcc"
         ; "digest", World_memory_types.world_digest_to_json digest
         ])
;;

let read_world_memory_index_json ~base_path =
  match World_memory_store.list_index ~base_path () with
  | Error err -> Error (Mcp_error_code.Internal_error, World_memory_store.error_to_string err)
  | Ok entries ->
    Ok
      (`Assoc
         [ "status", `String (if entries = [] then "empty" else "available")
         ; "backend", `String "sqlite_wal_mvcc"
         ; "count", `Int (List.length entries)
         ; "entries", `List (List.map World_memory_types.index_entry_to_json entries)
         ])
;;

let read_world_memory_fact_json ~sender ~base_path ~fact_id =
  match
    World_memory_store.read_fact_with_edges ~include_inactive:false
      ~visible_scope:(reads_scope ~sender) ~base_path ~fact_id ()
  with
  | Error err ->
    Error (Mcp_error_code.Internal_error, World_memory_store.error_to_string err)
  | Ok None -> Ok None
  | Ok (Some (fact, edges)) ->
    if not (reads_scope ~sender fact.scope)
    then
      Error
        ( Mcp_error_code.Insufficient_scope
        , "World memory fact scope is restricted to those who read its owning keeper" )
    else
      let scrubbed =
        World_memory_types.scrub_fact ~reads_keeper:(reads_keeper ~sender) fact
      in
      Ok
        (Some
           (`Assoc
              [ "status", `String "available"
              ; "backend", `String "sqlite_wal_mvcc"
              ; "fact", World_memory_types.world_fact_to_json scrubbed
              ; "edges", `List (List.map World_memory_types.world_edge_to_json edges)
              ]))
;;

let read_world_memory_mvcc_log_json ~sender ~since_seq ~limit ~base_path =
  match World_memory_store.read_change_log ~base_path ~since_seq ~limit with
  | Error err -> Error (Mcp_error_code.Internal_error, World_memory_store.error_to_string err)
  | Ok (events, last_seq) ->
    (* The cursor passes the withheld changes too, so a page that shows none
       still leads to the next one. *)
    let next_since_seq =
      match List.rev events with
      | last :: _ -> last.seq
      | [] -> since_seq
    in
    let shown = List.filter (reads_change ~sender) events in
    Ok
      (`Assoc
         [ "schema", `String "world.memory.log.v2"
         ; "backend", `String "sqlite_wal_mvcc"
         ; "last_committed_seq", `Int last_seq
         ; "since_seq", `Int since_seq
         ; "limit", `Int limit
         ; "has_more", `Bool (next_since_seq < last_seq)
         ; "next_since_seq", `Int next_since_seq
         ; "withheld_change_count", `Int (List.length events - List.length shown)
         ; "committed_changes", `List (List.map World_memory_types.change_event_to_json shown)
         ])
;;

let rec read_world_memory_claims_json ?(attempt = 1) ~sender ~briefing_template ~base_path () =
  match Workspace_memory_ledger.observe_with_briefing_template ~briefing_template ~base_path with
  | Workspace_memory_ledger.Missing ->
    Ok
      (`Assoc
        [ "status", `String "missing"
        ; "claims", `List []
        ; "conflicts", `List []
        ; "briefing", `Assoc [ "status", `String "missing" ]
        ])
  | Workspace_memory_ledger.Unavailable detail ->
    Error (Mcp_error_code.Internal_error, detail)
  | Workspace_memory_ledger.Available descriptor ->
    (match Workspace_memory_ledger.load ~base_path with
     | Error detail -> Error (Mcp_error_code.Internal_error, detail)
     | Ok ledger ->
       if not (String.equal (Workspace_memory_ledger.sha256 ledger) descriptor.ledger_sha256)
       then
         if attempt < 2 then
           read_world_memory_claims_json ~attempt:(attempt + 1) ~sender ~briefing_template ~base_path ()
         else
           Error (Mcp_error_code.Internal_error, "workspace ledger changed during the read")
       else
         let module String_map = Map.Make (String) in
         let add_member map id fact_ref =
           if reads_fact_ref ~sender fact_ref
           then
             let prev = Option.value ~default:[] (String_map.find_opt id map) in
             String_map.add id (Workspace_memory_ledger.fact_ref_to_json fact_ref :: prev) map
           else map
         in
         let claim_members, conflict_members =
           List.fold_left
             (fun (cm, xm) (fact_ref, disp) ->
                match disp with
                | Workspace_memory_ledger.Claim_member id -> add_member cm id fact_ref, xm
                | Workspace_memory_ledger.Conflict_member id -> cm, add_member xm id fact_ref
                | Workspace_memory_ledger.Excluded _ -> cm, xm)
             (String_map.empty, String_map.empty)
             (Workspace_memory_ledger.dispositions ledger)
         in
         let claims_json =
           Workspace_memory_ledger.all_claim_provenance ledger
           |> List.map (fun (prov : Workspace_memory_ledger.claim_provenance) ->
                let members =
                  Option.value ~default:[] (String_map.find_opt prov.claim_id claim_members)
                  |> List.rev
                in
                `Assoc
                  [ "id", `String prov.claim_id
                  ; "text", `String prov.claim
                  ; "stage",
                    `String (Workspace_memory_ledger.corroboration_stage_to_string prov.stage)
                  ; "support_count", `Int prov.support_count
                  ; "supporting_keepers",
                    `List (List.map (fun k -> `String k) prov.supporting_keepers)
                  ; "has_source_bound", `Bool prov.has_source_bound
                  ; "members", `List members
                  ])
         in
         let conflicts_json =
           Workspace_memory_ledger.conflicts ledger
           |> List.map (fun (id, text) ->
                let members =
                  Option.value ~default:[] (String_map.find_opt id conflict_members)
                  |> List.rev
                in
                `Assoc [ "id", `String id; "text", `String text; "members", `List members ])
         in
         Ok
           (`Assoc
             [ "status", `String "available"
             ; "ledger_sha256", `String descriptor.ledger_sha256
             ; "classified_count", `Int descriptor.classified_count
             ; "excluded_count", `Int descriptor.excluded_count
             ; "claims", `List claims_json
             ; "conflicts", `List conflicts_json
             ; "briefing", briefing_to_json descriptor.briefing
             ]))
;;

let default_world_memory_log_limit = 100
let max_world_memory_log_limit = 500

let take_prefix_rev_rem n items =
  let rec loop acc left = function
    | [] -> List.rev acc, []
    | rest when left <= 0 -> List.rev acc, rest
    | item :: rest -> loop (item :: acc) (left - 1) rest
  in
  loop [] n items
;;

let read_world_memory_log_json ~sender ~since_seq ~limit ~base_path =
  let log_path = Workspace_memory_log.log_path ~base_path in
  match Workspace_memory_log.recover_file ~path:log_path with
  | Error err -> Error (Mcp_error_code.Internal_error, Workspace_memory_log.error_to_string err)
  | Ok report ->
    let total_committed_changes = List.length report.committed_changes in
    let filtered =
      List.filter
        (fun (entry : Workspace_memory_log.change_entry) -> entry.seq > since_seq)
        report.committed_changes
    in
    let page_entries, remaining = take_prefix_rev_rem limit filtered in
    let has_more = remaining <> [] in
    let next_since_seq =
      match List.rev page_entries with
      | last :: _ -> last.seq
      | [] -> since_seq
    in
    let shown = List.filter (reads_ledger_change ~sender) page_entries in
    let committed_changes =
      List.map
        (fun entry -> Workspace_memory_log.record_to_yojson (Workspace_memory_log.Change entry))
        shown
    in
    let incomplete_batches =
      List.map
        (fun (h : Workspace_memory_log.batch_header) ->
           `Assoc
             [ "batch_id", `String h.batch_id
             ; "author", `String h.author
             ; "started_at", `String h.started_at
             ; "expected_changes", `Int h.expected_changes
             ])
        report.incomplete_batches
    in
    Ok
      (`Assoc
        [ "schema", `String "workspace.memory.log.v1"
        ; "last_committed_seq", `Int report.last_committed_seq
        ; "since_seq", `Int since_seq
        ; "limit", `Int limit
        ; "total_committed_changes", `Int total_committed_changes
        ; "has_more", `Bool has_more
        ; "next_since_seq", `Int next_since_seq
        ; "withheld_change_count", `Int (List.length page_entries - List.length shown)
        ; "committed_changes", `List committed_changes
        ; "incomplete_batches", `List incomplete_batches
        ; "aborted_batches", `List (List.map (fun id -> `String id) report.aborted_batches)
        ])
;;

let regular_toml_exists ~keepers_dir ~keeper =
  match Unix.stat (Filename.concat keepers_dir (keeper ^ ".toml")) with
  | { Unix.st_kind = Unix.S_REG; _ } -> true
  | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> false
  | exception Unix.Unix_error _ -> false
;;

let keeper_exists_hint ~keepers_dir ~keeper ~ordinary ~source_bound =
  regular_toml_exists ~keepers_dir ~keeper
  || (match ordinary with
      | Keeper_memory_os_current.No_snapshot -> false
      | Readable _ | Undecodable _ | Io_unreadable _ -> true)
  || (match source_bound with
      | Ok None -> false
      | Ok (Some _) | Error _ -> true)
  || Sys.file_exists (Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper)
  || Sys.file_exists (Keeper_memory_os_events.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper)
;;

(* Must run on an Eio fiber (not in [run_blocking_resource_io]), because
   [Board_dispatch.read_post_for_evidence] acquires an [Eio.Mutex]. *)
let filter_ordinary_snapshot_for_reader
      ?base_path
      ~(reader : Masc_board_handlers.Board_access.reader)
      (snap : Keeper_memory_os_current.t)
  : Keeper_memory_os_current.t * int
  =
  if Masc_board_handlers.Board_access.is_operator reader
  then snap, 0
  else (
    let store_ready =
      match Board_dispatch.started (), base_path with
      | None, _ -> false
      | Some _, None -> true
      | Some store, Some base_path ->
        Result.is_ok (Board_dispatch.check_store_workspace ~base_path store)
    in
    let board_cache : (string, bool) Hashtbl.t = Hashtbl.create 16 in
    let can_read_post_id (pid : Board_types.Post_id.t) =
      let key = Board_types.Post_id.to_string pid in
      match Hashtbl.find_opt board_cache key with
      | Some ok -> ok
      | None ->
        let ok =
          store_ready
          &&
          match Board_dispatch.read_post_for_evidence ~reader ~post_id:key with
          | Ok _ -> true
          | Error _ -> false
        in
        Hashtbl.add board_cache key ok;
        ok
    in
    let open Keeper_memory_os_types in
    let fact_basis_directly_readable (fact : fact) =
      match fact.basis with
      | Observed Transcript -> true
      | Observed (Personal _) -> false
      | Observed (Board { post_id; comment_id = (_ : Board_types.Comment_id.t option) }) ->
        can_read_post_id post_id
      | Derived (_ : derivation list) -> true
    in
    let pass1_facts = List.filter fact_basis_directly_readable snap.facts in
    let surviving_facts, _dropped_derived =
      Keeper_memory_os_support_core.maintain_supported_facts pass1_facts
    in
    let surviving_ids =
      List.fold_left
        (fun acc fact -> Set_util.StringSet.add (memory_id fact) acc)
        Set_util.StringSet.empty
        surviving_facts
    in
    let added =
      List.filter
        (fun fact -> Set_util.StringSet.mem (memory_id fact) surviving_ids)
        snap.change.added
    in
    let fact_history_readable (fact : fact) =
      match fact.basis with
      | Observed Transcript -> true
      | Observed (Personal _) -> false
      | Observed (Board { post_id; comment_id = (_ : Board_types.Comment_id.t option) }) ->
        can_read_post_id post_id
      | Derived derivations ->
        Keeper_memory_os_support_core.derivations_supported surviving_ids derivations
    in
    let removed = List.filter fact_history_readable snap.change.removed in
    let invalidated =
      List.filter
        (fun (inv : Keeper_memory_os_current.support_invalidation) ->
           match inv.fact.basis with
           | Observed Transcript -> true
           | Observed (Personal _) -> false
           | Observed (Board { post_id; comment_id = (_ : Board_types.Comment_id.t option) }) ->
             can_read_post_id post_id
           | Derived (_ : derivation list) -> false)
        snap.change.invalidated
    in
    let retained = max 0 (List.length surviving_facts - List.length added) in
    let change : Keeper_memory_os_current.change =
      { added; removed; retained; invalidated }
    in
    let withheld_count = List.length snap.facts - List.length surviving_facts in
    { snap with facts = surviving_facts; change }, withheld_count)
;;

let authorize_keeper_memory_caller ~resource_label ~sender ~keeper =
  if reads_keeper ~sender (Keeper_id.Keeper_name.to_string keeper)
  then Ok ()
  else
    Error
      ( Mcp_error_code.Insufficient_scope
      , resource_label ^ ": " ^ Keeper_access.denial_to_string Keeper_access.Denied_access )
;;

(* The board reader a keeper-memory read acts as: the one Keeper named in the
   request. A workspace Admin is an operations role, not a reader of every
   [Direct] post (Board_access.Workspace_member), so handing an Admin the
   [Operator] reader here would reopen the delivery bypass that N2-B1 closed on
   the HTTP and MCP tool paths. Missing readership metadata stays fail-closed. *)
let keeper_memory_board_reader ~config ~keeper =
  match Keeper_meta_store.read_effective_meta_presence config keeper with
  | Ok (Keeper_meta_store.Meta_present meta) ->
    Ok (Keeper_board_audience.reader_for_keeper meta)
  | Ok (Keeper_meta_store.Meta_absent | Keeper_meta_store.Meta_not_current _) | Error _ ->
    Error (Mcp_error_code.Insufficient_scope, "Keeper readership metadata unavailable")
;;

(* The caller was let in by [authorize_keeper_memory_caller]. *)
let read_keeper_memory_inputs_blocking ~config ~keeper =
  let keeper_str = Keeper_id.Keeper_name.to_string keeper in
  let base_path = config.Workspace.base_path in
  match keeper_memory_board_reader ~config ~keeper:keeper_str with
  | Error _ as err -> err
  | Ok reader ->
    let binding = Keeper_memory_writers.binding ~base_path in
    let keepers_dir = binding.keepers_dir in
    let ordinary = Keeper_memory_os_current.read_classified ~keepers_dir ~keeper_id:keeper_str in
    let source_bound =
      Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper_str
    in
    if not (Keeper_memory_writers.current ~base_path binding)
    then Error (Mcp_error_code.Internal_error, "memory_store_changed")
    else if not (keeper_exists_hint ~keepers_dir ~keeper:keeper_str ~ordinary ~source_bound)
    then Ok None
    else (
      match ordinary with
      | Keeper_memory_os_current.Undecodable { rejection } ->
        Log.Server.warn "keeper ordinary memory undecodable (%s): %s" keeper_str rejection;
        Error (Mcp_error_code.Internal_error, "keeper ordinary memory snapshot undecodable")
      | Keeper_memory_os_current.Io_unreadable { detail } ->
        Log.Server.warn "keeper ordinary memory unreadable (%s): %s" keeper_str detail;
        Error (Mcp_error_code.Internal_error, "keeper ordinary memory snapshot unreadable")
      | (No_snapshot | Readable _) as ordinary_ok ->
        (match source_bound with
         | Error detail ->
           Log.Server.warn "keeper source memory unreadable (%s): %s" keeper_str detail;
           Error (Mcp_error_code.Internal_error, "keeper source-bound memory snapshot unreadable")
         | Ok source_opt -> Ok (Some (binding, reader, ordinary_ok, source_opt))))
;;

let read_keeper_memory_json ~config ~sender ~keeper:raw_keeper =
  match parse_keeper_name raw_keeper with
  | Error err -> Error err
  | Ok keeper ->
    let keeper_str = Keeper_id.Keeper_name.to_string keeper in
    (match
       authorize_keeper_memory_caller
         ~resource_label:"Keeper memory resource" ~sender ~keeper
     with
     | Error err -> Error err
     | Ok () ->
       (match
          run_blocking_resource_result (fun () ->
            read_keeper_memory_inputs_blocking ~config ~keeper)
        with
        | Error err -> Error err
        | Ok None -> Ok None
        | Ok (Some (binding, reader, ordinary_ok, source_opt)) ->
          let ordinary_json, withheld_fact_count =
            match ordinary_ok with
            | Keeper_memory_os_current.Readable snap ->
              let filtered, withheld =
                filter_ordinary_snapshot_for_reader ~base_path:config.base_path ~reader snap
              in
              Keeper_memory_os_current.to_json filtered, withheld
            | Keeper_memory_os_current.No_snapshot
            | Keeper_memory_os_current.Undecodable _
            | Keeper_memory_os_current.Io_unreadable _ -> `Null, 0
          in
          (* [Keeper_memory_source_current.fact] binds only to [file_source],
             never a Board basis, so Board readership filtering applies solely
             to [ordinary] facts. *)
          let source_json =
            match source_opt with
            | None -> `Null
            | Some snap -> Keeper_memory_source_current.to_json snap
          in
          if not (Keeper_memory_writers.current ~base_path:config.base_path binding)
          then Error (Mcp_error_code.Internal_error, "memory_store_changed")
          else
            Ok
              (Some
                 (`Assoc
                    [ "keeper", `String keeper_str
                    ; "ordinary", ordinary_json
                    ; "source_bound", source_json
                    ; "withheld_fact_count", `Int withheld_fact_count
                    ]))))
;;

(* RFC §12.1 G16: health surface carries only closed status/outcome/kind tokens,
   counts, revisions, timestamps, and hashes — no free-text claims, details,
   rejections, or file paths. *)
let commit_entry_summary ~retained (commit : Librarian_log.commit) =
  let invalidated_count =
    List.fold_left
      (fun acc (_, removal) ->
         match removal with
         | Librarian_effects.Support_lost _ -> acc + 1
         | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _
         | Retracted _ | Molted _ -> acc)
      0
      commit.effects.removed
  in
  `Assoc
    [ "outcome", `String "committed"
    ; "recorded_at", `Float commit.at
    ; "revision", `Int commit.revision
    ; ( "source_kind"
      , `String
          (Keeper_memory_os_current.source_kind_to_string
             (Librarian_log.memory_source commit.cause).kind) )
    ; "added_count", `Int (List.length commit.effects.added)
    ; "removed_count", `Int (List.length commit.effects.removed)
    ; "retained_count", `Int retained
    ; "invalidated_count", `Int invalidated_count
    ]
;;

let read_keeper_memory_health_json ~base_path ~sender ~keeper:raw_keeper =
  match parse_keeper_name raw_keeper with
  | Error err -> Error err
  | Ok parsed_keeper ->
    let keeper = Keeper_id.Keeper_name.to_string parsed_keeper in
    (match
       authorize_keeper_memory_caller
         ~resource_label:"Keeper memory health resource"
         ~sender
         ~keeper:parsed_keeper
     with
     | Error err -> Error err
     | Ok () ->
       run_blocking_resource_result (fun () ->
         let binding = Keeper_memory_writers.binding ~base_path in
         let keepers_dir = binding.keepers_dir in
         let ordinary, fingerprint =
           Keeper_memory_os_current.read_classified_with_fingerprint ~keepers_dir ~keeper_id:keeper
         in
         let source_bound =
           Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper
         in
         if not (Keeper_memory_writers.current ~base_path binding)
         then Error (Mcp_error_code.Internal_error, "memory_store_changed")
         else if not (keeper_exists_hint ~keepers_dir ~keeper ~ordinary ~source_bound)
         then Ok None
         else
           let ordinary_json =
             match ordinary with
             | Keeper_memory_os_current.No_snapshot ->
               `Assoc [ "status", `String "missing" ]
             | Keeper_memory_os_current.Readable snap ->
               `Assoc
                 ([ "status", `String "readable"
                  ; "revision", `Int snap.revision
                  ; "updated_at", `Float snap.updated_at
                  ; "fact_count", `Int (List.length snap.facts)
                  ; "invalidated_count", `Int (List.length snap.change.invalidated)
                  ]
                  @
                  match fingerprint with
                  | Some (bytes, digest) ->
                    [ "snapshot_bytes", `Int bytes; "snapshot_sha256", `String digest ]
                  | None -> [])
             | Keeper_memory_os_current.Undecodable _ ->
               `Assoc [ "status", `String "undecodable" ]
             | Keeper_memory_os_current.Io_unreadable _ ->
               `Assoc [ "status", `String "io_unreadable" ]
           in
           let source_bound_json =
             match source_bound with
             | Ok None -> `Assoc [ "status", `String "missing" ]
             | Ok (Some snap) ->
               `Assoc
                 [ "status", `String "readable"
                 ; "revision", `Int snap.revision
                 ; "updated_at", `Float snap.updated_at
                 ; "fact_count", `Int (List.length snap.facts)
                 ; "invalidation_count", `Int (List.length snap.invalidations)
                 ]
             | Error _ -> `Assoc [ "status", `String "unreadable" ]
           in
           let events_json =
             match Keeper_memory_os_events.read ~keepers_dir ~keeper_id:keeper with
             | Error _ -> `Assoc [ "status", `String "unreadable" ]
             | Ok rows ->
               let valid_count, error_count =
                 List.fold_left
                   (fun (ok_n, err_n) (_, item) ->
                      match item with
                      | Ok _ -> ok_n + 1, err_n
                      | Error _ -> ok_n, err_n + 1)
                   (0, 0)
                   rows
               in
               `Assoc
                 [ "status", `String "readable"
                 ; "event_count", `Int valid_count
                 ; "undecodable_count", `Int error_count
                 ]
           in
           let journal_json =
             let log_path =
               Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper
             in
             let max_recent = 20 in
             let tail_q :
               (Librarian_log.commit, Librarian_log_store.undecodable) result Queue.t
               =
               Queue.create ()
             in
             let pre_tail_count = ref 0 in
             let push_row row =
               Queue.add row tail_q;
               if Queue.length tail_q > max_recent
               then (
                 match Queue.take tail_q with
                 | Error _ -> ()
                 | Ok (evicted : Librarian_log.commit) ->
                   let added_n = List.length evicted.effects.added in
                   let removed_n = List.length evicted.effects.removed in
                   let retained = max 0 (!pre_tail_count - removed_n) in
                   pre_tail_count := max 0 (retained + added_n))
             in
             match
               Librarian_log_store.fold log_path ~init:()
                 ~f:(fun () ({ line; _ } : Librarian_log_store.scanned) ->
                   match line with
                   | Ok (Librarian_log.Started _) -> ()
                   | Ok (Librarian_log.Committed commit) ->
                     let effects = Librarian_effects.ordinary_projection commit.effects in
                     push_row (Ok { commit with effects })
                   | Error err -> push_row (Error err))
             with
             | Error _ -> `Assoc [ "status", `String "unreadable" ]
             | Ok () ->
               let tail_rows =
                 Queue.fold (fun acc item -> item :: acc) [] tail_q |> List.rev
               in
               let retained_of_commits =
                 match ordinary with
                 | Keeper_memory_os_current.Readable snap ->
                   let rec walk_back running acc = function
                     | [] -> acc
                     | Error err :: older -> walk_back running (Error err :: acc) older
                     | Ok (commit : Librarian_log.commit) :: older ->
                       let added_n = List.length commit.effects.added in
                       let removed_n = List.length commit.effects.removed in
                       let retained = max 0 (running - added_n) in
                       let before = max 0 (running - added_n + removed_n) in
                       walk_back before (Ok (commit, retained) :: acc) older
                   in
                   walk_back (List.length snap.facts) [] (List.rev tail_rows)
                 | No_snapshot | Undecodable _ | Io_unreadable _ ->
                   let rec walk_forward running acc = function
                     | [] -> List.rev acc
                     | Error err :: newer -> walk_forward running (Error err :: acc) newer
                     | Ok (commit : Librarian_log.commit) :: newer ->
                       let added_n = List.length commit.effects.added in
                       let removed_n = List.length commit.effects.removed in
                       let retained = max 0 (running - removed_n) in
                       let after = max 0 (retained + added_n) in
                       walk_forward after (Ok (commit, retained) :: acc) newer
                   in
                   walk_forward !pre_tail_count [] tail_rows
               in
               let entries, undecodable_count =
                 List.fold_left
                   (fun (acc, bad) item ->
                      match item with
                      | Ok (commit, retained) ->
                        commit_entry_summary ~retained commit :: acc, bad
                      | Error _ -> acc, bad + 1)
                   ([], 0)
                   retained_of_commits
               in
               `Assoc
                 [ "status", `String "readable"
                 ; "undecodable_count", `Int undecodable_count
                 ; "recent_entries", `List (List.rev entries)
                 ]
           in
           if not (Keeper_memory_writers.current ~base_path binding)
           then Error (Mcp_error_code.Internal_error, "memory_store_changed")
           else
             Ok
               (Some
                  (`Assoc
                     [ "schema", `String "keeper.memory.health.v1"
                     ; "keeper", `String keeper
                     ; "ordinary", ordinary_json
                     ; "source_bound", source_bound_json
                     ; "events", events_json
                     ; "journal", journal_json
                     ]))))
;;

module For_testing = struct
  let blocking_io_execution_context () =
    run_blocking_resource_io Eio_guard.execution_context

  let filter_ordinary_snapshot_for_reader ?base_path ~reader snap =
    filter_ordinary_snapshot_for_reader ?base_path ~reader snap
end

let regular_file_size_nofollow path =
  match Unix.lstat path with
  | st ->
    if st.Unix.st_kind = Unix.S_REG && st.Unix.st_size >= 0
    then Some st.Unix.st_size
    else None
  | exception Unix.Unix_error _ -> None
;;

(* The log is append-only and grows without bound, so an explicit read returns
   its tail rather than the whole file (task-2309). The read is the last
   [log_read_limit] bytes, starting at a line boundary so the first line is
   whole; a log at or below the bound is returned as written. The listing's
   size is the whole file, so a client can tell a tail from the whole.

   When the last [log_read_limit] bytes hold no newline the file is a single
   line longer than the bound; the slice is then returned as read, and its
   first byte may sit inside a UTF-8 code point. Real logs add one short line
   per event, so this is a guard, not a path taken. *)
let log_read_limit = 65536

let read_log_tail ~path ~size =
  let fd =
    try Tool_blob_store.open_readonly_nofollow_nonblock path with
    | Unix.Unix_error (err, op, _) ->
      raise (Sys_error (Printf.sprintf "%s: %s" op (Unix.error_message err)))
  in
  let ic =
    try Unix.in_channel_of_descr fd with
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      (try Unix.close fd with Unix.Unix_error _ -> ());
      Printexc.raise_with_backtrace exn bt
  in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
    let st =
      try Unix.fstat fd with
      | Unix.Unix_error (err, op, _) ->
        raise (Sys_error (Printf.sprintf "%s: %s" op (Unix.error_message err)))
    in
    if st.st_kind <> Unix.S_REG
    then raise (Sys_error "wiki log is not a regular file");
    let actual_size = min size st.st_size in
    let read_len = min actual_size log_read_limit in
    let from = max 0 (actual_size - read_len) in
    seek_in ic from;
    let buf = Bytes.create read_len in
    let rec fill off =
      if off >= read_len
      then off
      else
        match input ic buf off (read_len - off) with
        | 0 -> off
        | n -> fill (off + n)
    in
    let got = fill 0 in
    let text = Bytes.sub_string buf 0 got in
    if actual_size <= log_read_limit
    then text
    else
      match String.index_opt text '\n' with
      | Some i -> String.sub text (i + 1) (String.length text - i - 1)
      | None -> text)
;;

(* One listed resource per page, or [None] when the name is not a valid page
   topic or the file vanished. A page that does not read is listed by its file
   with the reason. The URI comes from the validated topic, never from
   concatenating the file name. The size is a stat, so a page's body is not
   read to list it. *)
let page_resource path : Mcp_server.mcp_resource option =
  let file = Filename.basename path in
  let topic = Filename.chop_suffix file ".md" in
  match Tool_wiki.validate_page_name topic with
  | Error _ -> None
  | Ok _ ->
    (match regular_file_size_nofollow path with
     | None -> None
     | Some size when size > Tool_wiki.max_page_bytes -> None
     | Some size ->
       let uri = "masc://" ^ wiki_topic_prefix ^ topic in
       let unreadable reason =
         Some
           (Mcp_server.make_resource
              ~size
              ~uri
              ~name:file
              ~description:reason
              ~mime_type:"text/markdown"
              ())
       in
       (match Tool_wiki.read_frontmatter_cached path with
        | Error Tool_wiki.Gone -> None
        | Error (Tool_wiki.Unopened reason) -> unreadable reason
        | Ok (Error error) -> unreadable (Tool_wiki.frontmatter_error_to_string error)
        | Ok (Ok (fm : Tool_wiki.frontmatter)) ->
          Some
            (Mcp_server.make_resource
               ~title:(fm.title :> string)
               ~size
               ~uri
               ~name:topic
               ~description:(fm.summary :> string)
               ~mime_type:"text/markdown"
               ())))
;;

(* One listed resource per wiki page. The pages are otherwise reachable only
   through the [masc://wiki/{topic}] template, which a client that lists
   resources cannot expand, so it could not open a page. A page whose header
   does not read is listed by file name with the reason, as the index resource
   does. A file whose name is not a valid page topic is not listed: its URI
   would not read back as the same file ([notes.json.md] reads as a JSON
   request for [notes]; [?] and [#] fall to URI parsing), and the index
   resource still shows it with its reason. The log is listed once it exists.

   Read cost (task-2309): the listing no longer reads page bodies. Each page
   contributes a stat and, at most, a bounded header prefix, and the log is
   sized by stat. The TUI Resources screen follows [nextCursor], so a listing
   longer than one page is no longer cut off at its end, where the wiki entries
   sort. An explicit [masc://wiki/log] read now returns the log's tail
   ([log_read_limit]) instead of the whole file. *)
let is_regular_dir_nofollow path =
  match Unix.lstat path with
  | st -> st.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error _ -> false
;;

let wiki_resources ~base_path : Mcp_server.mcp_resource list =
  run_blocking_resource_io (fun () ->
    let wiki_root = Tool_wiki.wiki_root ~base_path in
    let masc_root = Filename.dirname wiki_root in
    if not (is_regular_dir_nofollow masc_root && is_regular_dir_nofollow wiki_root)
    then []
    else (
      let uri_of_topic topic = "masc://" ^ wiki_topic_prefix ^ topic in
      (* [list_pages] raises [Sys_error] when the wiki root cannot be listed
         (a regular file or symlink in its place, or a stat failure other than
         ENOENT). The listing keeps every other resource and lists no wiki
         pages; the wiki tools report the failure itself. *)
      let pages =
        match Tool_wiki.list_pages ~base_path with
        | paths -> List.filter_map page_resource paths
        | exception (Sys_error _ | Unix.Unix_error _) -> []
      in
      let log_path = Filename.concat wiki_root Wiki_journal.log_file in
      let log =
        match regular_file_size_nofollow log_path with
        | None -> []
        | Some size ->
          [ Mcp_server.make_resource
              ~title:"Wiki log"
              ~size
              ~uri:(uri_of_topic wiki_log_topic)
              ~name:wiki_log_topic
              ~description:
                "One line per wiki page creation or update, oldest first. Lines \
                 are only appended. A read returns the tail: the last 65536 bytes, \
                 starting at a line boundary; the size below is the whole file."
              ~mime_type:"text/markdown"
              ()
          ]
      in
      log @ pages))
;;

let max_messages_resource_limit = 500
let max_events_resource_limit = 500
let clamp_resource_limit ~max_limit raw = min max_limit (max 0 raw)

let posted_only uri =
  Option.bind (Uri.get_query_param uri "posted_only") String_util.bool_of_word
  |> Option.value ~default:false
;;

let read_world_resource ~base_path ~world ~curator =
  let data =
    match Workspace_memory_ledger.read_source ~base_path with
    | Error detail -> Error (Mcp_error_code.Internal_error, detail)
    | Ok World_database -> world ()
    | Ok Curator_ledger -> curator ()
  in
  Result.map (fun json -> Some (`Text ("application/json", Yojson.Safe.pretty_to_string json))) data
;;

(* The names under which the caller holds a temporary attachment. The HTTP
   routes serve an attachment to a signed-in member only, and so does this
   door. *)
let attachment_readers (sender : Request_principal.t) =
  if Auth_gate.is_human_member sender.caller
  then
    Ok
      (Masc_board_handlers.Board_access.names
         (Keeper_access.board_reader_in_process sender.caller))
  else
    Error
      (Mcp_error_code.Insufficient_scope, "Attachment resource is open to a signed-in member only")
;;

let read_attachment ~sender ~base_path raw_id =
  let open Result.Syntax in
  let unreadable error =
    Mcp_error_code.Internal_error, Attachment_store.get_error_to_string error
  in
  let* sha256 =
    Attachment_store.parse_id raw_id
    |> Result.map_error (fun detail -> Mcp_error_code.Invalid_params, detail)
  in
  let* readers = attachment_readers sender in
  run_blocking_resource_result (fun () ->
    let store = Attachment_store.create ~base_path in
    let* meta =
      Attachment_store.get_meta_by_sha256 store ~sha256 |> Result.map_error unreadable
    in
    match meta with
    | None -> Ok None
    | Some meta ->
      let* readable =
        Attachment_store.readable_by store ~readers meta |> Result.map_error unreadable
      in
      if not readable
      then
        Error
          ( Mcp_error_code.Insufficient_scope
          , "Ephemeral attachment is held by no Keeper this caller sees" )
      else
        let* bytes =
          Attachment_store.get_bytes_by_sha256 store ~sha256 |> Result.map_error unreadable
        in
        let mime_type =
          if Attachment_store.is_opaque_binary meta
          then "application/octet-stream"
          else meta.mime_type
        in
        Ok (Option.map (fun bytes -> `Blob (mime_type, Base64.encode_string bytes)) bytes))
;;

let handle_read_resource_eio ~sender state id params =
  match params with
  | None -> Mcp_error_code.response ~id Mcp_error_code.Invalid_params "Missing params"
  | Some (`Assoc _ as p) ->
      let uri_str = Safe_ops.json_string "uri" p in
      if uri_str = "" then
        Mcp_error_code.response ~id Mcp_error_code.Invalid_params "Missing uri"
      else begin
        let resource_id, uri = Mcp_server.parse_masc_resource_uri uri_str in
        let config = (Mcp_server.workspace_config state) in
        let registry = state.Mcp_server.session_registry in

        let read_messages_json ~since_seq ~limit =
          run_blocking_resource_io (fun () ->
            let msgs_path = Workspace.messages_dir config in
            if limit <= 0 || not (Sys.file_exists msgs_path) then `List []
            else
              let extract_seq name =
                match String.index_opt name '_' with
                | None -> 0
                | Some idx ->
                  Safe_ops.int_of_string_with_default
                    ~default:0
                    (String.sub name 0 idx)
              in
              let files =
                try
                  Sys.readdir msgs_path
                  |> Array.to_list
                  (* Both legacy and current message files end in .json.
                     An atomic write can also leave a staged sibling in this listing. *)
                  |> List.filter (fun name -> Filename.check_suffix name ".json")
                  |> List.sort (fun a b -> compare (extract_seq b) (extract_seq a))
                with
                | Sys_error detail ->
                  Log.legacy_traceln ~level:Log.Warn ~module_name:"MCP"
                    (Printf.sprintf "[WARN] Failed to list messages dir %s: %s" msgs_path detail);
                  []
              in
              let count = ref 0 in
              let msgs = ref [] in
              List.iter
                (fun name ->
                   if !count < limit
                   then (
                     let path = Filename.concat msgs_path name in
                     match Workspace.read_json config path with
                     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                     | exception ((Sys_error _ | Unix.Unix_error _ | Yojson.Json_error _) as exn) ->
                       Log.legacy_traceln
                         ~level:Log.Warn
                         ~module_name:"MCP"
                         (Printf.sprintf
                            "[WARN] Failed to read message resource %s: %s"
                            path
                            (Printexc.to_string exn))
                     | json ->
                       (match Masc_domain.message_of_yojson json with
                        | Ok msg when msg.Masc_domain.seq > since_seq ->
                          msgs := Masc_domain.message_to_yojson msg :: !msgs;
                          incr count
                        | Ok _ -> ()
                        | Error detail ->
                          Log.legacy_traceln
                            ~level:Log.Warn
                            ~module_name:"MCP"
                            (Printf.sprintf
                               "[WARN] Failed to decode message resource %s: %s"
                               path
                               detail))))
                files;
              `List (List.rev !msgs))
        in

        let read_events_lines_result ~limit =
          try Ok (Mcp_server.read_event_lines config ~limit) with
          | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
          | Unix.Unix_error (err, op, _) ->
            Error
              ( Mcp_error_code.Internal_error
              , Printf.sprintf "Failed to read events resource (%s: %s)" op (Unix.error_message err) )
          | Sys_error detail ->
            Error
              ( Mcp_error_code.Internal_error
              , Printf.sprintf "Failed to read events resource: %s" detail )
        in

        let read_events_json ~limit =
          run_blocking_resource_io (fun () ->
            if limit <= 0 then Ok (`List [])
            else
              match read_events_lines_result ~limit with
              | Error _ as err -> err
              | Ok lines ->
                let events =
                  List.filter_map
                    (fun line ->
                       match Yojson.Safe.from_string line with
                       | json -> Some json
                       | exception Yojson.Json_error msg ->
                         let preview =
                           String_util.utf8_safe ~max_bytes:53 ~suffix:"..." line
                           |> String_util.to_string
                         in
                         Log.legacy_traceln
                           ~level:Log.Warn
                           ~module_name:"MCP"
                           (Printf.sprintf
                              "[WARN] Failed to parse event JSON: %s (line: %s)"
                              msg
                              preview);
                         None)
                    lines
                in
                Ok (`List events))
        in

        let read_events_markdown ~limit =
          run_blocking_resource_io (fun () ->
            if limit <= 0 then Ok "(no events)"
            else
              match read_events_lines_result ~limit with
              | Error _ as err -> err
              | Ok [] -> Ok "(no events)"
              | Ok lines -> Ok (String.concat "\n" (List.map (fun line -> "- " ^ line) lines)))
        in

        let read_wiki_resource ~is_json ~topic =
          match
            run_blocking_resource_io (fun () ->
              let base_path = config.base_path in
              let wiki_dir = Tool_wiki.wiki_root ~base_path in
              (* Trimmed here, not in the parser. The three readers this
                 replaced disagreed: prompt_registry kept the body verbatim
                 and this one trimmed it. Frontmatter.parse follows the
                 verbatim reading -- it returns what the file says -- so the
                 surface that wants a tidy body asks for it. Without the
                 trim, a file ending in a newline renders as "Alpha body\n"
                 in the JSON resource. *)
              let strip_frontmatter content =
                String.trim (Frontmatter.parse content).Frontmatter.body
              in
              let topic_of path = Filename.chop_suffix (Filename.basename path) ".md" in
              let uri_of path = "masc://wiki/" ^ topic_of path in
              let header_of content =
                Tool_wiki.parse_frontmatter content
                |> Result.map_error Tool_wiki.frontmatter_error_to_string
              in
              (* The same rules as the wiki tools: a document that does not
                 open, or whose header does not read, is named with its reason,
                 never given a title or a source it does not have. A file that
                 vanishes between the listing and the read is left out. *)
              let read_documents () =
                Tool_wiki.list_pages ~base_path
                |> List.filter_map (fun path ->
                  match Tool_wiki.read_page path with
                  | Ok content -> Some (path, header_of content)
                  | Error (Tool_wiki.Unopened reason) -> Some (path, Error reason)
                  | Error Tool_wiki.Gone -> None)
              in
              let metadata_fields (fm : Tool_wiki.frontmatter) =
                [ ("title", `String (fm.title :> string))
                ; ("summary", `String (fm.summary :> string))
                ; ("source", `String (Tool_wiki.source_to_string fm.source))
                ; ("author", `String (fm.author :> string))
                ; ("created", `String (fm.created :> string))
                ; ("revision", `Int fm.revision)
                ; ("tags", `List (List.map (fun (t : Tool_wiki.Tag.t) -> `String (t :> string)) fm.tags))
                ]
              in
              let unreadable_fields reason = [ ("unreadable", `String reason) ] in
              (* [topic] arrives from the client's URI. Resolving it against
                 the listing rather than concatenating it onto [wiki_dir]
                 means a topic like [../../secrets] has nothing to match:
                 readdir never returns a name with a separator in it. *)
              let wiki_page_path topic =
                let want = topic ^ ".md" in
                List.find_opt
                  (fun path -> String.equal (Filename.basename path) want)
                  (Tool_wiki.list_pages ~base_path)
              in
              if topic = "" && not is_json then begin
                let entries = List.map (fun (path, header) ->
                  match header with
                  | Ok (fm : Tool_wiki.frontmatter) ->
                    let tag_str = if fm.tags = [] then ""
                      else " -- " ^ String.concat ", " (List.map (fun (t : Tool_wiki.Tag.t) -> "`" ^ (t :> string) ^ "`") fm.tags) in
                    Printf.sprintf "- **%s** -- `%s` (%s)%s" (fm.title :> string) (uri_of path)
                      (Tool_wiki.source_to_string fm.source) tag_str
                  | Error reason ->
                    Printf.sprintf "- %s (%s) -- `%s`"
                      (Filename.basename path) reason (uri_of path)
                ) (read_documents ()) in
                let body = if entries = [] then "Wiki is empty."
                  else "# Wiki index\n\n" ^ String.concat "\n" entries ^ "\n"
                in
                ("text/markdown", Some body)
              end else if topic = "" && is_json then begin
                let docs = List.map (fun (path, header) ->
                  let described =
                    match header with
                    | Ok fm -> metadata_fields fm
                    | Error reason -> unreadable_fields reason
                  in
                  `Assoc
                    ((("topic", `String (topic_of path)) :: described)
                     @ [ ("uri", `String (uri_of path)) ])
                ) (read_documents ()) in
                let json = `Assoc [
                  ("documents", `List docs);
                  ("count", `Int (List.length docs));
                ] in
                ("application/json", Some (Yojson.Safe.to_string json))
              end else if is_json then begin
                match wiki_page_path topic with
                | Some path ->
                  (* Re-verify lstat S_REG + O_NOFOLLOW + max_page_bytes at read
                     time so symlinks and oversized files can never be served. *)
                  (match Tool_wiki.read_page path with
                   | Error Tool_wiki.Gone -> ("application/json", None)
                   | Error (Tool_wiki.Unopened reason) -> raise (Sys_error reason)
                   | Ok raw ->
                     let described =
                       match header_of raw with
                       | Ok fm -> metadata_fields fm
                       | Error reason -> unreadable_fields reason
                     in
                     let json =
                       `Assoc
                         ((("topic", `String topic) :: described)
                          @ [ ("content", `String (strip_frontmatter raw)) ])
                     in
                     ("application/json", Some (Yojson.Safe.to_string json)))
                | None -> ("application/json", None)
              end else begin
                match wiki_page_path topic with
                | Some path ->
                  (match Tool_wiki.read_page path with
                   | Ok content -> ("text/markdown", Some content)
                   | Error (Tool_wiki.Unopened reason) -> raise (Sys_error reason)
                   | Error Tool_wiki.Gone -> ("text/markdown", None))
                | None when String.equal topic wiki_log_topic ->
                  (* The log is not a page, so the listing above has no
                     entry for it. The path is the constant file name, never
                     the client's topic. Reject symlinks via lstat + O_NOFOLLOW. *)
                  let log_path = Filename.concat wiki_dir Wiki_journal.log_file in
                  (match Unix.lstat log_path with
                   | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                     ("text/markdown", None)
                   | st when st.Unix.st_kind = Unix.S_REG && st.Unix.st_size >= 0 ->
                     ("text/markdown", Some (read_log_tail ~path:log_path ~size:st.Unix.st_size))
                   | _ -> ("text/markdown", None))
                 | None -> ("text/markdown", None)
               end)
           with
           | read -> Ok (match read with _, None -> None | mime_type, Some text -> Some (mime_type, text))
           | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok None
           | exception Unix.Unix_error (err, op, _) ->
             Error
               ( Mcp_error_code.Internal_error
               , Printf.sprintf "Failed to read wiki resource (%s: %s)" op (Unix.error_message err) )
           | exception Sys_error detail ->
             Error
               ( Mcp_error_code.Internal_error
               , Printf.sprintf "Failed to read wiki resource: %s" detail )
        in

        let as_text_outcome =
          Result.map (Option.map (fun (mime, text) -> `Text (mime, text)))
        in
        let resource_outcome =
          match parse_resource_target resource_id with
          | Tool_help_index ->
              Ok
                (Some
                  (`Text
                    ( "text/markdown"
                    , Tool_help_registry.index_markdown (public_tool_help_schemas ()) )))
          | Tool_help tool_name ->
              let text_opt =
                match
                  Tool_help_registry.find_entry (public_tool_help_schemas ()) tool_name
                with
                | Some entry -> Some (Tool_help_registry.entry_markdown entry)
                | None -> None
              in
              Ok (Option.map (fun text -> `Text ("text/markdown", text)) text_opt)
          | Status_markdown ->
              Ok (Some (`Text ("text/markdown", run_blocking_resource_io (fun () -> Workspace.status config))))
          | Status_json ->
              let state_observation, backlog_json =
                run_blocking_resource_io (fun () ->
                  ( Workspace.observe_state config
                  , Masc_domain.public_backlog_to_yojson (Workspace.read_backlog config) ))
              in
              let state_json =
                Masc_domain.workspace_state_to_yojson
                  (Workspace.state_of_observation state_observation)
              in
              let connected_agents = Session.get_agent_statuses registry in
              let json = `Assoc [
                ("base_path", `String config.base_path);
                ("state", state_json);
                ("state_read", Workspace.state_observation_to_yojson state_observation);
                ("backlog", backlog_json);
                ("connected_agents", `List connected_agents);
              ] in
              Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
          | Tasks_markdown ->
              Ok (Some (`Text ("text/markdown", run_blocking_resource_io (fun () -> Workspace.list_tasks config))))
          | Tasks_json ->
              let backlog_json =
                run_blocking_resource_io (fun () ->
                  Masc_domain.public_backlog_to_yojson (Workspace.read_backlog config))
              in
              Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string backlog_json)))
          | Who_markdown ->
              Ok (Some (`Text ("text/markdown", Session.status_string registry)))
          | Who_json ->
              let statuses = Session.get_agent_statuses registry in
              Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string (`List statuses))))
          | Messages_markdown ->
              let posted_only = posted_only uri in
              let since_seq =
                Option.bind (Uri.get_query_param uri "since_seq") int_of_string_opt
                |> Option.map (max 0)
              in
              let limit =
                clamp_resource_limit ~max_limit:max_messages_resource_limit
                  (Mcp_server.int_query_param uri "limit" ~default:10)
              in
              run_blocking_resource_result (fun () ->
                let text = Workspace.get_messages ~posted_only config ~since_seq ~limit in
                Ok (Some (`Text ("text/markdown", text))))
          | Messages_json ->
              let since_seq = max 0 (Mcp_server.int_query_param uri "since_seq" ~default:0) in
              let limit =
                clamp_resource_limit ~max_limit:max_messages_resource_limit
                  (Mcp_server.int_query_param uri "limit" ~default:10)
              in
              (* JSON is a newest-first snapshot even with a lower bound.
                 Only committed posts count towards the filtered window. *)
              let json =
                if posted_only uri then
                  run_blocking_resource_io (fun () ->
                    let posts = Workspace.get_messages_matching config ~since_seq ~limit
                        ~keep:Workspace.is_posted_message in
                    `List (List.map Masc_domain.message_to_yojson posts))
                else read_messages_json ~since_seq ~limit
              in
              Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
          | Events_markdown ->
              let limit =
                clamp_resource_limit ~max_limit:max_events_resource_limit
                  (Mcp_server.int_query_param uri "limit" ~default:50)
              in
              (match read_events_markdown ~limit with
               | Ok text -> Ok (Some (`Text ("text/markdown", text)))
               | Error _ as err -> err)
          | Events_json ->
              let limit =
                clamp_resource_limit ~max_limit:max_events_resource_limit
                  (Mcp_server.int_query_param uri "limit" ~default:50)
              in
              (match read_events_json ~limit with
               | Ok json -> Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error _ as err -> err)
          | Wiki_index_markdown -> as_text_outcome (read_wiki_resource ~is_json:false ~topic:"")
          | Wiki_index_json -> as_text_outcome (read_wiki_resource ~is_json:true ~topic:"")
          | Wiki_page_markdown topic -> as_text_outcome (read_wiki_resource ~is_json:false ~topic)
          | Wiki_page_json topic -> as_text_outcome (read_wiki_resource ~is_json:true ~topic)
          | World_memory_claims ->
              let base_path = config.base_path in
              read_world_resource ~base_path
                ~world:(fun () -> read_world_memory_mvcc_claims_json ~sender ~base_path)
                ~curator:(fun () ->
                  let briefing_template =
                    (Prompt_registry.resolve_prompt Prompt_names.workspace_memory_briefing).effective
                  in
                  run_blocking_resource_result (fun () ->
                    read_world_memory_claims_json ~sender ~briefing_template ~base_path ()))
          | World_memory_digest ->
              (match read_world_memory_digest_json ~base_path:config.base_path with
               | Ok json -> Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error err -> Error err)
          | World_memory_index ->
              (match read_world_memory_index_json ~base_path:config.base_path with
               | Ok json -> Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error err -> Error err)
          | World_memory_fact fact_id ->
              (match read_world_memory_fact_json ~sender ~base_path:config.base_path ~fact_id with
               | Ok None -> Ok None
               | Ok (Some json) ->
                 Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error err -> Error err)
          | World_memory_log ->
              (match authorize_world_memory_log_reader sender with
               | Error err -> Error err
               | Ok () ->
                 let since_seq = max 0 (Mcp_server.int_query_param uri "since_seq" ~default:0) in
                 let limit =
                   min max_world_memory_log_limit
                     (max 1 (Mcp_server.int_query_param uri "limit" ~default:default_world_memory_log_limit))
                 in
                 let base_path = config.base_path in
                 read_world_resource ~base_path
                   ~world:(fun () ->
                     read_world_memory_mvcc_log_json ~sender ~since_seq ~limit ~base_path)
                   ~curator:(fun () ->
                     run_blocking_resource_result (fun () ->
                       read_world_memory_log_json ~sender ~since_seq ~limit ~base_path)))
          | Keeper_memory keeper ->
              (match read_keeper_memory_json ~config ~sender ~keeper with
               | Ok None -> Ok None
               | Ok (Some json) ->
                 Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error err -> Error err)
          | Keeper_memory_health keeper ->
              (match
                 read_keeper_memory_health_json
                   ~base_path:config.base_path ~sender ~keeper
               with
               | Ok None -> Ok None
               | Ok (Some json) ->
                 Ok (Some (`Text ("application/json", Yojson.Safe.pretty_to_string json)))
               | Error err -> Error err)
          | Attachment raw_id -> read_attachment ~sender ~base_path:config.base_path raw_id
          | Unknown _ -> Ok None
        in

        match resource_outcome with
        | Error (code, message) ->
            Mcp_error_code.response ~id
              ~data:(`Assoc [ ("uri", `String uri_str) ])
              code
              message
        | Ok None ->
            Mcp_error_code.response ~id
              ~data:(`Assoc [ ("uri", `String uri_str) ])
              Mcp_error_code.Invalid_params
              "Resource not found"
        | Ok (Some (`Text (mime_type, text))) ->
            let contents = `List [
              `Assoc [
                ("uri", `String uri_str);
                ("mimeType", `String mime_type);
                ("text", `String text);
              ]
            ] in
            make_response ~id
              (`Assoc
                ([ ("contents", contents) ]
                @ Mcp_server.(cache_hint_fields live_state_cache_hint)))
        | Ok (Some (`Blob (mime_type, blob_base64))) ->
            let contents = `List [
              `Assoc [
                ("uri", `String uri_str);
                ("mimeType", `String mime_type);
                ("blob", `String blob_base64);
              ]
            ] in
            make_response ~id
              (`Assoc
                ([ ("contents", contents) ]
                @ Mcp_server.(cache_hint_fields live_state_cache_hint)))
      end
  | Some _ ->
      Mcp_error_code.response ~id Mcp_error_code.Invalid_params "Invalid params"
