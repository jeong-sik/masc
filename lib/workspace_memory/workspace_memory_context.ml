include Workspace_memory_inventory

type ordinary_basis =
  { image : Keeper_memory_commit_notifications.snapshot
  ; successors : string Set_util.StringMap.t option
  }

type t =
  { observed_at : float
  ; keepers : keeper list
  ; ordinary_bases : ordinary_basis Set_util.StringMap.t
  }

open Result.Syntax
module Current = Keeper_memory_os_current
module Laws = Librarian_observation_laws
module Journal = Librarian_log_store
module String_set = Set_util.StringSet

let rec canonical = function
  | `Assoc fields -> `Assoc (List.map (fun (key, value) -> key, canonical value) fields
      |> List.sort (fun (a, _) (b, _) -> String.compare a b))
  | `List values -> `List (List.map canonical values)
  | value -> value

let hash value = Agent_core_sha256.hex (Yojson.Safe.to_string (canonical value))
let observation_json snapshot_json = function
  | Missing -> `Assoc ["status", `String "missing"]
  | Unavailable { detail; _ } -> `Assoc ["status", `String "unavailable"; "detail", `String detail]
  | Available snapshot -> `Assoc ["status", `String "available"; "snapshot", snapshot_json snapshot]

let departures_json departures = `Assoc
  [ "molted", `Int (List.length departures.molted)
  ; "absorbed", `Int (List.length departures.absorbed)
  ; "history_complete", `Bool (match departures.extent with Full -> true | Since_start _ -> false)
  ]

(* What {!fingerprint} hashes of a Keeper, its departures' identities aside. *)
let keeper_json keeper = `Assoc
  [ "keeper_id", `String keeper.keeper_id
  ; "ordinary", observation_json Keeper_memory_os_current.to_json keeper.ordinary
  ; "source_bound", observation_json Keeper_memory_source_current.to_json keeper.source_bound
  ; "departures", observation_json departures_json keeper.departures ]

let read_snapshot path read =
  try
    match Unix.stat path with
    | { Unix.st_kind = Unix.S_REG; _ } ->
      (try match read () with
       | Ok (Some snapshot) -> Available snapshot
       | Ok None -> unreadable (path ^ ": snapshot became unavailable during read")
       | Error detail -> unreadable detail
       with
       | Unix.Unix_error (error, operation, failed_path) ->
         unreadable (Printf.sprintf "%s: %s: %s" operation failed_path (Unix.error_message error))
       | Sys_error detail -> unreadable detail)
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      unreadable (path ^ ": snapshot is not a regular file")
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Missing
  | Unix.Unix_error (error, operation, path) ->
    unreadable (Printf.sprintf "%s: %s: %s" operation path (Unix.error_message error))
  | Sys_error detail -> unreadable detail

let discover ~keepers_dir =
  let failure error operation path =
    Printf.sprintf "%s: %s: %s" operation path (Unix.error_message error)
  in
  try
    match Unix.stat keepers_dir with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      (* Enumerate once, after observing a real directory. A vanished or
         unreadable directory is a failed inventory, never a fresh empty one. *)
      (try
         let files = Sys.readdir keepers_dir |> Array.to_list in
         (* A file whose stem is not a Keeper name declares no Keeper. One that
            does not read stays in the inventory under its file stem. *)
         let configured = List.filter_map (fun file ->
           if not (Filename.check_suffix file Config_dir_resolver.keeper_toml_suffix) then None
           else
             Filename.concat keepers_dir file
             |> Keeper_types_profile_toml.discover_keeper_toml_path
             |> Keeper_types_profile_toml.keeper_toml_discovery_name
             |> Option.map Keeper_id.Keeper_name.to_string) files in
         (* A snapshot can disappear independently of its journal.
            Such a Keeper must not silently vanish from the inventory. *)
         let journals =
           List.fold_left (fun seen file ->
             match Filename.chop_suffix_opt ~suffix:Journal.suffix file with
             | Some id -> String_set.add id seen
             | None ->
               match Filename.chop_suffix_opt ~suffix:Journal.archive_suffix file with
               | Some id -> String_set.add id seen
               | None -> seen) String_set.empty files
         in
         let ids = List.sort_uniq String.compare
           (String_set.elements journals @ configured
            @ List.filter_map Keeper_memory_os_current.keeper_id_of_filename files
            @ List.filter_map Keeper_memory_source_current.keeper_id_of_filename files) in
         if List.exists (fun id -> String.trim id = "") ids
         then Error "Keeper inventory contains a blank identity"
         else Ok (ids, journals)
       with
       | Unix.Unix_error (error, operation, path) -> Error (failure error operation path)
       | Sys_error detail -> Error detail)
    | { Unix.st_kind = Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error "Keeper memory directory is not a directory"
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) ->
    Error ("Keeper memory directory is missing: " ^ keepers_dir)
  | Unix.Unix_error (error, operation, path) -> Error (failure error operation path)
  | Sys_error detail -> Error detail

(* The ordinary facts the Keeper's commit log last saw leave by molt, and
   those an answer merged or revised into a fact the snapshot holds now (RFC
   shared-ledger-keeps-support-through-molt-and-revise §3.1, §3.2). Molt makes
   room and does not judge a fact wrong; a merge or a revision may restate the
   same knowledge or change it, which the curator judges. A fact a write
   superseded, or whose chain ends outside current Memory, is in neither. The
   log is read against the snapshot just read: a fact the snapshot holds
   again is current. Without a readable snapshot the departures are not known
   either. *)
let departures ~complete (left : Keeper_memory_left.t) =
  let molted =
    List.filter_map
      (fun (dropped : Keeper_memory_left.dropped) ->
         match dropped.why with
         | Keeper_memory_left.Molted _ -> Some dropped.left.fact
         | Keeper_memory_left.Dropped _ | Keeper_memory_left.Retracted _
         | Keeper_memory_left.Support_lost _ -> None)
      left.dropped
  in
  let absorbed =
    List.filter_map
      (fun (absorbed : Keeper_memory_left.absorbed) ->
         match absorbed.how, absorbed.into_current with
         | (Keeper_memory_left.Merged | Keeper_memory_left.Revised), true ->
           Some { earlier = absorbed.left.fact; into = absorbed.into }
         | (Keeper_memory_left.Merged | Keeper_memory_left.Revised), false
         | Keeper_memory_left.Superseded, (true | false) -> None)
      left.absorbed
  in
  let extent =
    if complete then Full
    else
      let exited =
        List.filter_map (fun (row : Keeper_memory_left.dropped) ->
          match row.why with
          | Molted _ -> None
          | Dropped _ | Retracted _ | Support_lost _ ->
            Some (Agent_core_sha256.hex row.left.fact.claim)) left.dropped in
      let ended =
        List.fold_left (fun ids (row : Keeper_memory_left.dropped) ->
          match row.why with
          | Molted _ -> ids
          | Dropped _ | Retracted _ | Support_lost _ ->
            String_set.add (Keeper_memory_os_types.memory_id row.left.fact) ids)
          String_set.empty left.dropped in
      let absorbed =
        List.filter_map (fun (row : Keeper_memory_left.absorbed) ->
          match row.how, row.into_current with
          | Superseded, _ | (Merged | Revised), true -> Some (Agent_core_sha256.hex row.left.fact.claim)
          | (Merged | Revised), false ->
            if String_set.mem row.into ended then Some (Agent_core_sha256.hex row.left.fact.claim)
            else None) left.absorbed in
      Since_start (List.sort_uniq String.compare (exited @ absorbed))
  in
  Available { molted; absorbed; extent }
;;

(* Keep the steps from the very same scan that resolved the endpoints.
   A supersession can be a step even though it never supplies a claim. *)
let successors (left : Keeper_memory_left.t) =
  let module Map = Set_util.StringMap in
  List.fold_left (fun steps (entry : Keeper_memory_left.absorbed) ->
    if entry.into_current then
      let source = Keeper_memory_os_types.memory_id entry.left.fact in
      Map.add source entry.named_into steps
    else steps) Map.empty left.absorbed
;;

(* What a Keeper's snapshot, journal and archive say, without asking its
   Memory writer. *)
type files =
  { ordinary : Current.t observation
  ; file : Keeper_memory_commit_notifications.snapshot option
  ; departures : departures observation
  ; successors : string Set_util.StringMap.t
  ; unreadable : int
  ; journal : Librarian_archive.journal
  }

type unread =
  | Snapshot_unread of gap
  | History_unread of
      { ordinary : Current.t observation
      ; file : Keeper_memory_commit_notifications.snapshot option
      ; detail : string
      }

let read_files ~keepers_dir ~keeper_id =
  let read current file ordinary =
    match Keeper_memory_left.read_for_ledger ~keepers_dir ~keeper_id ~current with
    | Error detail -> Error (History_unread { ordinary; file; detail })
    | Ok (left, journal) ->
      Ok
        { ordinary
        ; file
        ; departures = departures ~complete:journal.continuous left
        ; successors = successors left
        ; unreadable = left.unreadable
        ; journal
        }
  in
  match read_snapshot (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
          (fun () -> Current.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id) with
  | Unavailable gap -> Error (Snapshot_unread gap)
  | Missing -> read [] None Missing
  | Available (snapshot, digest) ->
    let hash = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ digest in
    read snapshot.facts (Some (snapshot.revision, hash)) (Available snapshot)
;;

(* One commit of one Keeper collects the inventory of all of them, and an
   archive holds every fact its Keeper ever lost. The files of the others did
   not change, so they are not decoded again. *)
let kept_files : (string * string, files) File_version_cache.Strict.Paths.t =
  File_version_cache.Strict.Paths.create ()
;;

let files ~keepers_dir ~keeper_id =
  File_version_cache.Strict.Paths.load
    kept_files
    (keepers_dir, keeper_id)
    ~paths:(fun () ->
      Some
        [ Current.path_for_keepers_dir ~keepers_dir ~keeper_id
        ; Journal.path_for_keepers_dir ~keepers_dir ~keeper_id
        ; Journal.archive_path_for_keepers_dir ~keepers_dir ~keeper_id
        ])
    ~decode:(fun () -> read_files ~keepers_dir ~keeper_id)
;;

(* The law's incomplete flag remains the decision. An offline or not-yet
   started writer, for instance, can warn without denying the read. Keep
   the reason from this sample instead of asking the writer again. *)
let writer_gap ~mismatch ~detail (verdict : Keeper_memory_observation.assessment) =
  if not verdict.incomplete then None
  else
    let reason = match verdict.warning with
      | Some Busy -> Writer_busy
      | Some Changed -> Writer_changed
      | Some (Stopped _) -> Writer_stopped
      | Some Mismatch -> mismatch
      | Some Journal_mismatch -> Writer_history_mismatch
      | Some Offline -> Writer_offline
      | Some Not_started -> Writer_not_started
      | Some Booting -> Writer_booting
      | Some Retired -> Writer_retired
      | None -> Unconfirmed
    in
    Some (gap reason detail)
;;

let inventory_of_files ~had_journal ~verified
    ({ ordinary; file; departures; unreadable; journal; successors } : files) =
  let named =
    Option.map (fun (_, (line : Librarian_log.line)) ->
      let revision =
        match line with Started { revision; _ } -> revision | Committed c -> c.revision
      in
      revision, Librarian_log.snapshot_after line) journal.live
  in
  (* These are the checks supplied to the inventory law. Keep all failed
     checks from this read, including when a damaged entry also breaks the
     sequence. A checkpoint may cover a valid suffix without a full past. *)
  let interruptions =
    let range = if journal.suffix_covered then [] else [History_sequence_unconfirmed] in
    if had_journal && Option.is_none named then History_head_unconfirmed :: range else range
  in
  let same (a : Agent_core.Checkpoint_objects.digest) (b : Agent_core.Checkpoint_objects.digest) =
    String.equal (a :> string) (b :> string)
  in
  let basis successors =
    if verified then Option.map (fun image -> { image; successors }) file else None
  in
  match Laws.inventory_read same file named (interruptions = []) unreadable with
  | Joined -> (ordinary, departures), basis (Some successors)
  | Current_only when not had_journal && Option.is_none named && unreadable = 0 ->
    (* A standalone snapshot is a valid source for current facts.
       It cannot authorize retirement of absent claims. *)
    (ordinary, Available { molted = []; absorbed = []; extent = Since_start [] }), None
  | Current_only ->
    let detail = "Memory history is incomplete. Earlier support remains unresolved." in
    let observed =
      if unreadable = 0 then interruptions else History_unreadable_entries :: interruptions
    in
    let missing = match observed with
      | reason :: also -> gap ~also reason detail
      | [] -> gap Unconfirmed detail
    in
    (* Current_only with a named tail already matched the file's revision
       and digest. Retain that starting point across unrelated rewrites
       only when the suffix is covered. Never infer an earlier exit. *)
    let current = if Option.is_some named && journal.suffix_covered then basis None else None in
    (ordinary, Unavailable missing), current
  | Split_store ->
    let detail = "Memory and its journal disagree. Recheck after recovery." in
    let mismatch = gap Store_mismatch detail in
    (Unavailable mismatch, Unavailable mismatch), None
;;

(* The writer is asked on every read: it can stop vouching for files that did
   not change. *)
let read_ordinary ~base_path ~keepers_dir ~keeper_id ~had_journal =
  let watch = Keeper_memory_observation.watch ~base_path ~keeper_id in
  match files ~keepers_dir ~keeper_id with
  | Error (Snapshot_unread gap) -> (Unavailable gap, Unavailable gap), None
  | Error (History_unread { ordinary; file; detail }) ->
    let current =
      match Keeper_memory_observation.assess_snapshot watch file
            |> writer_gap ~mismatch:Writer_snapshot_mismatch
                 ~detail:"The Memory writer could not confirm the snapshot." with
      | None -> ordinary
      | Some gap -> Unavailable gap
    in
    (current, Unavailable (gap History_read_failed detail)), None
  | Ok row ->
    let verdict = Keeper_memory_observation.assess_journal watch row.journal in
    match writer_gap ~mismatch:Writer_history_mismatch
            ~detail:"The Memory writer could not confirm the scanned journal." verdict with
    | Some gap -> (Unavailable gap, Unavailable gap), None
    | None -> inventory_of_files ~had_journal ~verified:(Option.is_none verdict.warning) row
;;

type original_state =
  | In_snapshot
  | Merged_or_revised
  | Archived_by_molt
  | Not_in_snapshot
  | Unresolved
[@@deriving enumerate]

(* A page may name several originals from the same store. Hash each
   candidate at most once, and stop at the last requested identity. *)
let original_states requested (ordinary, departures) =
  let module Map = Set_util.StringMap in
  let rec scan state fact_of ((wanted, found) as acc) rows =
    if String_set.is_empty wanted then acc
    else match rows with
      | [] -> acc
      | row :: later ->
        let id = Keeper_memory_os_types.memory_id (fact_of row) in
        let next =
          if String_set.mem id wanted
          then String_set.remove id wanted, Map.add id state found
          else acc
        in
        scan state fact_of next later
  in
  match ordinary with
  | Missing | Unavailable _ -> Map.empty
  | Available (snapshot : Current.t) ->
    let current = scan In_snapshot Fun.id (requested, Map.empty) snapshot.facts in
    match departures with
    | Missing | Unavailable _ -> snd current
    | Available (left : departures) ->
      let archived = scan Archived_by_molt Fun.id current left.molted in
      let wanted, found =
        scan Merged_or_revised (fun (row : absorbed) -> row.earlier) archived left.absorbed
      in
      String_set.fold (fun id -> Map.add id Not_in_snapshot) wanted found
;;

(* No source-bound files or unrequested stores are opened. A historical
   Keeper name is never used as a path unless it was discovered and valid. *)
(* The two projections share discovery and writer confirmation. Project
   immediately, so a small request never retains another fact's statement. *)
let observe_requested ~base_path ~reads_keeper ~sources ~project ~missing ~unavailable =
  let module Map = Set_util.StringMap in
  let request by_keeper (owner, id) =
    if not (Keeper_memory_os_types.is_ordinary_memory_id id) then by_keeper
    else Map.update owner (fun ids ->
      Some (String_set.add id (Option.value ids ~default:String_set.empty))) by_keeper
  in
  let requested = List.fold_left request Map.empty sources in
  let unresolved ~keeper_id:_ ~memory_id:_ = unavailable in
  if Map.is_empty requested then unresolved
  else
    let binding = Keeper_memory_writers.binding ~base_path in
    let keepers_dir = binding.keepers_dir in
    match discover ~keepers_dir with
    | Error _ -> unresolved
    | Ok (ids, journals) ->
      let read states keeper_id =
        match Map.find_opt keeper_id requested with
        | None -> states
        | Some wanted ->
          let result =
            if Result.is_ok (Keeper_id.Keeper_name.of_string keeper_id) && reads_keeper keeper_id
            then
              read_ordinary ~base_path ~keepers_dir ~keeper_id
                ~had_journal:(String_set.mem keeper_id journals)
              |> fst
              |> project wanted
            else Fun.const unavailable
          in
          Map.add keeper_id result states
      in
      let states = List.fold_left read Map.empty ids in
      if not (Keeper_memory_writers.current ~base_path binding) then unresolved
      else fun ~keeper_id ~memory_id ->
        match Map.find_opt keeper_id requested with
        | Some ids when String_set.mem memory_id ids ->
          (match Map.find_opt keeper_id states with
           | Some resolve -> resolve memory_id
           | None -> missing)
        | None | Some _ -> unavailable
;;

let observe_originals ~base_path ~reads_keeper ~sources =
  let project wanted stores =
    let states = original_states wanted stores in
    fun id -> Option.value (Set_util.StringMap.find_opt id states) ~default:Unresolved
  in
  observe_requested ~base_path ~reads_keeper ~sources ~project
    ~missing:Unresolved ~unavailable:Unresolved
;;

let observe_statements ~base_path ~reads_keeper ~sources =
  let module Map = Set_util.StringMap in
  let project wanted (ordinary, _) =
    match ordinary with
    | Unavailable gap -> Fun.const (Unavailable gap)
    | Missing -> Fun.const Missing
    | Available (snapshot : Current.t) ->
      let claims = List.fold_left (fun found (fact : Keeper_memory_os_types.fact) ->
        let id = Keeper_memory_os_types.memory_id fact in
        if String_set.mem id wanted then Map.add id fact.claim found else found)
        Map.empty snapshot.facts in
      fun id -> match Map.find_opt id claims with
        | Some text -> Available text
        | None -> Missing
  in
  observe_requested ~base_path ~reads_keeper ~sources ~project ~missing:Missing
    ~unavailable:(Unavailable (gap Unconfirmed "Cannot confirm the requested Keeper source."))
;;

let read_keeper ~base_path ~keepers_dir ~journals keeper_id =
  let (ordinary, departures), basis =
    read_ordinary ~base_path ~keepers_dir ~keeper_id ~had_journal:(String_set.mem keeper_id journals)
  in
  { keeper_id
  ; ordinary
  ; source_bound = read_snapshot
      (Keeper_memory_source_current.path_for_keepers_dir ~keepers_dir ~keeper_id)
      (fun () -> Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id)
  ; departures
  }, basis

let collect ~base_path =
  let binding = Keeper_memory_writers.binding ~base_path in
  let keepers_dir = binding.keepers_dir in
  let* ids, journals = discover ~keepers_dir in
  let collect_one bases id =
    let keeper, stamp = read_keeper ~base_path ~keepers_dir ~journals id in
    Set_util.StringMap.update id (fun _ -> stamp) bases, keeper
  in
  let ordinary_bases, keepers = List.fold_left_map collect_one Set_util.StringMap.empty ids in
  if Keeper_memory_writers.current ~base_path binding
  then Ok { observed_at = Time_compat.now (); keepers; ordinary_bases }
  else Error "memory_store_changed"

let keepers t = t.keepers
let ordinary_bases t = t.ordinary_bases
(* Different departures can have identical counts and current facts.
   Include their identities only in the local comparison. *)
let fingerprint t =
  let detail (k : keeper) =
    let evidence =
      match k.departures with
      | Missing | Unavailable _ -> `Null
      | Available { molted; absorbed; extent } ->
        let id (f : Keeper_memory_os_types.fact) = `String (Agent_core_sha256.hex f.claim) in
        `List
          [ `List (List.map id molted)
          ; `List (List.map (fun a -> `List [ id a.earlier; `String a.into ]) absorbed)
          ; (match extent with
             | Full -> `Null
             | Since_start exits -> `List (List.map (fun digest -> `String digest) exits))
          ]
    in
    `List [ keeper_json k; evidence ]
  in
  hash (`List (List.map detail t.keepers))
;;

type view =
  { generated_at : float
  ; discovery : (keeper list, string) result
  }

let observe ~base_path =
  match collect ~base_path with
  | Ok t -> { generated_at = t.observed_at; discovery = Ok t.keepers }
  | Error detail -> { generated_at = Time_compat.now (); discovery = Error detail }
