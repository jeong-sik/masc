(** Keeper metadata snapshot I/O.

    Included by [Keeper_types] so existing [Keeper_types.*] callers keep
    their public read API while durable metadata storage remains separate. *)


open Keeper_types_profile
open Keeper_meta_contract
open Keeper_meta_json

let settle_durable_replace path = function
  | Ok () -> Ok ()
  | Error error ->
    Error
      (Printf.sprintf
         "failed to durably write metadata %s: %s"
         path
         (Keeper_fs.durable_write_error_to_string error))
;;

let settle_durable_remove path = function
  | Ok () -> Ok ()
  | Error error ->
    Error
      (Printf.sprintf
         "failed to durably remove metadata %s: %s"
         path
         (Keeper_fs.durable_remove_error_to_string error))
;;

type parsed_meta_cache_entry =
  { content : string
  ; meta : Keeper_meta_contract.keeper_meta
  }

let parsed_meta_cache_max_entries = 1024
let parsed_meta_cache : (string, parsed_meta_cache_entry) Hashtbl.t =
  Hashtbl.create 64
let parsed_meta_mu = Stdlib.Mutex.create ()
let parsed_meta_stat_cache : Keeper_meta_contract.keeper_meta File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:parsed_meta_cache_max_entries ()

let find_cached_parsed_meta ~path ~content =
  Stdlib.Mutex.protect parsed_meta_mu (fun () ->
    match Hashtbl.find_opt parsed_meta_cache path with
    | Some entry when String.equal entry.content content -> Some entry.meta
    | Some _ | None -> None)
;;

let store_cached_parsed_meta ~path ~content meta =
  Stdlib.Mutex.protect parsed_meta_mu (fun () ->
    if Hashtbl.length parsed_meta_cache >= parsed_meta_cache_max_entries
    then Hashtbl.reset parsed_meta_cache;
    Hashtbl.replace parsed_meta_cache path { content; meta })
;;

let evict_cached_parsed_meta ~path =
  Stdlib.Mutex.protect parsed_meta_mu (fun () ->
    Hashtbl.remove parsed_meta_cache path);
  File_version_cache.Strict.forget parsed_meta_stat_cache path
;;

(** The one durable snapshot write: normal serializer plus atomic durable
    commit.  The Owner write path ([replace_snapshot]) is its only caller, and
    [Keeper_owner_reducer] has refused a meta that would not read back; every
    reader in this module decodes and never writes. *)
let snapshot_payload meta = meta |> meta_to_json |> Yojson.Safe.pretty_to_string

let persist_snapshot ?ownership_root path meta =
  evict_cached_parsed_meta ~path;
  Fun.protect
    ~finally:(fun () -> evict_cached_parsed_meta ~path)
    (fun () ->
      (* A long-lived Keeper's snapshot is tens of kilobytes, so the write
         encodes it on the pool. *)
      Keeper_fs.save_encoded_durable_atomic_from ?ownership_root path (fun () ->
        [ snapshot_payload meta ])
      |> Result.map (fun (_ : Unix.stats) -> ())
      |> settle_durable_replace path)
;;

(** Issue #28844: one corrupt meta file used to produce an identical WARN on
    every periodic scan iteration (422 in three minutes).  WARNs are now
    emitted on state transitions only — a (site, path)'s first failure, a
    change in failure reason, or recovery — tracked as the last reported
    failure detail per (site, path).  The state is process-local on purpose:
    a restarted process reporting a still-bad file once is correct, and no
    wall-clock interval is involved.

    Growth bound: one entry per (site, path) that currently fails, plus stale
    entries for keepers removed from config while failing — those linger for
    the process lifetime.  Both populations are bounded by the configured
    keeper count, so the table stays O(failing keepers). *)
module Problem_report_state = struct
  type site =
    | Meta_read
    | Keepalive_scan
    | Persistent_scan

  module Key = struct
    type t = site * string

    let equal (site_a, path_a) (site_b, path_b) =
      site_a = site_b && String.equal path_a path_b
    ;;

    let hash = Hashtbl.hash
  end

  module Table = Hashtbl.Make (Key)

  type entry = {
    site : site;
    path : string;
    detail : string;
    first_observed : float;
  }

  let reported : (string * float) Table.t = Table.create 16
  let mutex = Stdlib.Mutex.create ()

  (** [true] when (site, path, detail) is a new problem state and the caller
      should log; [false] while the same failure keeps repeating. The row
      written here is the one and only record of the failure — the dashboard
      reads it through [snapshot_to_yojson] below, so there is no second
      table to keep in step. *)
  let should_report ~site ~path ~detail =
    Stdlib.Mutex.protect mutex (fun () ->
      let key = site, path in
      (* NDT-OK: wall clock stamps first_observed for dashboard telemetry;
         no branch reads it. *)
      let now = Unix.gettimeofday () in
      match Table.find_opt reported key with
      | Some (previous, first_observed) when String.equal previous detail ->
          false
      | Some (_, first_observed) ->
          Table.replace reported key (detail, first_observed);
          true
      | None ->
          Table.replace reported key (detail, now);
          true)
  ;;

  (** [true] when a previously reported problem cleared — the caller may log
      the recovery transition once. *)
  let note_recovered ~site ~path =
    Stdlib.Mutex.protect mutex (fun () ->
      let key = site, path in
      match Table.find_opt reported key with
      | None -> false
      | Some _ ->
        Table.remove reported key;
        true)
  ;;

  (** Drop any reported problem state for (site, path) without observing
      whether one existed.  For outcomes whose recovery transition is not
      logged — the file disappeared, or the scan site whose recovery the
      [Meta_read] site already reports — the clear itself is the whole
      operation. *)
  let clear ~site ~path =
    Stdlib.Mutex.protect mutex (fun () -> Table.remove reported (site, path))
  ;;

  let site_to_string = function
    | Meta_read -> "meta_read"
    | Keepalive_scan -> "keepalive_scan"
    | Persistent_scan -> "persistent_scan"
  ;;

  (** The dashboard projection reads the same rows [should_report] wrote:
      one table, one truth, no sync step where a clear on one side could
      leave the other side stale. *)
  let snapshot () =
    Stdlib.Mutex.protect mutex (fun () ->
      Table.fold
        (fun (site, path) (detail, first_observed) acc ->
           { site; path; detail; first_observed } :: acc)
        reported [])
  ;;

  let snapshot_to_yojson () =
    `List
      (List.map
         (fun (e : entry) ->
            `Assoc
              [ ("site", `String (site_to_string e.site))
              ; ("path", `String e.path)
              ; ("detail", `String e.detail)
              ; ("first_observed", `Float e.first_observed)
              ])
         (snapshot ()))
  ;;

  let reset () =
    Stdlib.Mutex.protect mutex (fun () -> Table.reset reported)
  ;;
end

type meta_presence =
  | Meta_absent
  | Meta_present of Keeper_meta_contract.keeper_meta
  | Meta_not_current of string

(* The bytes-to-meta half of a snapshot read. The file reader and the
   in-memory read-back below share it, so both repair, parse and decode the
   same way. *)
type decoded_snapshot =
  | Decoded of Keeper_meta_contract.keeper_meta
  | Not_json of string
  | Not_current_schema of string

let decode_snapshot_content ~context content =
  match Safe_ops.parse_json_off_fiber ~context content with
  | Error detail -> Not_json detail
  | Ok json ->
    (match meta_of_json json with
     | Ok meta -> Decoded meta
     | Error detail -> Not_current_schema detail)
;;

let snapshot_read_back (written : Keeper_meta_contract.keeper_meta) =
  match
    decode_snapshot_content
      ~context:("snapshot of keeper " ^ written.name)
      (snapshot_payload written)
  with
  | Decoded meta -> Ok meta
  | Not_json detail | Not_current_schema detail -> Error detail
;;

let read_meta_file_path_presence path : (meta_presence, string) result =
  (* A reader decodes and never writes: the per-Keeper Owner is the only
     writer of this file, and it writes through [meta_to_json], whose every
     label is one the decoder reads back.

     Fail open. A meta this binary cannot read is an absent meta, not a dead
     keeper: the TOML declaration carries the whole setup, so the boot path
     re-materialises one. Refusing instead took the fleet down three times on
     2026-08-23 (#29490, #29601, and the generation/last_blocker removal),
     every time on a field this binary had itself stopped writing. What is
     lost is the accumulated counters in the unreadable file, and the WARN
     below is the record of that loss. *)
  let fail_open detail =
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MetaReadFailures)
      ~labels:[("keeper", "aggregate"); ("site", "meta_parse")]
      ();
    if Problem_report_state.should_report ~site:Meta_read ~path ~detail
    then
      Log.Keeper.warn
        "keeper meta unreadable at %s, treating as absent (accumulated \
         counters in it are lost; the declaration re-materialises the \
         keeper): %s"
        path
        detail;
    (* main took the recovery decision (#29610: unreadable is absent, not fatal);
       this branch keeps its own contribution, which is that the loss shows
       up in the unreadable-store registry instead of only in a log line. *)
    Ok (Meta_not_current detail)
  in
  match File_version_cache.Strict.find_regular parsed_meta_stat_cache path with
  | Some meta ->
    if Problem_report_state.note_recovered ~site:Meta_read ~path
    then Log.Keeper.info "keeper meta parse recovered for %s" path;
    Ok (Meta_present meta)
  | None ->
    let stamp = File_version_cache.Strict.stamp_regular parsed_meta_stat_cache path in
    match Safe_ops.read_file_opt_result path with
    | Error error ->
      evict_cached_parsed_meta ~path;
      Error (Safe_ops.read_file_error_to_string error)
    | Ok None ->
      evict_cached_parsed_meta ~path;
      Problem_report_state.clear ~site:Meta_read ~path;
      Ok Meta_absent
    | Ok (Some content) ->
      (match find_cached_parsed_meta ~path ~content with
       | Some meta ->
         Option.iter
           (fun stamp ->
             File_version_cache.Strict.remember_regular parsed_meta_stat_cache path stamp meta)
           stamp;
         if Problem_report_state.note_recovered ~site:Meta_read ~path
         then Log.Keeper.info "keeper meta parse recovered for %s" path;
         Ok (Meta_present meta)
       | None ->
         (match decode_snapshot_content ~context:path content with
          | Not_json detail ->
            evict_cached_parsed_meta ~path;
            Error detail
          | Decoded meta ->
            store_cached_parsed_meta ~path ~content meta;
            Option.iter
              (fun stamp ->
                File_version_cache.Strict.remember_regular parsed_meta_stat_cache path stamp meta)
              stamp;
            if Problem_report_state.note_recovered ~site:Meta_read ~path
            then Log.Keeper.info "keeper meta parse recovered for %s" path;
            Ok (Meta_present meta)
          | Not_current_schema detail ->
            evict_cached_parsed_meta ~path;
            fail_open detail))
;;

let read_meta_file_path path : (Keeper_meta_contract.keeper_meta option, string) result =
  read_meta_file_path_presence path
  |> Result.map (function
    | Meta_present meta -> Some meta
    | Meta_absent | Meta_not_current _ -> None)
;;

type current_meta_rejection =
  | Unreadable of string
  | Invalid_json of string
  | Not_current of string

let read_meta_file_path_read_only ~ownership_root path =
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    Error (Unreadable (Fs_compat.owned_regular_file_read_error_to_string error))
  | Ok None -> Ok None
  | Ok (Some contents) ->
    (match Yojson.Safe.from_string contents with
     | exception Yojson.Json_error detail -> Error (Invalid_json detail)
     | json ->
       (match meta_of_json json with
        | Ok meta -> Ok (Some meta)
        | Error detail -> Error (Not_current detail)))
;;

let validate_current_meta_file_result path : (unit, current_meta_rejection) result =
  (* Deploy-gate twin of [read_meta_file_path]: the same decode
     ([meta_of_json]) minus the fail-open. [Not_current] fires exactly when
     the runtime would read the file as absent and re-materialise the Keeper
     from its declaration (#29610), losing the accumulated counters and the
     persisted task binding. [Unreadable] preserves a file I/O failure and
     [Invalid_json] a parse failure, both of which the ordinary runtime read
     returns as [Error]. The deployment preflight runs this
     between the previous runtime's stop and the next one's start — the
     writer lease has to be free — so a rejection holds the plane down until
     the operator repairs the file and redeploys. That downtime is the price
     of keeping the counters the boot-time fail-open would lose. *)
  match Fs_compat.load_file_opt path with
  | exception Sys_error detail -> Error (Unreadable detail)
  | None -> Ok ()
  | Some contents ->
    match Safe_ops.parse_json_off_fiber ~context:path contents with
    | Error detail -> Error (Invalid_json detail)
    | Ok json ->
      (match meta_of_json json with
       | Ok _ -> Ok ()
       | Error detail -> Error (Not_current detail))
;;

let persisted_keeper_names_of_entries entries =
  entries
  |> List.filter_map Keeper_runtime_root_entry.metadata_keeper_name
  |> List.filter validate_name
  |> List.sort String.compare
;;

(* The Keeper directory also holds each Keeper's databases, locks and logs, so
   a listing is many times longer than the roster it yields. Reading the names
   and picking the roster out of them is one pool job: on a fiber of the main
   domain both would hold every other fiber for as long as the directory is
   long. The read-only listings below are pool jobs for the same reason. *)
let persisted_keeper_names_result config =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let dir = keeper_dir config in
  match Safe_ops.list_dir_safe dir with
  | Error e ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MetaReadFailures)
      ~labels:[("keeper", "aggregate"); ("site", "persisted_listdir")]
      ();
    Error (Printf.sprintf "failed to list keeper directory %s: %s" dir e)
  | Ok files -> Ok (persisted_keeper_names_of_entries files)
;;

(* Include per-entry inspection in the interval guarded by the directory's
   identity. A vanished child must not hide a vanished or replaced store. *)
let with_retained_root_entries dir inspect =
  match Unix.lstat dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> inspect []
  | exception Unix.Unix_error (cause, _, _) ->
    Error
      (Printf.sprintf
         "failed to inspect keeper directory %s: %s"
         dir
         (Unix.error_message cause))
  | ({ Unix.st_kind = Unix.S_DIR; _ } as initial_stat) ->
    (match Unix.opendir dir with
     | exception Unix.Unix_error (cause, _, _) ->
       Error
         (Printf.sprintf
            "failed to open keeper directory %s: %s"
            dir
            (Unix.error_message cause))
     | handle ->
       let rec read reversed =
         match Unix.readdir handle with
         | entry -> read (entry :: reversed)
         | exception End_of_file -> Ok (List.rev reversed)
         | exception Unix.Unix_error (cause, _, _) ->
           Error (Unix.error_message cause)
       in
       let entries = read [] in
       let closed =
         match Unix.closedir handle with
         | () -> Ok ()
         | exception Unix.Unix_error (cause, _, _) ->
           Error (Unix.error_message cause)
       in
       let result =
         match entries, closed with
         | Ok files, Ok () -> inspect files
         | Error detail, _ | _, Error detail ->
           Error (Printf.sprintf "failed to list keeper directory %s: %s" dir detail)
       in
       (match Unix.lstat dir with
        | final_stat
          when final_stat.Unix.st_kind = Unix.S_DIR
               && final_stat.st_dev = initial_stat.st_dev
               && final_stat.st_ino = initial_stat.st_ino ->
          result
        | _ -> Error ("keeper store changed while listing: " ^ dir)
        | exception Unix.Unix_error (cause, _, _) ->
          Error
            (Printf.sprintf
               "keeper store changed while listing %s: %s"
               dir
               (Unix.error_message cause))))
  | { Unix.st_kind = Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
    Error (Printf.sprintf "keeper store is not a directory: %s" dir)
;;

let persisted_keeper_names_in_dir_read_only_result dir =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  with_retained_root_entries dir @@ fun entries ->
  Ok (persisted_keeper_names_of_entries entries)
;;

let persisted_keeper_names_read_only_result config =
  persisted_keeper_names_in_dir_read_only_result (Workspace.keepers_runtime_dir config)
;;

let persisted_keeper_names_in_base_path_read_only_result ~base_path =
  persisted_keeper_names_in_dir_read_only_result (Common.keepers_runtime_dir_of_base ~base_path)
;;

type refused_keeper =
  { refused_name : string
  ; detail : string
  }

type retained_keepers =
  { names : string list
  ; refused : refused_keeper list
  }

(* A pre-upgrade workspace may still contain a directory called [alpha.json].
   It is a refused name, never metadata for [alpha]. A non-directory keeps
   its existing metadata-owner interpretation without following any links. *)
let inventory_keeper_names ?(after_listing = fun () -> ()) ~definition_paths dir =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  with_retained_root_entries dir @@ fun entries ->
  after_listing ();
  let keep (names, refused) name =
    match Keeper_id.Keeper_name.of_string name with
    | Ok name -> Keeper_id.Keeper_name.to_string name :: names, refused
    | Error detail -> names, { refused_name = name; detail } :: refused
  in
  let declared =
    List.fold_left
      (fun acc path -> keep acc (Keeper_types_profile_toml.keeper_toml_stem path))
      ([], []) definition_paths
  in
  let* names, refused =
    List.fold_left
      (fun result entry ->
         let* acc = result in
         if String.equal entry "." || String.equal entry ".."
            || Common.is_keepers_root_store_dirname entry
         then Ok acc
         else
           match Unix.lstat (Filename.concat dir entry) with
           | { Unix.st_kind = Unix.S_DIR; _ } -> Ok (keep acc entry)
           | { Unix.st_kind = Unix.S_LNK; _ } when validate_name entry ->
             Error ("retained Keeper entry is a symlink: " ^ entry)
           | { Unix.st_kind = Unix.(S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK); _ } ->
             (match Keeper_runtime_root_entry.metadata_keeper_name entry with
              | Some name -> Ok (keep acc name)
              | None -> Ok acc)
           (* A writer may have renamed a temporary file since readdir.
              Only absence is benign. The store itself is checked afterwards. *)
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok acc
           | exception Unix.Unix_error (cause, _, _) ->
             Error
               (Printf.sprintf
                  "failed to inspect retained Keeper entry %s: %s"
                  entry
                  (Unix.error_message cause)))
      (Ok declared)
      entries
  in
  (* A definition, a directory and a metadata file of one name are one refusal. *)
  let by_name a b = String.compare a.refused_name b.refused_name in
  Ok { names = List.sort_uniq String.compare names; refused = List.sort_uniq by_name refused }
;;

let retained_keepers_read_only_result config =
  inventory_keeper_names ~definition_paths:[] (Workspace.keepers_runtime_dir config)
;;

let refused_keeper_names_read_only_result ~base_path ~definition_paths =
  inventory_keeper_names ~definition_paths (Common.keepers_runtime_dir_of_base ~base_path)
  |> Result.map (fun inventory -> inventory.refused)
;;

let persisted_keeper_names config =
  match persisted_keeper_names_result config with
  | Ok names -> names
  | Error msg ->
    Log.Keeper.warn "persisted_keeper_names: %s" msg;
    []
;;


type undecodable_meta =
  | Skip_undecodable_meta
  | Fail_on_undecodable_meta

(* Every Keeper's file and declaration are looked at, so the listing and the
   reads are one pool job. *)
let persisted_effective_metas ~on_undecodable config =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let read_effective keeper_name : (meta_presence, string) result =
    match read_meta_file_path_presence (keeper_meta_path config keeper_name) with
    | Ok (Meta_present meta) ->
      Keeper_meta_contract.effective_meta_result
        ~base_path:config.Workspace.base_path
        meta
      |> Result.map (fun effective -> Meta_present effective)
    | (Ok (Meta_absent | Meta_not_current _) | Error _) as other -> other
  in
  let rec collect metas = function
    | [] -> Ok (List.rev metas)
    | keeper_name :: rest ->
      (match read_effective keeper_name with
       | Error detail -> Error detail
       | Ok Meta_absent -> collect metas rest
       | Ok (Meta_not_current detail) ->
         (match on_undecodable with
          | Skip_undecodable_meta -> collect metas rest
          | Fail_on_undecodable_meta ->
            Error
              (Printf.sprintf
                 "Keeper %s has settings this build cannot read: %s"
                 keeper_name
                 detail))
       | Ok (Meta_present meta) -> collect ((keeper_name, meta) :: metas) rest)
  in
  match persisted_keeper_names_result config with
  | Error _ as error -> error
  | Ok keeper_names -> collect [] keeper_names
;;

let keeper_for_mention_target_in metas ~mention_target =
  match Keeper_identity.Keeper_id.of_string mention_target with
  | None -> Ok None
  | Some target_id ->
    let claims (_keeper_name, (meta : Keeper_meta_contract.keeper_meta)) =
      List.exists
        (fun alias ->
           match Keeper_identity.Keeper_id.of_string alias with
           | Some alias_id -> Keeper_identity.Keeper_id.equal alias_id target_id
           | None -> false)
        meta.mention_targets
    in
    (match List.filter claims metas with
     | [] -> Ok None
     | [ match_ ] -> Ok (Some match_)
     | matches ->
       Error
         (Printf.sprintf
            "multiple persisted Keepers claim mention_target=%s: %s"
            (String.trim mention_target)
            (matches |> List.map fst |> String.concat ",")))
;;

let configured_keeper_names config =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  Keeper_types_profile.discover_keepers_toml
    (Config_dir_resolver.keepers_dir_for_base_path
       ~base_path:config.Workspace.base_path)
  |> List.filter_map (fun discovery ->
    Option.map Keeper_id.Keeper_name.to_string
      (Keeper_types_profile.keeper_toml_discovery_name discovery))
  |> dedupe_keep_order
;;

(* Discovery uses persisted JSON (.masc/keepers/*.json) as primary source.
   JSON files are scoped to the server's base_path, so test isolation works.
   Overlay keepers (from .masc/config/keepers/*.toml) are materialized to
   JSON at boot by load_or_materialize_boot_meta, so they appear here too.
   Every canonical root [.json] is metadata authority. *)
let keeper_names_result config =
  persisted_keeper_names_result config
;;

let declarative_autoboot_enabled_by_default config name =
  match
    load_keeper_profile_defaults_result_for_base_path
      ~base_path:config.Workspace.base_path
      name
  with
  | Error _ -> false
  | Ok defaults ->
    Keeper_activation_mode.(
      restore_owner (effective ~declared:defaults.activation_mode ~stored:None))
;;

let autoboot_from_defaults defaults meta =
  match defaults with
  | Error _ -> false
  | Ok (defaults : keeper_profile_defaults) ->
    Keeper_activation_mode.(
      restore_owner
        (effective ~declared:defaults.activation_mode ~stored:(Some meta.activation_mode)))
;;

let effective_autoboot_enabled config name meta =
  autoboot_from_defaults
    (load_keeper_profile_defaults_result_for_base_path
       ~base_path:config.Workspace.base_path name)
    meta
;;

let keepalive_keeper_names config =
  configured_keeper_names config
  |> List.filter (fun name ->
       match Runtime_account_access.engine_keeper_admission name with
       | Runtime_account_access.Registered_operator_keeper
       | Runtime_account_access.Active_person_keeper _ -> true
       | Runtime_account_access.Owner_disabled _
       | Runtime_account_access.Unregistered_keeper
       | Runtime_account_access.Authz_uncertain -> false)
  |> List.filter_map (fun name ->
    let path = keeper_meta_path config name in
    match
      read_meta_file_path path
    with
    | Ok (Some meta)
      when (not meta.paused) && effective_autoboot_enabled config name meta ->
        Problem_report_state.clear ~site:Keepalive_scan ~path;
        Some meta.name
    | Ok (Some _) ->
      Problem_report_state.clear ~site:Keepalive_scan ~path;
      None
    | Ok None ->
      Problem_report_state.clear ~site:Keepalive_scan ~path;
      if declarative_autoboot_enabled_by_default config name then Some name
      else None
    | Error msg ->
      (* A meta file that cannot be read or parsed is logged and excluded,
         so discovery never treats a corrupt file as a deleted keeper and the
         degraded state is operator-visible. The WARN fires on
         failure-state transitions only, not per scan. *)
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string MetaReadFailures)
        ~labels:[("keeper", name); ("site", "keepalive_read")]
        ();
      if Problem_report_state.should_report ~site:Keepalive_scan ~path ~detail:msg
      then
        Log.Keeper.warn
          "keepalive_keeper_names: meta read failed for %s, dropping from keepalive set: %s"
          name
          msg;
      None)
;;

(** Names of keepers that should be running across sessions.
    A keeper is "persistent" when its stored meta has autoboot enabled
    and is not currently paused - i.e. the operator expects the runtime
    to keep it alive after restart.

    The rule is the one of [keepalive_keeper_names], for readers that care
    about durability rather than the keepalive fiber. The source is not:
    [keepalive_keeper_names] reads the meta files, and this scan reads
    through [read_meta].

    [read_meta] reads the stored meta of a Keeper by name. The operator
    snapshot calls this for a snapshot that carries Keepers and gives the
    read that asks the Keeper's Owner first ([Keeper_stored_meta.read], a
    module above this one). The scan then answers from what the Owner
    holds: a meta file that was changed outside the server, or that no
    longer reads, while its Owner stands for it is neither read nor
    reported here. *)
let scan_persistent_agent_names
      config
      ~(read_meta : string -> (Keeper_meta_contract.keeper_meta option, string) result)
      configured
  =
  let results = configured
  |> List.map (fun (name, autoboot_enabled) ->
    let path = keeper_meta_path config name in
    match read_meta name with
    | Ok (Some meta)
      when not meta.paused && autoboot_enabled meta ->
        Problem_report_state.clear ~site:Persistent_scan ~path;
        Ok (Some meta.name)
    | Ok (Some _) ->
      Problem_report_state.clear ~site:Persistent_scan ~path;
      Ok None
    | Ok None ->
      Problem_report_state.clear ~site:Persistent_scan ~path;
      Ok None
    | Error msg ->
      (* Issue #8377: same anti-pattern as keepalive_keeper_names:
         Error was silently collapsed into None. Operator can't
         distinguish "keeper intentionally not persistent" from
         "meta file is corrupt and we couldn't read it".  Issue #28844:
         the WARN fires on failure-state transitions only. *)
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string MetaReadFailures)
        ~labels:[("keeper", name); ("site", "persistent_read")]
        ();
      if Problem_report_state.should_report ~site:Persistent_scan ~path ~detail:msg
      then
        Log.Keeper.warn
          "persistent_agent_names_with_unread: meta read failed for %s, treating as \
           non-persistent: %s"
          name
          msg;
      Error {Keeper_snapshot_unread.name; reason = Meta_read_failed msg})
  in
  List.fold_right (fun result (names, unread) -> match result with
    | Ok (Some name) -> name :: names, unread
    | Ok None -> names, unread
    | Error failed -> names, failed :: unread) results ([], [])
;;

let persistent_agent_names_with_unread config ~read_meta =
  let configured =
    List.map (fun name -> name, effective_autoboot_enabled config name)
      (configured_keeper_names config)
  in
  scan_persistent_agent_names config ~read_meta configured
;;

let persistent_agent_names_with_profiles config ~read_meta =
  let snapshot = read_keeper_profile_snapshot ~base_path:config.Workspace.base_path in
  let rec from_snapshot acc = function
    | [] ->
      (* Discovery visits names in filename order, including their suffix.
         For example, a-x.toml precedes a.toml. *)
      let by_file (left, _, _) (right, _, _) = String.compare left right in
      Some (List.sort by_file acc |> List.map (fun (_, name, enabled) -> name, enabled))
    | name :: rest ->
      (match snapshot_keeper_declaration snapshot name with
       | Error _ -> None
       | Ok declaration ->
         let filename = name ^ Config_dir_resolver.keeper_toml_suffix in
         from_snapshot
           ((filename, name, autoboot_from_defaults declaration.profile_defaults) :: acc)
           rest)
  in
  let persistent =
    match from_snapshot [] (snapshot_configured_keeper_names snapshot :> string list) with
    | Some configured -> scan_persistent_agent_names config ~read_meta configured
    | None ->
      (* Fleet lookup refuses duplicate name claims. The persistent scan uses
         the declared names in discovery order and reads each canonical file.
         Preserve this distinction when a declaration cannot be resolved. *)
      persistent_agent_names_with_unread config ~read_meta
  in
  snapshot, persistent
;;

(* A record is the file of a Keeper name. The readers below take a text a
   caller sent, and a text no Keeper can be named has no record: no file is
   opened for it. *)
let requested_record config name =
  match Keeper_id.Keeper_name.of_string (String.trim name) with
  | Error (_ : string) -> None
  | Ok keeper_name ->
    let requested_name = Keeper_id.Keeper_name.to_string keeper_name in
    Some (requested_name, keeper_meta_path config requested_name)
;;

let read_meta_resolved config name : ((string * Keeper_meta_contract.keeper_meta) option, string) result =
  match requested_record config name with
  | None -> Ok None
  | Some (requested_name, path) ->
    read_meta_file_path path
    |> Result.map (Option.map (fun meta -> requested_name, meta))
;;

let read_meta_presence config name : (meta_presence, string) result =
  match requested_record config name with
  | None -> Ok Meta_absent
  | Some (_requested_name, path) -> read_meta_file_path_presence path
;;

let read_meta config name : (Keeper_meta_contract.keeper_meta option, string) result =
  match requested_record config name with
  | None -> Ok None
  | Some (requested_name, path) ->
    if Env_config.KeeperRuntime.debug ()
    then
      Log.Keeper.debug
        "read_meta name=%s path=%s exists=%b"
        requested_name
        path
        (Fs_compat.file_exists path);
    read_meta_file_path path
;;

let read_effective_meta_resolved config name
    : ((string * Keeper_meta_contract.keeper_meta) option, string) result =
  match read_meta_resolved config name with
  | Error _ as err -> err
  | Ok None -> Ok None
  | Ok (Some (resolved_name, meta)) -> (
      match
        Keeper_meta_contract.effective_meta_result
          ~base_path:config.Workspace.base_path
          meta
      with
      | Ok meta -> Ok (Some (resolved_name, meta))
      | Error msg -> Error msg)
;;

let read_effective_meta config name
    : (Keeper_meta_contract.keeper_meta option, string) result =
  match read_effective_meta_resolved config name with
  | Ok (Some (_resolved_name, meta)) -> Ok (Some meta)
  | Ok None -> Ok None
  | Error _ as err -> err
;;

(* The one place a requested name is refused as blank, so the identity minted
   here is the only one a reader of this presence needs. *)
let read_effective_meta_presence_named config name
  : (Keeper_identity.Keeper_id.t * meta_presence, string) result =
  match Keeper_identity.Keeper_id.of_string name with
  | None -> Error "keeper name is empty"
  | Some keeper_id ->
    let presence =
      match read_meta_presence config name with
      | Error _ as err -> err
      | Ok (Meta_absent | Meta_not_current _) as presence -> presence
      | Ok (Meta_present meta) ->
        Keeper_meta_contract.effective_meta_result
          ~base_path:config.Workspace.base_path
          meta
        |> Result.map (fun meta -> Meta_present meta)
    in
    Result.map (fun presence -> keeper_id, presence) presence
;;

let read_effective_meta_presence config name : (meta_presence, string) result =
  Result.map
    (fun (_keeper_id, presence) -> presence)
    (read_effective_meta_presence_named config name)
;;

let replace_snapshot config (persisted : Keeper_meta_contract.keeper_meta) =
  let path = keeper_meta_path config persisted.name in
  persist_snapshot ~ownership_root:config.Workspace.base_path path persisted
;;

let remove_snapshot config ~name =
  let path = keeper_meta_path config name in
  evict_cached_parsed_meta ~path;
  Fun.protect
    ~finally:(fun () -> evict_cached_parsed_meta ~path)
    (fun () ->
      Keeper_fs.remove_file_durable
        ~ownership_root:config.Workspace.base_path
        path
      |> settle_durable_remove path)
;;

module For_testing = struct
  let retained_keepers_after_listing ~after_listing config =
    inventory_keeper_names ~after_listing ~definition_paths:[] (Workspace.keepers_runtime_dir config)
  ;;

  let settle_durable_replace = settle_durable_replace
  let settle_durable_remove = settle_durable_remove
end
