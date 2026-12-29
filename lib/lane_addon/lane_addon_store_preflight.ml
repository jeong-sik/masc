open Result.Syntax

module Store = struct
  type t =
    | Bindings
    | Native_claims
    | Actions
    | Exact_requests
    | Tool_request_owners
  [@@deriving enumerate]
end

type decoder =
  | Record_read
  | Json
  | Retained_binding
  | Inventory_record
  | Native_lease
  | Cleanup_descriptor
  | Action_receipt
  | Exact_record
  | Exact_proof_link
  | Exact_slot_observation
  | Exact_directory_entry
  | Tool_request_inventory
  | Tool_request_owner
  | Tool_request_payload

let decoder_name = function
  | Record_read -> "Lane_addon_store.read_retained_record_bytes"
  | Json -> "Yojson.Safe.from_string"
  | Retained_binding -> "Lane_addon_retained_binding.check_retained_binding"
  | Inventory_record -> "Lane_addon_inventory.check_inventory_record"
  | Native_lease -> "Native_addon_lease.inspect"
  | Cleanup_descriptor -> "Browser_addon_socket.check_retained"
  | Action_receipt -> "Lane_addon_action.of_json"
  | Exact_record -> "Lane_addon_exact.check_retained_record"
  | Exact_proof_link -> "Lane_addon_exact.Retained_key.proof_path"
  | Exact_slot_observation -> "Lane_addon_exact_observation.request_id"
  | Exact_directory_entry -> "Lane_addon_store.exact_directory_entry"
  | Tool_request_inventory -> "Lane_addon_store.tool_request_owner_entry"
  | Tool_request_owner -> "Lane_addon_tool_request_owner.Published_reader.read"
  | Tool_request_payload -> "consumer original request payload"

type recovery =
  | Preserve_binding
  | Fresh_state of string list

type refusal =
  { path : string
  ; decoder : decoder
  ; detail : string
  ; recovery : recovery
  }

type report =
  { rows : int
  ; refusals : refusal list
  }

let name = function
  | Store.Bindings -> "lane-addon bindings"
  | Native_claims -> "lane-addon native claims"
  | Actions -> "lane-addon action receipts"
  | Exact_requests -> "lane-addon exact requests"
  | Tool_request_owners -> "lane-addon tool request owners"

let on_refusal = function
  | Store.Bindings ->
    "a binding with uncertain identity can block subscriptions, declaration \
     application and cleanup. Detached history still needs a matching file \
     and an unambiguous identity. Preserve the original before any repair"
  | Native_claims ->
    "the host cannot confirm the cleanup of the instance the slot holds, so that \
     installation stays failed and refuses every new start (#45106)"
  | Actions -> "reading that action receipt fails"
  | Exact_requests ->
    "the next run of that request fails before anything is sent, so the worker's \
     request is never answered; a proof link no record names fails the next run \
     of a request with its ID and digest the same way; the startup sweep stops at \
     a slot observation it cannot read, or at an entry of an Exact directory that \
     is not a regular <name>.json file, and removes nothing"
  | Tool_request_owners ->
    "an unreadable owner record can prevent listing the scope, and an \
     unreadable original prevents restoring that request. Preflight also \
     refuses an original whose payload its consumer cannot decode, and one \
     that no consumer reads"

let fresh_state_paths refusal =
  match refusal.recovery with
  | Preserve_binding -> []
  | Fresh_state paths -> paths

let recovery_step refusal =
  match refusal.recovery with
  | Preserve_binding ->
    Printf.sprintf
      "recovery: stop all writers and preserve %s with its related state. Verify ownership, \
       restore the correct binding or move a confirmed duplicate outside the bindings directory, \
       then rerun validate-stores (docs/guides/DURABLE-STORE-HARD-CUT.md#lane-add-on-bindings)"
      refusal.path
  | Fresh_state paths ->
    Printf.sprintf
      "fresh state: resolve binding refusals first. If accepting the loss, stop all writers, \
       move %s outside the store in order, then rerun validate-stores"
      (String.concat " and " paths)

(* A missing directory is an empty store. Once it exists, a listing failure
   means the preflight has not read records the server uses. *)
let entries dir =
  match Unix.lstat dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (code, call, _) ->
    Error (dir ^ ": " ^ call ^ ": " ^ Unix.error_message code)
  | stat when stat.Unix.st_kind <> Unix.S_DIR -> Error (dir ^ ": not a directory")
  | _ ->
    (match Sys.readdir dir with
     | exception Sys_error detail -> Error (dir ^ ": " ^ detail)
     | names -> Ok (Array.to_list names |> List.sort String.compare))

let is_directory path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> false
  | stat -> stat.Unix.st_kind = Unix.S_DIR

let exists path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> false
  | _ -> true

let empty = { rows = 0; refusals = [] }

let counted report = { report with rows = report.rows + 1 }

let refused report refusal =
  { rows = report.rows + 1; refusals = refusal :: report.refusals }

(* The Exact scan refuses files in three directories, so the report sorts
   them; the other scans already meet them in path order. *)
let finish report =
  { report with
    refusals =
      List.stable_sort (fun (left : refusal) right -> String.compare left.path right.path)
        (List.rev report.refusals)
  }

let removed path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | exception Unix.Unix_error _ -> false
  | _ -> false

type 'a read =
  | Gone
  | Unreadable of refusal
  | Read of 'a

(* One store file: read and parse it as the store's readers do, then hand it
   to [decode]. A file removed between the listing and the read is gone, and
   so is one removed while it was checked. *)
let read_file ~after_read ~recovery ~path decode =
  match Lane_addon_store.read_retained_record_bytes path with
  | Error detail -> Unreadable { path; decoder = Record_read; detail; recovery = recovery path }
  | Ok None -> Gone
  | Ok (Some bytes) ->
    after_read path;
    (match Yojson.Safe.from_string bytes with
     | exception Yojson.Json_error detail ->
       Unreadable { path; decoder = Json; detail; recovery = recovery path }
     | json ->
       (match decode json with
        | Ok value -> Read value
        | Error (decoder, detail) ->
          if removed path then Gone else Unreadable { path; decoder; detail; recovery = recovery path }))

let read_record ~after_read ~recovery report ~path decode =
  match read_file ~after_read ~recovery ~path decode with
  | Gone -> report
  | Unreadable refusal -> refused report refusal
  | Read () -> counted report

let decoded decoder result = Result.map_error (fun detail -> decoder, detail) result

(* What the store's reader does with one name in a record directory. *)
type entry =
  | Record
  | Skipped
  | Refused of decoder * string

(* Bindings and action receipts: only [.json] names are records, and their
   readers read nothing else in the directory. *)
let json_entry name = if Filename.check_suffix name ".json" then Record else Skipped

(* Discovery reads a whole scope and fails it on an entry it does not know. *)
let tool_request_owner_entry name =
  match Lane_addon_store.tool_request_owner_entry name with
  | Lane_addon_store.Record_entry -> Record
  | Staged_entry -> Skipped
  | Unknown_entry -> Refused (Tool_request_inventory, "unknown entry in original request namespace")

(* What fresh state deletes for a refused record when nothing else reads it
   with that record. *)
let record_alone path = Fresh_state [ path ]

let fold_entries ~recovery report ~dir ~entry ~record names =
  List.fold_left
    (fun state name ->
       let* report = state in
       let path = Filename.concat dir name in
       match entry name with
       | Skipped -> Ok report
       | Refused (decoder, detail) -> Ok (refused report { path; decoder; detail; recovery = recovery path })
       | Record -> record report ~name ~path)
    (Ok report)
    names

let read_entries ~after_read ~recovery report ~dir ~entry decode names =
  fold_entries ~recovery report ~dir ~entry names ~record:(fun report ~name ~path ->
    Ok (read_record ~after_read ~recovery report ~path (decode ~name ~path)))

let scan_bindings ~after_read root =
  let dir = Filename.concat root Lane_addon_store.bindings_directory in
  let* names = entries dir in
  read_entries ~after_read ~recovery:(fun _ -> Preserve_binding) empty ~dir ~entry:json_entry
    (fun ~name:_ ~path json ->
       let* () = decoded Retained_binding (Lane_addon_retained_binding.check_retained_binding json) in
       decoded Inventory_record (Lane_addon_inventory.check_inventory_record ~path json))
    names

(* Records grouped one directory deep: [<store>/<digest>/<digest>.json]. *)
let scan_groups root directory scan_group =
  let dir = Filename.concat root directory in
  let* groups = entries dir in
  List.fold_left
    (fun result group ->
       let* report = result in
       let group_dir = Filename.concat dir group in
       if is_directory group_dir then scan_group report ~group ~group_dir else Ok report)
    (Ok empty)
    groups

let scan_grouped ~after_read ~recovery root directory ~entry decode =
  scan_groups root directory (fun report ~group ~group_dir ->
    let* names = entries group_dir in
    read_entries ~after_read ~recovery:(recovery ~group ~group_dir) report ~dir:group_dir ~entry
      (decode ~group) names)

(* The runtime loads a receipt by its key and refuses one that names another
   request. *)
let check_action ~group ~name json =
  let* receipt = Lane_addon_action.of_json json in
  let key =
    Lane_addon_store.action_path
      ~instance_id:receipt.Lane_addon_action.instance_id
      ~request_id:receipt.request_id
  in
  if String.equal key (Filename.concat Lane_addon_store.actions_directory (Filename.concat group name))
  then Ok ()
  else Error "retained receipt belongs to a different request"

(* A refused receipt is deleted with the binding of its instance.
   [Lane_addon_action_dispatch.retained_action] reads a receipt that is missing under
   a binding as a request the instance never took, and a Patchbay ledger
   that was still preparing that request's dispatch then records that the
   worker was not reached. A receipt deleted alone would say that of a
   request the worker may have run. Without the binding the read answers that
   the instance's record is gone, and the ledger records an unknown outcome.
   [group] is the receipt folder's name, the
   {!Lane_addon_store.instance_key} its binding carries too.
   The binding is named first, as [Lane_addon_superseded_removal.remove_superseded]
   removes it first: a deletion that stops halfway leaves the receipt, which
   the next preflight refuses again, and not a binding without it. The
   instance's other receipts are not named. They answer as they did until the
   first configuration pass of the new build removes the folders no binding
   claims.
   The deleted binding costs what a refused binding's deletion costs
   ([scan_bindings]). A worker the server left behind, by dying or by a
   shutdown cleanup that failed, is cleaned up without its record only where
   something still looks: the container sweep finds a container by its labels
   and runs for a runtime that a declaration or a retained record uses, and a
   host process slot is taken over when its installation starts again. And
   the record no longer says which visibility owned the installation's
   persistent state ([Lane_addon_runtime]'s [preserve_state_owner]) until
   that installation attaches again and saves a new one. *)
let receipt_with_binding root ~group path =
  Fresh_state
    (List.filter exists [ Filename.concat root (Lane_addon_store.binding_path_of_key group) ]
     @ [ path ])

(* The binding and observations of the instance a native claim holds are
   deleted with the slot: a binding left behind keeps retrying the cleanup of a
   slot that is gone. *)
let instance_records root instance =
  [ Lane_addon_store.binding_path instance; Lane_addon_store.observation_dir instance ]
  |> List.map (Filename.concat root)
  |> List.filter exists

(* The host reads an installation slot and, through the cleanup descriptor of
   the instance it holds, that instance's Chrome and live BiDi child slots. A
   child slot of an earlier instance is never read again, so it is not read
   here either: refusing it would stop every later deploy over a file nothing
   uses. *)
let scan_native_claims root =
  let dir = Filename.concat root Lane_addon_native_claim.native_claims_directory in
  let* names = entries dir in
  Ok
    (List.fold_left
       (fun report name ->
          let slot_dir = Filename.concat dir name in
          let recovery instance =
            Fresh_state (slot_dir :: Option.fold ~none:[] ~some:(instance_records root) instance)
          in
          match Lane_addon_native_claim.is_installation_slot name with
          | false -> report
          | true ->
            (match Native_addon_lease.inspect ~directory:slot_dir with
             | Error (lease : Native_addon_lease.inspection_error) ->
               refused
                 report
                 { path = slot_dir
                 ; decoder = Native_lease
                 ; detail = lease.refusal
                 ; recovery = recovery lease.refused_instance
                 }
             | Ok None -> counted report
             | Ok (Some recorded) ->
               (match
                  Browser_addon_socket.check_retained
                    ~instance_id:recorded.Native_addon_lease.instance
                    ~slot:slot_dir
                    recorded.context
                with
                | Ok () -> counted report
                | Error detail ->
                  refused
                    report
                    { path = Filename.concat slot_dir recorded.history
                    ; decoder = Cleanup_descriptor
                    ; detail
                    ; recovery = recovery (Some recorded.instance)
                    })))
       empty
       names)

module Exact = Lane_addon_exact
module Exact_observation = Lane_addon_exact_observation

(* A proof link and a slot observation name the store root they were written
   under. A file that names another root than this scan's comes from another
   store, or this scan's root is wrong; the check cannot tell which, so it
   deletes nothing and stops (RFC exact-request-skips-a-slot-that-refused-its-input
   3.3). *)
let same_store store ~path roots =
  let own = Lane_addon_store.root store in
  match List.find_opt (fun found -> not (String.equal found own)) roots with
  | None -> Ok ()
  | Some found ->
    Error (Printf.sprintf "%s names the store root %s, and this check reads %s" path found own)

let lstat_failed path code = Error (path ^ ": lstat: " ^ Unix.error_message code)

let entry_refusal = function
  | Lane_addon_store.Not_a_json_name ->
    "the startup sweep stops at an entry that is not a <name>.json file"
  | Not_a_regular_file -> "the startup sweep stops at a <name>.json entry that is not a regular file"

(* What one Exact directory holds as the startup sweep lists it
   ([Lane_addon_store.exact_directory] and [exact_directory_entry]): the
   names of its regular <name>.json files, and a refusal for each entry the
   sweep stops at, which fresh state deletes alone. A path that is not a
   directory is such an entry. *)
let exact_listing ~dir =
  let refusal path detail = { path; decoder = Exact_directory_entry; detail; recovery = record_alone path } in
  match Lane_addon_store.exact_directory dir with
  | Error code -> lstat_failed dir code
  | Ok Lane_addon_store.Exact_directory_absent -> Ok ([], [])
  | Ok Exact_directory_refused ->
    Ok ([], [ refusal dir "the startup sweep stops at an Exact directory that is not a directory" ])
  | Ok Exact_directory_present ->
    let* names = entries dir in
    let+ files, refusals =
      List.fold_left
        (fun state name ->
           let* files, refusals = state in
           let path = Filename.concat dir name in
           match Lane_addon_store.exact_directory_entry ~directory:dir name with
           | Ok (Lane_addon_store.Exact_file _) -> Ok (name :: files, refusals)
           | Ok (Exact_staged | Exact_gone) -> Ok (files, refusals)
           | Ok (Exact_refused reason) -> Ok (files, refusal path (entry_refusal reason) :: refusals)
           | Error code -> lstat_failed path code)
        (Ok ([], []))
        names
    in
    List.rev files, List.rev refusals

(* What fresh state leaves at a path an Exact file is read by. [run] opens
   that path and follows a symbolic link, but the listing refuses an entry
   the startup sweep stops at and fresh state deletes it, so the check does
   not open it either. *)
type left_at_path =
  | File_left
  | Nothing_left
  | Entry_refused of string

let left_at path =
  match
    Lane_addon_store.exact_directory_entry ~directory:(Filename.dirname path) (Filename.basename path)
  with
  | Ok (Lane_addon_store.Exact_file _) -> Ok File_left
  | Ok (Exact_staged | Exact_gone) -> Ok Nothing_left
  | Ok (Exact_refused reason) -> Ok (Entry_refused (entry_refusal reason))
  | Error code -> lstat_failed path code

type keyed_record =
  { record_path : string
  ; first : Yojson.Safe.t
  ; key : Exact.Retained_key.t
  }

(* The first read of an Exact record. [run] reads the record of a request at
   the path its declaration and request ID name, and compares the ids the
   record holds. A record whose ids name another path is refused alone: the
   proof link and observations its ids name belong to the record at that
   path. *)
let read_first ~after_read ~group ~name path =
  read_file ~after_read ~recovery:record_alone ~path (fun first ->
    let* ({ Exact.Retained_key.declaration_id; request_id; _ } as key) =
      decoded Exact_record (Exact.Retained_key.of_record first)
    in
    let stored =
      Filename.concat Lane_addon_store.exact_requests_directory (Filename.concat group name)
    in
    if String.equal stored (Lane_addon_store.exact_request_path ~declaration_id ~request_id)
    then Ok { record_path = path; first; key }
    else Error (Exact_record, "retained Exact record is stored under another request's key"))

(* The slot observations of one declaration, read once with the startup
   sweep's read: the request each file belongs to. The sweep stops at a file
   it cannot read, so the check refuses that file. *)
let read_slot_observations ~after_read store ~root report ~declaration_id =
  let dir = Filename.concat root (Exact_observation.directory ~declaration_id) in
  let* names, stray = exact_listing ~dir in
  let report = List.fold_left refused report stray in
  let* owned, report =
    List.fold_left
      (fun state name ->
         let* owned, report = state in
         let path = Filename.concat dir name in
         match read_file ~after_read ~recovery:record_alone ~path Result.ok with
         | Gone -> Ok (owned, report)
         | Unreadable refusal -> Ok (owned, refused report refusal)
         | Read json ->
           let* () = same_store store ~path (Option.to_list (Exact_observation.store_root json)) in
           (match Exact_observation.request_id ~store ~declaration_id ~file_name:name json with
            | Ok request_id -> Ok ((request_id, path) :: owned, counted report)
            | Error _ when removed path -> Ok (owned, report)
            | Error detail ->
              Ok
                ( owned
                , refused
                    report
                    { path; decoder = Exact_slot_observation; detail; recovery = record_alone path } )))
      (Ok ([], report))
      names
  in
  Ok (List.rev owned, report)

(* One record with its proof link: the record, the link, then the record
   again. Fresh state deletes a refused record with its link and the slot
   observations of its request: [run] reads that link with the record, and the
   observations are read with that link. A link the startup sweep stops at is
   judged before it is opened, and fresh state deletes it; like a link [run]
   cannot read, it takes the record with it. *)
let check_record ~after_read store ~root ~observations report { record_path; first; key } =
  let link = Filename.concat root (Exact.Retained_key.proof_path key) in
  let { Exact.Retained_key.request_id; _ } = key in
  let recovery _ =
    let observed =
      List.filter_map
        (fun (owner, file) -> if String.equal owner request_id then Some file else None)
        observations
    in
    Fresh_state (record_path :: List.filter exists (link :: observed))
  in
  let read_second proof =
    Ok
      (read_record ~after_read ~recovery report ~path:record_path (fun second ->
         decoded Exact_record (Exact.check_retained_record ~store ~first ~proof ~second)))
  in
  let* left = left_at link in
  match left with
  | Nothing_left -> read_second None
  | Entry_refused detail ->
    Ok (refused report { path = link; decoder = Exact_directory_entry; detail; recovery = recovery link })
  | File_left ->
    (match read_file ~after_read ~recovery ~path:link Result.ok with
     | Gone -> read_second None
     | Unreadable refusal -> Ok (refused report refusal)
     | Read proof ->
       let* () = same_store store ~path:link (Exact.proof_store_roots proof) in
       read_second (Some proof))

let link_name key = Filename.basename (Exact.Retained_key.proof_path key)

(* The proof links of one declaration that no record names. The server writes
   a record before its link, so the records are listed and read again after
   the links: a record written in between names its link too. A record read
   before is read again, since the startup sweep may have removed it and the
   same request id may have been written there since, with another digest and
   so another link. A record a fresh-state line deletes is not read again: the
   file at its path goes, so it keeps no link, and the line already names the
   link the check read with it. A link removed before it is refused is not
   refused. *)
let unnamed_proof_links ~after_read ~root report ~group ~group_dir ~declaration_id ~named_links =
  let dir = Filename.concat root (Exact.proof_directory ~declaration_id) in
  let* links, stray = exact_listing ~dir in
  let* again, stray_again = exact_listing ~dir:group_dir in
  let deleted = List.concat_map fresh_state_paths report.refusals in
  let later =
    List.filter_map
      (fun name ->
         let path = Filename.concat group_dir name in
         if List.mem path deleted
         then None
         else
           match read_first ~after_read ~group ~name path with
           | Read { key; _ } -> Some (link_name key)
           | Gone | Unreadable _ -> None)
      again
  in
  let named = named_links @ later in
  (* An entry a line already deletes is not refused again: a link the sweep
     stops at goes with its record's line, and the records listed again hold
     the entries their first listing refused. *)
  let report =
    List.fold_left refused report
      (List.filter (fun (refusal : refusal) -> not (List.mem refusal.path deleted))
         (stray @ stray_again))
  in
  Ok
    (List.fold_left
       (fun report link ->
          let path = Filename.concat dir link in
          if List.mem link named || not (exists path)
          then report
          else
            refused
              report
              { path
              ; decoder = Exact_proof_link
              ; detail = "no retained record names this original execution link"
              ; recovery = record_alone path
              })
       report
       links)

(* What the check keeps of one declaration between its records: the slot
   observations, read once the first record names the declaration, and the
   proof links the records read name. *)
type declaration_read =
  { declaration_id : string
  ; observations : (string * string) list
  ; named_links : string list
  }

(* Exact requests (RFC exact-request-skips-a-slot-that-refused-its-input 3.3).
   Per declaration the check reads a record, its proof link and the record
   again before it reads the next record, then the proof links no record
   names. The declaration comes from a record whose ids name its own path; the
   links of a declaration none of whose records can be read are not found. *)
let scan_exact_declaration ~after_read store ~root report ~group ~group_dir =
  let* listed, stray = exact_listing ~dir:group_dir in
  let report = List.fold_left refused report stray in
  let* report, declaration =
    List.fold_left
      (fun state name ->
         let* report, declaration = state in
         match read_first ~after_read ~group ~name (Filename.concat group_dir name) with
         | Gone -> Ok (report, declaration)
         | Unreadable refusal -> Ok (refused report refusal, declaration)
         | Read record ->
           let* report, ({ observations; named_links; _ } as declaration) =
             match declaration with
             | Some declaration -> Ok (report, declaration)
             | None ->
               let { Exact.Retained_key.declaration_id; _ } = record.key in
               let* observations, report =
                 read_slot_observations ~after_read store ~root report ~declaration_id
               in
               Ok (report, { declaration_id; observations; named_links = [] })
           in
           let* report = check_record ~after_read store ~root ~observations report record in
           Ok (report, Some { declaration with named_links = link_name record.key :: named_links }))
      (Ok (report, None))
      listed
  in
  match declaration with
  | None -> Ok report
  | Some { declaration_id; named_links; _ } ->
    unnamed_proof_links ~after_read ~root report ~group ~group_dir ~declaration_id ~named_links

(* Every entry below the Exact request store is a declaration's directory.
   The startup sweep stops at one that is not a directory, so
   [scan_exact_declaration] refuses it with its listing. *)
let scan_exact_requests ~after_read root =
  let store = Lane_addon_store.create ~root in
  let dir = Filename.concat root Lane_addon_store.exact_requests_directory in
  let* groups = entries dir in
  List.fold_left
    (fun result group ->
       let* report = result in
       scan_exact_declaration ~after_read store ~root report ~group ~group_dir:(Filename.concat dir group))
    (Ok empty)
    groups

(* The directories of one tool request scope below the store root, each under
   the scope's digest: owner records and request bodies. *)
let scope_directories ~root ~group =
  List.map (fun namespace -> Filename.concat root (Filename.concat namespace group))
    [ Lane_addon_store.tool_request_owners_directory
    ; Lane_addon_store.tool_request_bodies_directory
    ]

let scan_with ?(validate_tool_request=(fun (_ : Lane_addon_tool_request_owner.retained) -> Ok ()))
    ~after_read store ~base_path =
  let root = Lane_addon_store.directory ~masc_dir:(Common.masc_dir_from_base_path ~base_path) in
  let report =
    match store with
    | Store.Bindings -> scan_bindings ~after_read root
    | Native_claims -> scan_native_claims root
    | Actions ->
      scan_grouped ~after_read
        ~recovery:(fun ~group ~group_dir:_ -> receipt_with_binding root ~group) root
        Lane_addon_store.actions_directory ~entry:json_entry
        (fun ~group ~name ~path:_ json -> check_action ~group ~name json |> decoded Action_receipt)
    | Exact_requests ->
      scan_exact_requests ~after_read root
    | Tool_request_owners ->
      let module Owner = Lane_addon_tool_request_owner in
      (* A record is checked with the body it names: present, named by its
         digest, canonical JSON. Like records, the body is read by path; the
         owner, mode and link checks stay with the runtime reader. *)
      let read_body ~scope ~request_digest =
        let path = Filename.concat root (Lane_addon_store.tool_request_body_path ~scope ~request_digest) in
        Lane_addon_store.read_retained_record_bytes path
        |> Result.map_error (fun detail -> path ^ ": " ^ detail) in
      scan_groups root Lane_addon_store.tool_request_owners_directory
        (fun report ~group ~group_dir ->
          let* names = entries group_dir in
          (* Discovery reads a scope as a whole and fails it on one record it
             cannot read, so fresh state deletes the scope: its owner records
             and its request bodies. *)
          let recovery _ = Fresh_state (List.filter exists (scope_directories ~root ~group)) in
          (* Share verified body decoding while checking this physical scope.
             Every body read still observes the current bytes. Discard these
             retained bytes and JSON before the next group. *)
          let reader = Owner.Published_reader.create ~read_body in
          read_entries ~after_read ~recovery report ~dir:group_dir ~entry:tool_request_owner_entry
            (fun ~name ~path:_ json ->
              let* record =
                Owner.decode_published ~directory_name:group ~file_name:name json
                |> decoded Tool_request_owner in
              let of_this_record detail =
                Printf.sprintf "scope=%S request_id=%S request_digest=%s: %s"
                  (Owner.Record.scope record) (Owner.Record.request_id record)
                  (Owner.Record.request_digest record) detail in
              let* original =
                Owner.Published_reader.read reader ~directory_name:group ~file_name:name json
                |> Result.map_error of_this_record |> decoded Tool_request_owner in
              validate_tool_request original
              |> Result.map_error of_this_record |> decoded Tool_request_payload)
            names)
  in
  Result.map finish report

let scan = scan_with ~after_read:(fun _ -> ())

module For_testing = struct
  let scan = scan_with
end
