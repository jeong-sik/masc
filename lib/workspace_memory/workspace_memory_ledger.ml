type fact_ref =
  | Ordinary of
      { keeper_id : string
      ; claim_sha256 : string
      }
  | Source_bound of
      { keeper_id : string
      ; path : string
      ; claim_sha256 : string
      }

type disposition =
  | Claim_member of string
  | Conflict_member of string
  | Excluded of string

type pending_fact =
  { fact : fact_ref
  ; claim : string
  }

open Result.Syntax
let schema = "workspace.memory.ledger.v1"
let ordinary_store_name = "ordinary"
let source_bound_store_name = "source_bound"

let compare_fact_ref a b =
  let key = function
    | Ordinary { keeper_id; claim_sha256 } -> keeper_id, 0, "", claim_sha256
    | Source_bound { keeper_id; path; claim_sha256 } -> keeper_id, 1, path, claim_sha256
  in
  let keeper_a, store_a, path_a, hash_a = key a
  and keeper_b, store_b, path_b, hash_b = key b in
  match String.compare keeper_a keeper_b with
  | 0 ->
    (match Int.compare store_a store_b with
     | 0 ->
       (match String.compare path_a path_b with
        | 0 -> String.compare hash_a hash_b
        | order -> order)
     | order -> order)
  | order -> order

module Fact_map = Map.Make (struct
    type t = fact_ref
    let compare = compare_fact_ref
  end)

module String_map = Map.Make (String)
module String_set = Set_util.StringSet

type t =
  { claims : string String_map.t
  ; conflicts : string String_map.t
  ; dispositions : disposition Fact_map.t
  }

type corroboration_stage =
  | Observed
  | Consolidated
  | Crystallized

let corroboration_stage_to_string = function
  | Observed -> "observed"
  | Consolidated -> "consolidated"
  | Crystallized -> "crystallized"

type carried_support = { claim_id : string; keeper_id : string }

type claim_provenance =
  { claim_id : string
  ; claim : string
  ; stage : corroboration_stage
  ; supporting_keepers : string list
  ; support_count : int
  ; has_source_bound : bool
  }

type provenance_change =
  { provenance : claim_provenance
  ; prior_stage : corroboration_stage
  ; prior_support_count : int
  ; vanished_keepers : string list
  ; reduced_keepers : string list
  }

type previous_claim = { previous_id : string; origins : string list }

type reconciliation =
  { ledger : t
  ; current_facts : pending_fact list
  ; new_facts : pending_fact list
  ; vanished : fact_ref list
  ; previous_claims : previous_claim list Fact_map.t
  }

let previous_claim_ids read =
  Fact_map.map (List.map (fun prior -> prior.previous_id)) read.previous_claims

type detailed_reconciliation =
  { observed_ledger : t
  ; reconciliation : reconciliation
  ; retracted_claims : string list
  ; shrank_claims : provenance_change list
  ; dissolved_conflicts : string list
  ; carried : carried_support list
  }

let empty =
  { claims = String_map.empty; conflicts = String_map.empty; dispositions = Fact_map.empty }

let claims t = String_map.bindings t.claims
let conflicts t = String_map.bindings t.conflicts
let dispositions t = Fact_map.bindings t.dispositions
let claim_text t claim_id = String_map.find_opt claim_id t.claims
let conflict_description t conflict_id = String_map.find_opt conflict_id t.conflicts
let disposition t fact = Fact_map.find_opt fact t.dispositions

let fact_keeper_id = function
  | Ordinary { keeper_id; _ } | Source_bound { keeper_id; _ } -> keeper_id

let fact_is_source_bound = function
  | Ordinary _ -> false
  | Source_bound _ -> true

let stage_of ~supporting_keepers ~has_source_bound =
  match supporting_keepers with
  | [] | [ _ ] -> Observed
  | _ :: _ :: _ -> if has_source_bound then Crystallized else Consolidated

type support =
  { keepers : String_set.t
  ; facts : int
  ; file_bound : bool
  }

let no_support = { keepers = String_set.empty; facts = 0; file_bound = false }

let support_for groups id =
  Option.value (String_map.find_opt id groups) ~default:no_support
;;

let include_member groups id fact =
  let prior = support_for groups id in
  String_map.add id
    { keepers = String_set.add (fact_keeper_id fact) prior.keepers
    ; facts = prior.facts + 1
    ; file_bound = prior.file_bound || fact_is_source_bound fact }
    groups
;;

let collect_support t ~wanted =
  Fact_map.fold (fun fact disposition groups ->
    match disposition with
    | Claim_member id when wanted id -> include_member groups id fact
    | Claim_member _ | Conflict_member _ | Excluded _ -> groups)
    t.dispositions String_map.empty
;;

let provenance claim_id claim { keepers; facts; file_bound } =
  let supporting_keepers = String_set.elements keepers in
  let stage = stage_of ~supporting_keepers ~has_source_bound:file_bound in
  { claim_id; claim; stage; supporting_keepers; support_count = facts; has_source_bound = file_bound }
;;

let claim_provenance_table t =
  let groups = collect_support t ~wanted:(fun _ -> true) in
  String_map.mapi (fun id text -> provenance id text (support_for groups id)) t.claims
;;

let claim_provenance t ~claim_id =
  String_map.find_opt claim_id (claim_provenance_table t)

let all_claim_provenance t =
  String_map.bindings (claim_provenance_table t) |> List.map snd

let named_entries dispositions =
  Fact_map.fold
    (fun _ disposition (claims, conflicts) ->
       match disposition with
       | Claim_member id -> String_set.add id claims, conflicts
       | Conflict_member id -> claims, String_set.add id conflicts
       | Excluded _ -> claims, conflicts)
    dispositions
    (String_set.empty, String_set.empty)

(* The curator writes one sentence over all the members of an entry, so one
   member the reader may not read takes the entry away. The entry's other
   members go with it, because a disposition names an entry the ledger holds. *)
let for_reader ~reads_keeper t =
  let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
  let readable fact _ = reads_keeper (fact_keeper_id fact) in
  let readable, hidden =
    Fact_map.partition readable t.dispositions
  in
  let withheld_claims, withheld_conflicts = named_entries hidden in
  let claim_stays id = not (String_set.mem id withheld_claims) in
  let conflict_stays id = not (String_set.mem id withheld_conflicts) in
  { claims = String_map.filter (fun id _ -> claim_stays id) t.claims
  ; conflicts = String_map.filter (fun id _ -> conflict_stays id) t.conflicts
  ; dispositions =
      Fact_map.filter
        (fun _ -> function
           | Claim_member id -> claim_stays id
           | Conflict_member id -> conflict_stays id
           | Excluded _ -> true)
        readable
  }

(* Remove only the vanished facts themselves. A multi-Keeper shared claim
   survives as long as at least one corroborating member remains, so updating
   or dropping one Keeper's fact shrinks provenance without wiping out
   surviving Keepers' truth; a claim is retracted only when zero supporting
   members remain. A conflict that loses a member and drops below two
   remaining members dissolves so a lone surviving fact re-enters [new_facts]. *)
let remove_with_details facts t =
  let lost_conflicts =
    List.fold_left
      (fun conflicts fact ->
         match Fact_map.find_opt fact t.dispositions with
         | Some (Conflict_member id) -> String_set.add id conflicts
         | Some (Claim_member _ | Excluded _) | None -> conflicts)
      String_set.empty
      facts
  in
  let dispositions_after_vanished =
    List.fold_left (fun map fact -> Fact_map.remove fact map) t.dispositions facts
  in
  let conflict_member_counts =
    Fact_map.fold
      (fun _ disposition counts ->
         match disposition with
         | Conflict_member id ->
           let prev = Option.value ~default:0 (String_map.find_opt id counts) in
           String_map.add id (prev + 1) counts
         | Claim_member _ | Excluded _ -> counts)
      dispositions_after_vanished
      String_map.empty
  in
  let dissolved_conflicts =
    String_set.filter
      (fun id ->
         match String_map.find_opt id conflict_member_counts with
         | None | Some 0 | Some 1 -> true
         | Some _ -> false)
      lost_conflicts
  in
  let dispositions =
    Fact_map.filter
      (fun _ -> function
         | Conflict_member id -> not (String_set.mem id dissolved_conflicts)
         | Claim_member _ | Excluded _ -> true)
      dispositions_after_vanished
  in
  let named_claims, named_conflicts = named_entries dispositions in
  let next_ledger =
    { claims = String_map.filter (fun id _ -> String_set.mem id named_claims) t.claims
    ; conflicts = String_map.filter (fun id _ -> String_set.mem id named_conflicts) t.conflicts
    ; dispositions
    }
  in
  next_ledger, String_set.elements dissolved_conflicts

(* Codec *)

let fact_ref_fields = function
  | Ordinary { keeper_id; claim_sha256 } ->
    [ "keeper_id", `String keeper_id
    ; "store", `String ordinary_store_name
    ; "claim_sha256", `String claim_sha256 ]
  | Source_bound { keeper_id; path; claim_sha256 } ->
    [ "keeper_id", `String keeper_id
    ; "store", `String source_bound_store_name
    ; "path", `String path
    ; "claim_sha256", `String claim_sha256 ]

let fact_ref_to_json fact = `Assoc (fact_ref_fields fact)

let disposition_json = function
  | Claim_member claim_id -> `Assoc ["kind", `String "claim"; "claim_id", `String claim_id]
  | Conflict_member conflict_id ->
    `Assoc ["kind", `String "conflict"; "conflict_id", `String conflict_id]
  | Excluded reason -> `Assoc ["kind", `String "excluded"; "reason", `String reason]

let to_json t =
  `Assoc
    [ "schema", `String schema
    ; ( "claims"
      , `List (List.map (fun (claim_id, claim) ->
          `Assoc ["claim_id", `String claim_id; "claim", `String claim]) (claims t)) )
    ; ( "conflicts"
      , `List (List.map (fun (conflict_id, description) ->
          `Assoc ["conflict_id", `String conflict_id; "description", `String description])
          (conflicts t)) )
    ; ( "facts"
      , `List (List.map (fun (fact, disposition) ->
          `Assoc (fact_ref_fields fact @ ["disposition", disposition_json disposition]))
          (dispositions t)) ) ]

let sha256 t = Agent_core_sha256.hex (Yojson.Safe.to_string (to_json t))

let nonblank ~what = function
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error (what ^ " must be a nonblank string")

let sha256_hex ~what = function
  | `String value when String_util.is_lowercase_sha256_hex value -> Ok value
  | _ -> Error (what ^ " must be 64 lowercase hex digits")

let array ~what = function
  | `List values -> Ok values
  | _ -> Error (what ^ " must be an array")

let decode_disposition json =
  let kind = match json with
    | `Assoc fields -> List.assoc_opt "kind" fields
    | _ -> None
  in
  match kind with
  | Some (`String "claim") ->
    let* fields =
      Json_decode_fields.object_fields
        ~context:"claim disposition"
        ~required:["kind"; "claim_id"]
        json in
    let* claim_id = nonblank ~what:"claim_id" (List.assoc "claim_id" fields) in
    Ok (Claim_member claim_id)
  | Some (`String "conflict") ->
    let* fields =
      Json_decode_fields.object_fields
        ~context:"conflict disposition"
        ~required:["kind"; "conflict_id"]
        json in
    let* conflict_id = nonblank ~what:"conflict_id" (List.assoc "conflict_id" fields) in
    Ok (Conflict_member conflict_id)
  | Some (`String "excluded") ->
    let* fields =
      Json_decode_fields.object_fields
        ~context:"excluded disposition"
        ~required:["kind"; "reason"]
        json in
    let* reason = nonblank ~what:"reason" (List.assoc "reason" fields) in
    Ok (Excluded reason)
  | _ -> Error "disposition kind must be claim, conflict or excluded"

let decode_fact_ref_fields ~extra json =
  let store = match json with
    | `Assoc fields -> List.assoc_opt "store" fields
    | _ -> None
  in
  let* fields, fact_of_fields =
    match store with
    | Some (`String name) when String.equal name ordinary_store_name ->
      let* fields =
        Json_decode_fields.object_fields
          ~context:"ordinary fact"
          ~required:(["keeper_id"; "store"; "claim_sha256"] @ extra)
          json
      in
      Ok (fields, fun ~keeper_id ~claim_sha256 -> Ok (Ordinary { keeper_id; claim_sha256 }))
    | Some (`String name) when String.equal name source_bound_store_name ->
      let* fields =
        Json_decode_fields.object_fields
          ~context:"source-bound fact"
          ~required:(["keeper_id"; "store"; "path"; "claim_sha256"] @ extra)
          json
      in
      Ok (fields, fun ~keeper_id ~claim_sha256 ->
        let* path = nonblank ~what:"path" (List.assoc "path" fields) in
        Ok (Source_bound { keeper_id; path; claim_sha256 }))
    | _ -> Error "fact store must be ordinary or source_bound"
  in
  let* keeper_id = nonblank ~what:"keeper_id" (List.assoc "keeper_id" fields) in
  let* claim_sha256 = sha256_hex ~what:"claim_sha256" (List.assoc "claim_sha256" fields) in
  let* fact = fact_of_fields ~keeper_id ~claim_sha256 in
  Ok (fact, fields)

let fact_ref_of_json json =
  let* fact, _ = decode_fact_ref_fields ~extra:[] json in
  Ok fact

let decode_fact json =
  let* fact, fields = decode_fact_ref_fields ~extra:["disposition"] json in
  let* disposition = decode_disposition (List.assoc "disposition" fields) in
  Ok (fact, disposition)

let decode_entry ~what ~id_field ~text_field json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:what
      ~required:[id_field; text_field]
      json in
  let* id = nonblank ~what:id_field (List.assoc id_field fields) in
  let* text = nonblank ~what:text_field (List.assoc text_field fields) in
  Ok (id, text)

let unique_entries ~what entries =
  List.fold_left
    (fun map (id, text) ->
       let* map = map in
       if String_map.mem id map then Error (Printf.sprintf "%s %S is listed twice" what id)
       else Ok (String_map.add id text map))
    (Ok String_map.empty)
    entries

let check_references t =
  let* () =
    Fact_map.fold
      (fun _ disposition checked ->
         let* () = checked in
         match disposition with
         | Claim_member id when not (String_map.mem id t.claims) ->
           Error (Printf.sprintf "a fact names absent claim_id %S" id)
         | Conflict_member id when not (String_map.mem id t.conflicts) ->
           Error (Printf.sprintf "a fact names absent conflict_id %S" id)
         | Claim_member _ | Conflict_member _ | Excluded _ -> Ok ())
      t.dispositions
      (Ok ())
  in
  let named_claims, named_conflicts = named_entries t.dispositions in
  let unnamed ~what named entries =
    match List.find_opt (fun (id, _) -> not (String_set.mem id named)) (String_map.bindings entries) with
    | Some (id, _) -> Error (Printf.sprintf "%s %S has no member" what id)
    | None -> Ok ()
  in
  let* () = unnamed ~what:"claim" named_claims t.claims in
  unnamed ~what:"conflict" named_conflicts t.conflicts

let of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"ledger"
      ~required:["schema"; "claims"; "conflicts"; "facts"]
      json in
  let* () =
    match List.assoc "schema" fields with
    | `String value when String.equal value schema -> Ok ()
    | _ -> Error ("ledger schema must be " ^ schema)
  in
  let* claims = array ~what:"claims" (List.assoc "claims" fields) in
  let* claims =
    Masc_result_list.map (decode_entry ~what:"claim" ~id_field:"claim_id" ~text_field:"claim") claims
  in
  let* claims = unique_entries ~what:"claim_id" claims in
  let* conflicts = array ~what:"conflicts" (List.assoc "conflicts" fields) in
  let* conflicts =
    Masc_result_list.map (decode_entry ~what:"conflict" ~id_field:"conflict_id" ~text_field:"description")
      conflicts
  in
  let* conflicts = unique_entries ~what:"conflict_id" conflicts in
  let* facts = array ~what:"facts" (List.assoc "facts" fields) in
  let* facts = Masc_result_list.map decode_fact facts in
  let* dispositions =
    List.fold_left
      (fun map (fact, disposition) ->
         let* map = map in
         if Fact_map.mem fact map then Error "a fact is listed twice"
         else Ok (Fact_map.add fact disposition map))
      (Ok Fact_map.empty)
      facts
  in
  let t = { claims; conflicts; dispositions } in
  let* () = check_references t in
  Ok t

(* Store *)

let dirname = Masc_entry.(name Workspace_memory)

let directory ~base_path =
  Filename.concat (Filename.concat base_path Common.masc_dirname) dirname

let path ~base_path = Filename.concat (directory ~base_path) "ledger.json"

let io f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | File_lock_eio.Flock_timeout { caller; path; attempts } ->
    Error (Printf.sprintf "%s: flock timeout on %s after %d attempts" caller path attempts)
  | Unix.Unix_error (error, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))
  | Sys_error detail -> Error detail
  | Eio.Io _ as exn -> Error (Printexc.to_string exn)

(* A base path that does not exist is a wrong path, not a fresh workspace.
   [save] would otherwise create it and [load] would read it as [empty]. *)
let require_base ~base_path =
  if Sys.is_directory base_path then Ok ()
  else Error (base_path ^ ": workspace base is not a directory")

let decode_file ~base_path text =
  let path = path ~base_path in
  let* json =
    try Ok (Yojson.Safe.from_string text) with
    | Yojson.Json_error detail -> Error (path ^ ": " ^ detail)
  in
  of_json json |> Result.map_error (fun detail -> path ^ ": " ^ detail)

let load_unlocked ~base_path =
  match Fs_compat.load_file_opt (path ~base_path) with
  | None -> Ok empty
  | Some text -> decode_file ~base_path text

(* Lock-free atomic snapshot read: [save] writes via staged atomic rename, so
   readers never acquire a workspace-global flock and never block sibling Keepers. *)
let load ~base_path =
  io (fun () ->
    let* () = require_base ~base_path in
    if Sys.file_exists (directory ~base_path) then
      load_unlocked ~base_path
    else
      Ok empty)

let save_unlocked ~base_path t =
  match
    Fs_compat.save_file_atomic_strict_staged
      (path ~base_path)
      (Yojson.Safe.to_string (to_json t))
  with
  | Ok () -> Ok ()
  | Error failure ->
    (match failure.exception_ with
     | Eio.Cancel.Cancelled _ as exn ->
       Printexc.raise_with_backtrace exn failure.backtrace
     | _ -> Error (Fs_compat.atomic_replace_failure_to_string failure))

let save ~base_path t =
  io (fun () ->
    let* () = require_base ~base_path in
    Fs_compat.mkdir_p (directory ~base_path);
    let changed_directory = Fs_compat.realpath_lenient (directory ~base_path) in
    let attempted_write = ref false in
    Fun.protect
      ~finally:(fun () ->
        if !attempted_write then Workspace_memory_changed.written ~directory:changed_directory)
      (fun () ->
         File_lock_eio.with_lock (path ~base_path) (fun () ->
           attempted_write := true;
           save_unlocked ~base_path t)))

let update_with_result ~base_path f =
  io (fun () ->
    let* () = require_base ~base_path in
    Fs_compat.mkdir_p (directory ~base_path);
    let changed_directory = Fs_compat.realpath_lenient (directory ~base_path) in
    let attempted_write = ref false in
    Fun.protect
      ~finally:(fun () ->
        if !attempted_write then Workspace_memory_changed.written ~directory:changed_directory)
      (fun () ->
         File_lock_eio.with_lock (path ~base_path) (fun () ->
           let* current = load_unlocked ~base_path in
           let* next, result = f current in
           let ledger_path = path ~base_path in
           if Sys.file_exists ledger_path && String.equal (sha256 current) (sha256 next) then
             Ok (next, result)
           else begin
             attempted_write := true;
             let* () = save_unlocked ~base_path next in
             Ok (next, result)
           end)))

let update ~base_path f =
  update_with_result ~base_path (fun current -> let+ next = f current in next, ())
  |> Result.map fst

type read_source = World_database | Curator_ledger

type observation =
  | Missing
  | Unavailable of string
  | Available of
      { ledger_sha256 : string
      ; claim_count : int
      ; conflict_count : int
      ; source : read_source
      ; briefing : string option
      }

let current_bytes ~base_path =
  let ledger_path = path ~base_path in
  match Unix.lstat ledger_path with
    | { Unix.st_kind = Unix.S_REG; _ } -> io (fun () -> Ok (Fs_compat.load_file ledger_path))
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error (ledger_path ^ ": not a regular file")

let read_current ~base_path =
  let* text = current_bytes ~base_path in
  decode_file ~base_path text

let read_curator_for_reader ~reads_keeper ~base_path =
  io (fun () ->
    let* ledger = read_current ~base_path in
    Ok (for_reader ~reads_keeper ledger))

type curator_receipt = { digest : string; owners : (string * bool) list }

let refresh_curator_for_reader ~previous ~reads_keeper ~base_path =
  io (fun () ->
    let* text = current_bytes ~base_path in
    let digest = Agent_core_sha256.hex text in
    let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
    let matches before =
      String.equal digest before.digest
      && List.for_all (fun (owner, allowed) -> Bool.equal allowed (reads_keeper owner)) before.owners
    in
    if Option.exists matches previous then Ok None
    else (
      let* ledger = decode_file ~base_path text in
      let owners = ref [] in
      let record owner =
        let allowed = reads_keeper owner in
        owners := (owner, allowed) :: !owners;
        allowed
      in
      let visible = for_reader ~reads_keeper:record ledger in
      Ok (Some ({ digest; owners = !owners }, visible))))

let observe_world_memory ~reads_keeper ~base_path =
  match io (fun () -> require_base ~base_path) with
  | Error detail -> Unavailable detail
  | Ok () ->
    (* A committed digest covers the entire workspace and can precede the
       latest write. The read tool renders the reader's snapshot on demand. *)
    (match World_memory_snapshot.read ~base_path () with
     | Ok snapshot ->
       let visible =
         World_memory_snapshot.visible ~reads_keeper ~facts:snapshot.facts ~entries:snapshot.entries
       in
       let facts = visible.visible_facts in
       let claim_count = List.length facts in
       let conflict_count =
         List.length (World_memory_view.contradictions ~facts snapshot.edges)
       in
       let ledger_sha256, briefing =
         match World_memory_digest.of_visible visible with
         | Some d -> d.digest_sha256, Some d.rendered
         | None -> Agent_core_sha256.hex "world_memory_empty", None
       in
       Available
         { ledger_sha256
         ; claim_count
         ; conflict_count
         ; source = World_database
         ; briefing
         }
     | Error err -> Unavailable (World_memory_db.error_to_string err))
;;

let observe_curator_with ~project ~base_path =
  try
    match read_current ~base_path with
     | Error detail -> Unavailable detail
     | Ok ledger ->
       let ledger = project ledger in
       let ledger_sha256 = sha256 ledger in
       Available { ledger_sha256; claim_count = List.length (claims ledger);
                   conflict_count = List.length (conflicts ledger);
                   source = Curator_ledger;
                   briefing = None }
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) ->
    (match io (fun () -> require_base ~base_path) with
     | Ok () -> Missing
     | Error detail -> Unavailable detail)
  | Unix.Unix_error (error, fn, arg) ->
    Unavailable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))

let observe_curator ~base_path = observe_curator_with ~project:Fun.id ~base_path

let read_source ~base_path =
  match World_memory_db.presence ~base_path with
  | Present -> Ok World_database
  | Absent -> Ok Curator_ledger
  | Unreadable detail -> Error (World_memory_db.error_to_string (Db_unavailable detail))

let observe ~reads_keeper ~base_path =
  match read_source ~base_path with
  | Ok World_database -> observe_world_memory ~reads_keeper ~base_path
  | Ok Curator_ledger -> observe_curator_with ~project:(for_reader ~reads_keeper) ~base_path
  | Error detail -> Unavailable detail

(* Reconciliation *)

module Inventory = Workspace_memory_inventory
let claim_sha256 = Agent_core_sha256.hex

let facts_of_observation observation facts =
  match observation with
  | Inventory.Unavailable _ | Inventory.Missing -> []
  | Inventory.Available snapshot -> facts snapshot

(* Each fact carries its store's [first_seen] so new facts can be taken oldest
   first. The ordinary store keeps it while the claim stays. The source store
   keeps it only while the source file's sha256 also stays, so a pending
   source-bound fact whose file changes is first seen again at that change,
   under the same ledger identity. *)
let observe_keeper (keeper : Inventory.keeper) =
  let keeper_id = keeper.keeper_id in
  facts_of_observation keeper.ordinary (fun (snapshot : Keeper_memory_os_current.t) ->
    List.map (fun (fact : Keeper_memory_os_types.fact) ->
      { fact = Ordinary { keeper_id; claim_sha256 = claim_sha256 fact.claim }
      ; claim = fact.claim }, fact.first_seen) snapshot.facts)
  @ facts_of_observation keeper.source_bound (fun (snapshot : Keeper_memory_source_current.t) ->
    List.map (fun (fact : Keeper_memory_source_current.fact) ->
      { fact = Source_bound
          { keeper_id; path = fact.source.path; claim_sha256 = claim_sha256 fact.claim }
      ; claim = fact.claim }, fact.first_seen) snapshot.facts)

(* What each Keeper's departures keep in the ledger (RFC
   shared-ledger-keeps-support-through-molt-and-revise §3.1, §3.2).

   - A molted fact keeps the support it gave: molt makes room and does not
     judge the fact wrong.
   - A fact merged or revised into a current fact the ledger has not
     classified yet keeps its disposition while that fact waits, and the
     claims it supported become that fact's previous claims. Once the curator
     classifies the current fact, the earlier fact goes: its support moved if
     the curator joined a previous claim, and ended otherwise.
   - A Keeper whose departures could not be read loses no ordinary support,
     as an unreadable snapshot does. *)
let observe_departures t keepers =
  List.fold_left
    (fun (kept, previous, carried) (keeper : Inventory.keeper) ->
       let keeper_id = keeper.keeper_id in
       let ref_of (fact : Keeper_memory_os_types.fact) =
         Ordinary { keeper_id; claim_sha256 = claim_sha256 fact.claim }
       in
       (* An ordinary memory id names a claim, not a Keeper: another Keeper
          holding the same text has the same id. A fact is absorbed into a
          fact of its own Keeper, so [into] is looked up in that Keeper's
          snapshot only. *)
       let own_current =
         match keeper.ordinary with
         | Inventory.Available (snapshot : Keeper_memory_os_current.t) ->
           List.fold_left
             (fun map (fact : Keeper_memory_os_types.fact) ->
                String_map.add (Keeper_memory_os_types.memory_id fact) (ref_of fact) map)
             String_map.empty
             snapshot.facts
         | Inventory.Missing | Inventory.Unavailable _ -> String_map.empty
       in
       match keeper.departures with
       | Inventory.Unavailable _ | Inventory.Missing -> kept, previous, carried
       | Inventory.Available departures ->
         let kept =
           List.fold_left (fun kept fact -> Fact_map.add (ref_of fact) () kept) kept departures.molted
         in
         let kept, previous, carried =
           List.fold_left
             (fun (kept, previous, carried) (absorbed : Inventory.absorbed) ->
                let earlier = ref_of absorbed.earlier in
                let earlier_claim =
                  match Fact_map.find_opt earlier t.dispositions with
                  | Some (Claim_member claim_id) -> Some claim_id
                  | Some (Conflict_member _ | Excluded _) | None -> None
                in
                match String_map.find_opt absorbed.into own_current with
                | Some into when not (Fact_map.mem into t.dispositions) ->
                  let previous =
                    match earlier_claim with
                    | Some claim_id ->
                      let origin = Keeper_memory_os_types.memory_id absorbed.earlier in
                      let add sources = Some (origin :: Option.value sources ~default:[]) in
                      let claims = Option.value ~default:String_map.empty (Fact_map.find_opt into previous) in
                      Fact_map.add into (String_map.update claim_id add claims) previous
                    | None -> previous
                  in
                  Fact_map.add earlier () kept, previous, carried
                | Some into ->
                  (* The curator classified the fact: the earlier fact goes. Its
                     support moved when the fact joined the same claim. *)
                  let carried =
                    match earlier_claim, Fact_map.find_opt into t.dispositions with
                    | Some claim_id, Some (Claim_member joined) when String.equal claim_id joined ->
                      Fact_map.add earlier claim_id carried
                    | (Some _ | None), (Some (Claim_member _ | Conflict_member _ | Excluded _) | None) ->
                      carried
                  in
                  kept, previous, carried
                | None -> kept, previous, carried)
             (kept, previous, carried)
             departures.absorbed
         in
         kept, previous, carried)
    (Fact_map.empty, Fact_map.empty, Fact_map.empty)
    keepers

let reconcile_detailed t keepers =
  let support = Inventory.support keepers in
  let kept, previous, carried = observe_departures t keepers in
  let previous_claims =
    Fact_map.map (fun by_id ->
      String_map.bindings by_id |> List.map (fun (previous_id, origins) -> { previous_id; origins }))
      previous
  in
  (* A store may list one claim twice. Its identity is one fact. *)
  let current, observed_order =
    List.fold_left
      (fun (current, order) keeper ->
         List.fold_left
           (fun (current, order) ((pending : pending_fact), first_seen) ->
              if Fact_map.mem pending.fact current then current, order
              else Fact_map.add pending.fact () current, (pending, first_seen) :: order)
           (current, order) (observe_keeper keeper))
      (Fact_map.empty, []) keepers
  in
  let observed = List.rev observed_order in
  let current_facts = List.map fst observed in
  let vanished =
    Fact_map.fold
      (fun fact _ vanished ->
         let keeper_id, source =
           match fact with
           | Source_bound { keeper_id; _ } -> keeper_id, Inventory.File_claim
           | Ordinary { keeper_id; claim_sha256 } -> keeper_id, Inventory.Ordinary_claim claim_sha256
         in
         if Inventory.may_retire support ~keeper_id ~source
              ~current:(Fact_map.mem fact current) ~kept:(Fact_map.mem fact kept)
         then fact :: vanished
         else vanished)
      t.dispositions
      []
    |> List.rev
  in
  let prior_provenance = claim_provenance_table t in
  let ledger, dissolved_conflicts = remove_with_details vanished t in
  let next_provenance = claim_provenance_table ledger in
  let retracted_claims =
    String_map.bindings prior_provenance
    |> List.filter_map (fun (claim_id, _) ->
         if String_map.mem claim_id next_provenance then None else Some claim_id)
  in
  (* Only a removal in this observation can move or reduce support.
     Losing one of a Keeper's facts does not imply losing that Keeper. *)
  let lost, moved =
    List.fold_left
      (fun (lost, moved) fact ->
         match Fact_map.find_opt fact t.dispositions with
         | Some (Claim_member claim_id) ->
           let keeper_id = fact_keeper_id fact in
           if Fact_map.mem fact carried then lost, { claim_id; keeper_id } :: moved
           else
             let add prior =
               Some (String_set.add keeper_id (Option.value ~default:String_set.empty prior))
             in
             String_map.update claim_id add lost, moved
         | Some (Conflict_member _ | Excluded _) | None -> lost, moved)
      (String_map.empty, []) vanished
  in
  let shrank_claims =
    String_map.bindings lost
    |> List.filter_map (fun (claim_id, affected) ->
      match String_map.find_opt claim_id next_provenance, String_map.find_opt claim_id prior_provenance with
      | Some provenance, Some prior ->
        let remaining = String_set.of_list provenance.supporting_keepers in
        let reduced, vanished = String_set.partition (fun id -> String_set.mem id remaining) affected in
        Some
          { provenance
          ; prior_stage = prior.stage
          ; prior_support_count = prior.support_count
          ; vanished_keepers = String_set.elements vanished
          ; reduced_keepers = String_set.elements reduced
          }
      | None, _ | Some _, None -> None)
  in
  let new_facts =
    observed
    |> List.filter (fun ((pending : pending_fact), _) -> not (Fact_map.mem pending.fact ledger.dispositions))
    |> List.stable_sort (fun ((a : pending_fact), seen_a) ((b : pending_fact), seen_b) ->
         match Float.compare seen_a seen_b with
         | 0 -> compare_fact_ref a.fact b.fact
         | order -> order)
    |> List.map fst
  in
  { observed_ledger = t
  ; reconciliation = { ledger; current_facts; new_facts; vanished; previous_claims }
  ; retracted_claims
  ; shrank_claims
  ; dissolved_conflicts
  ; carried = List.rev moved
  }

let reconcile t keepers = (reconcile_detailed t keepers).reconciliation

(* Preparation of the activity log can yield. The entries then belong to
   exactly this transition, not to a fresh fold over a later ledger. Compare
   bindings, not tree shapes: the observed value can predate a round trip. *)
let commit_reconciliation ~base_path detailed =
  let { claims; conflicts; dispositions } = detailed.observed_ledger in
  let+ ledger =
    update ~base_path (fun latest ->
      if String_map.equal String.equal claims latest.claims
         && String_map.equal String.equal conflicts latest.conflicts
         && Fact_map.equal ( = ) dispositions latest.dispositions
      then Ok detailed.reconciliation.ledger
      else Error "workspace ledger changed during reconciliation")
  in
  { detailed.reconciliation with ledger }

type ordinary_absence_counts = {
  facts : int;
  absent : int;
  available_stores : int;
  missing_stores : int;
}
type ordinary_absence =
  | Complete of ordinary_absence_counts
  | Partial of { counts : ordinary_absence_counts; unavailable_stores : int }

let ordinary_absence ledger keepers =
  let available_stores, missing_stores, unavailable_stores =
    List.fold_left (fun (available, missing, unavailable) (keeper : Inventory.keeper) ->
      match keeper.ordinary with
      | Inventory.Available _ -> available + 1, missing, unavailable
      | Inventory.Missing -> available, missing + 1, unavailable
      | Inventory.Unavailable _ -> available, missing, unavailable + 1)
      (0, 0, 0) keepers in
  let facts, absent = List.fold_left (fun (facts, absent) (row : pending_fact) ->
    match row.fact with
    | Ordinary _ -> facts + 1, absent + (if Fact_map.mem row.fact ledger.dispositions then 0 else 1)
    | Source_bound _ -> facts, absent) (0, 0) (reconcile ledger keepers).current_facts in
  let counts = { facts; absent; available_stores; missing_stores } in
  if unavailable_stores = 0 then Complete counts else Partial { counts; unavailable_stores }

type decision =
  | Join_claim of string
  | Create_claim of string
  | Join_new_claim of fact_ref
  | Join_conflict of string
  | Create_conflict of string
  | Join_new_conflict of fact_ref
  | Exclude of string

type assignment = { fact : fact_ref; decision : decision }

type apply_error =
  | Duplicate_selected_fact
  | Duplicate_assignment
  | Unselected_fact
  | Missing_assignment
  | Already_disposed
  | Unknown_claim of string
  | Unknown_conflict of string
  | Blank_value
  | Invalid_group_reference
  | Unpaired_conflict
  | Invalid_result of string

let apply_error_to_string = function
  | Duplicate_selected_fact -> "workspace curator selected one fact more than once"
  | Duplicate_assignment -> "workspace curator assigned one fact more than once"
  | Unselected_fact -> "workspace curator assigned a fact outside the selected batch"
  | Missing_assignment -> "workspace curator did not assign every selected fact"
  | Already_disposed -> "workspace curator tried to replace an existing disposition"
  | Unknown_claim id -> "workspace curator named an unknown claim: " ^ id
  | Unknown_conflict id -> "workspace curator named an unknown conflict: " ^ id
  | Blank_value -> "workspace curator decision has a blank value"
  | Invalid_group_reference -> "a new member must name a selected creator of the same kind"
  | Unpaired_conflict -> "a new conflict needs at least two selected facts"
  | Invalid_result detail -> "workspace curator ledger result: " ^ detail

type plan =
  { ordered : assignment list
  ; members : fact_ref list Fact_map.t
  }

let assignments plan = plan.ordered

type group_kind = Claim_group | Conflict_group

let creates = function
  | Create_claim _ -> Some Claim_group
  | Create_conflict _ -> Some Conflict_group
  | Join_new_claim _ | Join_new_conflict _ | Join_claim _ | Join_conflict _ | Exclude _ -> None

(* A batch may list a member before its creator. Index all decisions first
   and accept only direct references. This also excludes cycles and self joins. *)
let prepare ~selected rows =
  let selected_set = List.fold_left (fun set (p : pending_fact) -> Fact_map.add p.fact () set)
      Fact_map.empty selected in
  let rec index seen = function
    | [] -> Ok seen
    | { fact; decision } :: rest ->
      if not (Fact_map.mem fact selected_set) then Error Unselected_fact
      else if Fact_map.mem fact seen then Error Duplicate_assignment
      else index (Fact_map.add fact decision seen) rest
  in
  if Fact_map.cardinal selected_set <> List.length selected then Error Duplicate_selected_fact
  else if List.length rows <> List.length selected then Error Missing_assignment
  else
    let* decisions = index Fact_map.empty rows in
    let add fact decision acc =
      let* members = acc in
      let attach expected creator =
        if Option.bind (Fact_map.find_opt creator decisions) creates <> Some expected
        then Error Invalid_group_reference
        else
          Ok (Fact_map.update creator
                (fun others -> Some (fact :: Option.value ~default:[] others)) members)
      in
      match decision with
      | Join_new_claim creator -> attach Claim_group creator
      | Join_new_conflict creator -> attach Conflict_group creator
      | Create_claim text | Create_conflict text | Exclude text ->
        if String.trim text = "" then Error Blank_value else Ok members
      | Join_claim _ | Join_conflict _ -> Ok members
    in
    let* members = Fact_map.fold add decisions (Ok Fact_map.empty) in
    let unpaired { fact; decision } =
      creates decision = Some Conflict_group && not (Fact_map.mem fact members) in
    if List.exists unpaired rows then Error Unpaired_conflict
    else
      let early, later = List.partition (fun a -> match a.decision with
        | Join_new_claim _ | Join_new_conflict _ -> false
        | Create_claim _ | Create_conflict _ | Join_claim _ | Join_conflict _ | Exclude _ -> true) rows in
      Ok { ordered = early @ later; members }

(* An earlier group can survive on later supporters even after all its
   founding sources departed. If those sources return, a create decision
   must still allocate a fresh id, never silently join the surviving group. *)
let group_id plan creator ~kind occupied =
  let others = Option.value (Fact_map.find_opt creator plan.members) ~default:[] in
  let sources = List.sort compare_fact_ref (creator :: others) |> List.map fact_ref_to_json in
  let rec allocate generation =
    let identity = `List [ `String "founders"; `String kind; `List sources; `Int generation ] in
    let id = kind ^ "-" ^ Agent_core_sha256.hex (Yojson.Safe.to_string identity) in
    if String_map.mem id occupied then allocate (generation + 1) else id
  in
  allocate 0

let apply_plan t plan =
  let rec add current = function
    | [] ->
      check_references current
      |> Result.map_error (fun detail -> Invalid_result detail)
      |> Result.map (fun () -> current)
    | { fact; decision } :: rest ->
      if Fact_map.mem fact current.dispositions then Error Already_disposed
      else
        let* next, disposition =
          match decision with
          | Join_claim id ->
            if String_map.mem id t.claims then Ok (current, Claim_member id)
            else Error (Unknown_claim id)
          | Join_conflict id ->
            if String_map.mem id t.conflicts then Ok (current, Conflict_member id)
            else Error (Unknown_conflict id)
          | Exclude reason -> Ok (current, Excluded reason)
          | Create_claim claim ->
            let id = group_id plan fact ~kind:"claim" current.claims in
            Ok ({ current with claims = String_map.add id claim current.claims }, Claim_member id)
          | Create_conflict description ->
            let id = group_id plan fact ~kind:"conflict" current.conflicts in
            Ok ({ current with conflicts = String_map.add id description current.conflicts }, Conflict_member id)
          | Join_new_claim creator | Join_new_conflict creator ->
            (match Fact_map.find_opt creator current.dispositions with
             | Some ((Claim_member _ | Conflict_member _) as member) -> Ok (current, member)
             | Some (Excluded _) | None -> Error Invalid_group_reference)
        in
        add { next with dispositions = Fact_map.add fact disposition next.dispositions } rest
  in
  add t plan.ordered

let apply t ~selected rows =
  let* plan = prepare ~selected rows in
  apply_plan t plan

type applied_assignment =
  | Claim_created of fact_ref * claim_provenance
  | Claim_joined of fact_ref * claim_provenance
  | Conflict_created of { fact : fact_ref; conflict_id : string; description : string }
  | Conflict_joined of { fact : fact_ref; conflict_id : string }
  | Fact_excluded of { fact : fact_ref; reason : string }

type applied_batch = { changes : applied_assignment list; join_support_gains : int }

(* [apply_plan] only adds dispositions. Read prior support once, restricted
   to the actual destinations, then add the plan's sources. Comparing sets
   avoids attributing the gain to an arbitrary one of several new sources. *)
let batch_support current ledger plan =
  let members = List.filter_map (fun ({ fact; _ } : assignment) ->
    match disposition ledger fact with
    | Some (Claim_member id) -> Some (id, fact)
    | Some (Conflict_member _ | Excluded _) | None -> None) plan.ordered in
  match members with
  | [] -> String_map.empty, 0
  | _ :: _ ->
    let touched = List.fold_left (fun ids (id, _) -> String_set.add id ids) String_set.empty members in
    let before = collect_support current ~wanted:(fun id -> String_set.mem id touched) in
    let after = List.fold_left (fun groups (id, fact) -> include_member groups id fact) before members in
    let gains = String_map.fold (fun id group total ->
      let previous = (support_for before id).keepers in
      let added = String_set.cardinal (String_set.diff group.keepers previous) in
      (* The creator of a new group supplies its first supporter. *)
      total + if String_map.mem id current.claims then added else added - 1) after 0 in
    let resolved = String_map.filter_map (fun id group ->
      Option.map (fun text -> provenance id text group) (claim_text ledger id)) after in
    resolved, gains
;;

(* Resolve the whole group before reporting anyone's corroboration stage.
   A join can change the stage of its creator in this same plan. *)
let apply_plan_locked ~base_path plan =
  update_with_result ~base_path (fun current ->
    let* ledger = apply_plan current plan |> Result.map_error apply_error_to_string in
    let provenance, join_support_gains = batch_support current ledger plan in
    let recorded ({ fact; decision } : assignment) =
      let membership = disposition ledger fact in
      let missing = Error "assignment lacks a matching ledger destination" in
      let claim () =
        match membership with
        | Some (Claim_member id) ->
          String_map.find_opt id provenance
          |> Option.to_result ~none:"assigned claim lacks provenance"
        | Some (Conflict_member _ | Excluded _) | None -> missing
      in
      let conflict () =
        match membership with
        | Some (Conflict_member id) ->
          let+ description =
            conflict_description ledger id
            |> Option.to_result ~none:"assigned conflict lacks a description"
          in
          id, description
        | Some (Claim_member _ | Excluded _) | None -> missing
      in
      match decision with
      | Create_claim _ -> let+ entry = claim () in Claim_created (fact, entry)
      | Join_claim _ | Join_new_claim _ -> let+ entry = claim () in Claim_joined (fact, entry)
      | Create_conflict _ ->
        let+ conflict_id, description = conflict () in
        Conflict_created { fact; conflict_id; description }
      | Join_conflict _ | Join_new_conflict _ ->
        let+ conflict_id, _ = conflict () in
        Conflict_joined { fact; conflict_id }
      | Exclude _ ->
        (match membership with
         | Some (Excluded reason) -> Ok (Fact_excluded { fact; reason })
         | Some (Claim_member _ | Conflict_member _) | None -> missing)
    in
    let+ changes = Masc_result_list.map recorded plan.ordered in
    ledger, { changes; join_support_gains })
