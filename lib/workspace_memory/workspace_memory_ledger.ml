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
  }

type reconciliation =
  { ledger : t
  ; current_facts : pending_fact list
  ; new_facts : pending_fact list
  ; vanished : fact_ref list
  ; previous_claims : string list Fact_map.t
  }

type detailed_reconciliation =
  { reconciliation : reconciliation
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

let fact_keeper_id = function
  | Ordinary { keeper_id; _ } | Source_bound { keeper_id; _ } -> keeper_id

let fact_is_source_bound = function
  | Ordinary _ -> false
  | Source_bound _ -> true

let stage_of ~supporting_keepers ~has_source_bound =
  match supporting_keepers with
  | [] | [ _ ] -> Observed
  | _ :: _ :: _ -> if has_source_bound then Crystallized else Consolidated

let claim_provenance_table t =
  let grouped =
    Fact_map.fold
      (fun fact disposition acc ->
         match disposition with
         | Claim_member id ->
           let keeper = fact_keeper_id fact in
           let sb = fact_is_source_bound fact in
           let prev_keepers, prev_count, prev_sb =
             match String_map.find_opt id acc with
             | Some entry -> entry
             | None -> String_set.empty, 0, false
           in
           String_map.add
             id
             (String_set.add keeper prev_keepers, prev_count + 1, prev_sb || sb)
             acc
         | Conflict_member _ | Excluded _ -> acc)
      t.dispositions
      String_map.empty
  in
  String_map.mapi
    (fun claim_id claim ->
       let keepers_set, support_count, has_source_bound =
         match String_map.find_opt claim_id grouped with
         | Some entry -> entry
         | None -> String_set.empty, 0, false
       in
       let supporting_keepers = String_set.elements keepers_set in
       let stage = stage_of ~supporting_keepers ~has_source_bound in
       { claim_id; claim; stage; supporting_keepers; support_count; has_source_bound })
    t.claims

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

let sha256 t = Agent_core_sha256.(digest_string (Yojson.Safe.to_string (to_json t)) |> to_hex)

let rec traverse f = function
  | [] -> Ok []
  | x :: xs ->
    let* y = f x in
    let* ys = traverse f xs in
    Ok (y :: ys)

(* Duplicate keys survive parsing as repeated pairs, so comparing the sorted
   key list with the expected one refuses them along with unknown and missing
   fields. After this check [List.assoc] finds every expected field. *)
let exact_fields ~what names = function
  | `Assoc fields
    when List.equal String.equal
           (List.sort String.compare (List.map fst fields))
           (List.sort String.compare names) -> Ok fields
  | `Assoc _ -> Error (what ^ " has unknown, missing or repeated fields")
  | _ -> Error (what ^ " must be an object")

let nonblank ~what = function
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error (what ^ " must be a nonblank string")

let is_lower_hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let sha256_hex ~what = function
  | `String value when String.length value = 64 && String.for_all is_lower_hex value -> Ok value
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
    let* fields = exact_fields ~what:"claim disposition" ["kind"; "claim_id"] json in
    let* claim_id = nonblank ~what:"claim_id" (List.assoc "claim_id" fields) in
    Ok (Claim_member claim_id)
  | Some (`String "conflict") ->
    let* fields = exact_fields ~what:"conflict disposition" ["kind"; "conflict_id"] json in
    let* conflict_id = nonblank ~what:"conflict_id" (List.assoc "conflict_id" fields) in
    Ok (Conflict_member conflict_id)
  | Some (`String "excluded") ->
    let* fields = exact_fields ~what:"excluded disposition" ["kind"; "reason"] json in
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
        exact_fields ~what:"ordinary fact" (["keeper_id"; "store"; "claim_sha256"] @ extra) json
      in
      Ok (fields, fun ~keeper_id ~claim_sha256 -> Ok (Ordinary { keeper_id; claim_sha256 }))
    | Some (`String name) when String.equal name source_bound_store_name ->
      let* fields =
        exact_fields ~what:"source-bound fact"
          (["keeper_id"; "store"; "path"; "claim_sha256"] @ extra) json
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
  let* fields = exact_fields ~what [id_field; text_field] json in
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
  let* fields = exact_fields ~what:"ledger" ["schema"; "claims"; "conflicts"; "facts"] json in
  let* () =
    match List.assoc "schema" fields with
    | `String value when String.equal value schema -> Ok ()
    | _ -> Error ("ledger schema must be " ^ schema)
  in
  let* claims = array ~what:"claims" (List.assoc "claims" fields) in
  let* claims =
    traverse (decode_entry ~what:"claim" ~id_field:"claim_id" ~text_field:"claim") claims
  in
  let* claims = unique_entries ~what:"claim_id" claims in
  let* conflicts = array ~what:"conflicts" (List.assoc "conflicts" fields) in
  let* conflicts =
    traverse (decode_entry ~what:"conflict" ~id_field:"conflict_id" ~text_field:"description")
      conflicts
  in
  let* conflicts = unique_entries ~what:"conflict_id" conflicts in
  let* facts = array ~what:"facts" (List.assoc "facts" fields) in
  let* facts = traverse decode_fact facts in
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

let dirname = "workspace-memory"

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

let load_unlocked ~base_path =
  let path = path ~base_path in
  match Fs_compat.load_file_opt path with
  | None -> Ok empty
  | Some text ->
    let* json =
      try Ok (Yojson.Safe.from_string text) with
      | Yojson.Json_error detail -> Error (path ^ ": " ^ detail)
    in
    of_json json |> Result.map_error (fun detail -> path ^ ": " ^ detail)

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

let update ~base_path f =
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
           let* next = f current in
           let ledger_path = path ~base_path in
           if Sys.file_exists ledger_path && String.equal (sha256 current) (sha256 next) then
             Ok next
           else begin
             attempted_write := true;
             let* () = save_unlocked ~base_path next in
             Ok next
           end)))

let briefing_sources ledger =
  let source kind (id, text) : Workspace_memory_briefing.source =
    let namespace = match kind with Workspace_memory_briefing.Claim -> "claim:"
      | Workspace_memory_briefing.Conflict -> "conflict:" in
    { id = namespace ^ id; kind; text } in
  List.map (source Workspace_memory_briefing.Claim) (claims ledger)
  @ List.map (source Workspace_memory_briefing.Conflict) (conflicts ledger)

type observation =
  | Missing
  | Unavailable of string
  | Available of
      { ledger_sha256 : string
      ; claim_count : int
      ; conflict_count : int
      ; classified_count : int
      ; excluded_count : int
      ; briefing : (Workspace_memory_briefing.observation, string) result
      ; building : (Workspace_memory_briefing.pass option, string) result
      }

let read_current ~base_path =
  let ledger_path = path ~base_path in
  match Unix.lstat ledger_path with
    | { Unix.st_kind = Unix.S_REG; _ } ->
      io (fun () ->
        let text = Fs_compat.load_file ledger_path in
        let* json = try Ok (Yojson.Safe.from_string text)
          with Yojson.Json_error detail -> Error (ledger_path ^ ": " ^ detail) in
        of_json json |> Result.map_error (fun detail -> ledger_path ^ ": " ^ detail))
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error (ledger_path ^ ": not a regular file")

let check_readable ~base_path =
  try Result.map (fun _ -> ()) (read_current ~base_path) with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> io (fun () -> require_base ~base_path)
  | Unix.Unix_error (error, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))

let observe_world_memory ~base_path =
  match io (fun () -> require_base ~base_path) with
  | Error detail -> Unavailable detail
  | Ok () ->
    (* Single lock-free BEGIN DEFERRED read transaction guarantees
       [ledger_sha256], [claim_count], [source_ids], and [briefing.text]
       always originate from the exact same MVCC snapshot. *)
    (match World_memory_store.read_snapshot ~include_inactive:false ~base_path () with
     | Ok { facts; digest = digest_opt; _ } ->
       let facts =
         List.filter
           (fun (fact : World_memory_types.world_fact) ->
              not (World_memory_types.is_private_scope fact.scope))
           facts
       in
       let claim_count = List.length facts in
       let ledger_sha256, briefing =
         match digest_opt with
         | Some d ->
           ( d.digest_sha256
           , Ok
               (Workspace_memory_briefing.Current
                  { source_ids = List.map (fun (f : World_memory_types.world_fact) -> f.fact_id) facts
                  ; text = d.rendered
                  }) )
         | None ->
           ( Agent_core_sha256.(digest_string "world_memory_empty" |> to_hex)
           , Ok Workspace_memory_briefing.Missing )
       in
       Available
         { ledger_sha256
         ; claim_count
         ; conflict_count = 0
         ; classified_count = claim_count
         ; excluded_count = 0
         ; briefing
         ; building = Ok None
         }
     | Error err -> Unavailable (World_memory_store.error_to_string err))
;;

let observe_curator_with_template ~resolve_template ~base_path =
  try
    match read_current ~base_path with
     | Error detail -> Unavailable detail
     | Ok ledger ->
       let ledger_sha256 = sha256 ledger in
       let contract = Workspace_memory_briefing.contract ~template:(resolve_template ()) in
       let briefing_loaded = Workspace_memory_briefing.load ~directory:(directory ~base_path) in
       let briefing = briefing_loaded
         |> Result.map (Workspace_memory_briefing.observe ~sources:(briefing_sources ledger) ~contract) in
       let building = briefing_loaded
         |> Result.map Workspace_memory_briefing.pass in
       let excluded_count =
         Fact_map.fold
           (fun _ disposition count ->
             match disposition with
             | Excluded _ -> count + 1
             | Claim_member _ | Conflict_member _ -> count)
           ledger.dispositions 0
       in
       Available { ledger_sha256; claim_count = List.length (claims ledger);
                   conflict_count = List.length (conflicts ledger);
                   classified_count = List.length (dispositions ledger);
                   excluded_count;
                   briefing;
                   building }
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) ->
    (match io (fun () -> require_base ~base_path) with
     | Ok () -> Missing
     | Error detail -> Unavailable detail)
  | Unix.Unix_error (error, fn, arg) ->
    Unavailable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))

let resolve_briefing_template () =
  (Prompt_registry.resolve_prompt Prompt_names.workspace_memory_briefing).effective

let observe_curator ~base_path =
  observe_curator_with_template ~resolve_template:resolve_briefing_template ~base_path

let observe_with_briefing_template ~briefing_template ~base_path =
  if World_memory_store.exists ~base_path then observe_world_memory ~base_path
  else observe_curator_with_template ~resolve_template:(fun () -> briefing_template) ~base_path

let observe ~base_path =
  if World_memory_store.exists ~base_path then observe_world_memory ~base_path
  else observe_curator ~base_path

(* Reconciliation *)

let claim_sha256 claim = Agent_core_sha256.(digest_string claim |> to_hex)

type store_key =
  | Ordinary_store of string
  | Source_bound_store of string

let store_key = function
  | Ordinary { keeper_id; _ } -> Ordinary_store keeper_id
  | Source_bound { keeper_id; _ } -> Source_bound_store keeper_id

let same_store a b =
  match a, b with
  | Ordinary_store a, Ordinary_store b | Source_bound_store a, Source_bound_store b ->
    String.equal a b
  | Ordinary_store _, Source_bound_store _ | Source_bound_store _, Ordinary_store _ -> false

(* [None] is a store this run could not read. [Missing] is a read store that
   holds nothing. *)
let facts_of_observation observation facts =
  match observation with
  | Workspace_memory_context.Unavailable _ -> None
  | Workspace_memory_context.Missing -> Some []
  | Workspace_memory_context.Available snapshot -> Some (facts snapshot)

(* Each fact carries its store's [first_seen] so new facts can be taken oldest
   first. The ordinary store keeps it while the claim stays. The source store
   keeps it only while the source file's sha256 also stays, so a pending
   source-bound fact whose file changes is first seen again at that change,
   under the same ledger identity. *)
let observe_keeper (keeper : Workspace_memory_context.keeper) =
  let keeper_id = keeper.keeper_id in
  [ ( Ordinary_store keeper_id
    , facts_of_observation keeper.ordinary (fun (snapshot : Keeper_memory_os_current.t) ->
        List.map (fun (fact : Keeper_memory_os_types.fact) ->
          { fact = Ordinary { keeper_id; claim_sha256 = claim_sha256 fact.claim }
          ; claim = fact.claim }, fact.first_seen)
          snapshot.facts) )
  ; ( Source_bound_store keeper_id
    , facts_of_observation keeper.source_bound (fun (snapshot : Keeper_memory_source_current.t) ->
        List.map (fun (fact : Keeper_memory_source_current.fact) ->
          { fact = Source_bound
                { keeper_id; path = fact.source.path; claim_sha256 = claim_sha256 fact.claim }
          ; claim = fact.claim }, fact.first_seen)
          snapshot.facts) ) ]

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
    (fun (kept, previous, carried, unknown) (keeper : Workspace_memory_context.keeper) ->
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
         | Workspace_memory_context.Available (snapshot : Keeper_memory_os_current.t) ->
           List.fold_left
             (fun map (fact : Keeper_memory_os_types.fact) ->
                String_map.add (Keeper_memory_os_types.memory_id fact) (ref_of fact) map)
             String_map.empty
             snapshot.facts
         | Workspace_memory_context.Missing | Workspace_memory_context.Unavailable _ -> String_map.empty
       in
       match keeper.departures with
       | Workspace_memory_context.Unavailable _ ->
         kept, previous, carried, Ordinary_store keeper_id :: unknown
       | Workspace_memory_context.Missing -> kept, previous, carried, unknown
       | Workspace_memory_context.Available departures ->
         let kept =
           List.fold_left (fun kept fact -> Fact_map.add (ref_of fact) () kept) kept departures.molted
         in
         let kept, previous, carried =
           List.fold_left
             (fun (kept, previous, carried) (absorbed : Workspace_memory_context.absorbed) ->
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
                      let claims = Option.value ~default:[] (Fact_map.find_opt into previous) in
                      if List.mem claim_id claims then previous
                      else Fact_map.add into (List.sort String.compare (claim_id :: claims)) previous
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
         kept, previous, carried, unknown)
    (Fact_map.empty, Fact_map.empty, Fact_map.empty, [])
    keepers

let reconcile_detailed t keepers =
  let stores = List.concat_map observe_keeper keepers in
  let kept, previous_claims, carried, departures_unknown = observe_departures t keepers in
  let unreadable =
    List.filter_map (fun (key, facts) -> match facts with None -> Some key | Some _ -> None) stores
    @ departures_unknown
  in
  (* A store may list one claim twice; its identity is one fact. *)
  let current, observed_order =
    List.fold_left
      (fun (current, order) (_, facts) ->
         List.fold_left
           (fun (current, order) ((pending : pending_fact), first_seen) ->
              if Fact_map.mem pending.fact current then current, order
              else Fact_map.add pending.fact () current, (pending, first_seen) :: order)
           (current, order)
           (Option.to_list facts |> List.concat))
      (Fact_map.empty, [])
      stores
  in
  let observed = List.rev observed_order in
  let current_facts = List.map fst observed in
  let vanished =
    Fact_map.fold
      (fun fact _ vanished ->
         if Fact_map.mem fact current
            || Fact_map.mem fact kept
            || List.exists (same_store (store_key fact)) unreadable
         then vanished
         else fact :: vanished)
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
  (* A fact whose support moved to its revision is not a loss: it is left
     out of the shrink count and its Keeper is not a vanished supporter. *)
  let carried_by_claim =
    Fact_map.fold
      (fun _ claim_id acc ->
         String_map.add claim_id (1 + Option.value ~default:0 (String_map.find_opt claim_id acc)) acc)
      carried
      String_map.empty
  in
  let vanished_keepers_by_claim =
    List.fold_left
      (fun acc fact ->
         match Fact_map.find_opt fact t.dispositions with
         | Some (Claim_member _) when Fact_map.mem fact carried -> acc
         | Some (Claim_member id) ->
           let prev = Option.value ~default:String_set.empty (String_map.find_opt id acc) in
           String_map.add id (String_set.add (fact_keeper_id fact) prev) acc
         | Some (Conflict_member _ | Excluded _) | None -> acc)
      String_map.empty
      vanished
  in
  let shrank_claims =
    String_map.bindings next_provenance
    |> List.filter_map (fun (claim_id, provenance) ->
         match String_map.find_opt claim_id prior_provenance with
         | Some prior
           when provenance.support_count
                < prior.support_count
                  - Option.value ~default:0 (String_map.find_opt claim_id carried_by_claim) ->
           let vanished_keepers =
             match String_map.find_opt claim_id vanished_keepers_by_claim with
             | Some keepers -> String_set.elements keepers
             | None -> []
           in
           Some
             { provenance
             ; prior_stage = prior.stage
             ; prior_support_count = prior.support_count
             ; vanished_keepers
             }
         | Some _ | None -> None)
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
  { reconciliation = { ledger; current_facts; new_facts; vanished; previous_claims }
  ; retracted_claims
  ; shrank_claims
  ; dissolved_conflicts
  ; carried =
      Fact_map.fold
        (fun fact claim_id acc -> { claim_id; keeper_id = fact_keeper_id fact } :: acc)
        carried
        []
      |> List.rev
  }

let reconcile t keepers = (reconcile_detailed t keepers).reconciliation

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
    List.fold_left (fun (available, missing, unavailable) (keeper : Workspace_memory_context.keeper) ->
      match keeper.ordinary with
      | Workspace_memory_context.Available _ -> available + 1, missing, unavailable
      | Workspace_memory_context.Missing -> available, missing + 1, unavailable
      | Workspace_memory_context.Unavailable _ -> available, missing, unavailable + 1)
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
  | Join_conflict of string
  | Create_conflict of string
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
  | Id_collision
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
  | Id_collision -> "workspace curator result id collides with different text"
  | Invalid_result detail -> "workspace curator ledger result: " ^ detail

let id_of_text ~kind text =
  kind ^ "-" ^ Agent_core_sha256.(digest_string text |> to_hex)

let apply t ~selected assignments =
  let selected_refs = List.map (fun (pending : pending_fact) -> pending.fact) selected in
  let selected_set = List.fold_left (fun set fact -> Fact_map.add fact () set)
    Fact_map.empty selected_refs in
  if Fact_map.cardinal selected_set <> List.length selected_refs
  then Error Duplicate_selected_fact
  else if List.length assignments <> List.length selected_refs
  then Error Missing_assignment
  else
    let rec add current seen = function
      | [] ->
        if Fact_map.cardinal seen <> Fact_map.cardinal selected_set
        then Error Missing_assignment
        else check_references current
          |> Result.map_error (fun detail -> Invalid_result detail)
          |> Result.map (fun () -> current)
      | { fact; decision } :: rest ->
        if not (Fact_map.mem fact selected_set) then Error Unselected_fact
        else if Fact_map.mem fact seen then Error Duplicate_assignment
        else if Fact_map.mem fact current.dispositions then Error Already_disposed
        else
          let open Result.Syntax in
          let* next, disposition =
            match decision with
            | Join_claim id ->
              if String_map.mem id t.claims
              then Ok (current, Claim_member id)
              else Error (Unknown_claim id)
            | Join_conflict id ->
              if String_map.mem id t.conflicts
              then Ok (current, Conflict_member id)
              else Error (Unknown_conflict id)
            | Exclude reason ->
              if String.trim reason = ""
              then Error Blank_value
              else Ok (current, Excluded reason)
            | Create_claim claim ->
              if String.trim claim = "" then Error Blank_value else
              let id = id_of_text ~kind:"claim" claim in
              (match String_map.find_opt id current.claims with
               | Some other when not (String.equal other claim) -> Error Id_collision
               | Some _ -> Ok (current, Claim_member id)
               | None ->
                 Ok ({ current with claims = String_map.add id claim current.claims },
                     Claim_member id))
            | Create_conflict description ->
              if String.trim description = "" then Error Blank_value else
              let id = id_of_text ~kind:"conflict" description in
              (match String_map.find_opt id current.conflicts with
               | Some other when not (String.equal other description) -> Error Id_collision
               | Some _ -> Ok (current, Conflict_member id)
               | None ->
                 Ok ({ current with conflicts = String_map.add id description current.conflicts },
                     Conflict_member id))
          in
          add { next with dispositions = Fact_map.add fact disposition next.dispositions }
            (Fact_map.add fact () seen) rest
    in
    add t Fact_map.empty assignments
