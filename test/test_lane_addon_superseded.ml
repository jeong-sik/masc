open Masc
module S = Lane_addon_superseded

let now_ms = 1_000L
let owner ?(revision = "r1") id = { S.id; source_path = "lanes/" ^ id ^ ".toml"; revision }

let binding ?(release = S.Released) ?(owner = Some (owner "lane")) ?(visibility = "shared")
    ?(persistence = S.Ephemeral) ?(minted_ms = 10L) instance_id =
  { S.identity = S.Minted { instance_id; minted_ms }; release; owner; visibility; persistence }

let plan ?(live = []) ?(faulted = []) bindings =
  S.plan ~now_ms ~live:(fun id -> List.mem id live)
    ~owner_faulted:(fun (o : S.owner) -> List.mem o.id faulted) bindings

let check_eligible expected (count : S.count) =
  Alcotest.(check (list string)) "eligible instances" expected count.eligible

let test_superseded_release_goes () =
  let count = plan [ binding "0001"; binding "0002" ] in
  check_eligible [ "0001" ] count;
  Alcotest.(check int) "the representative stays" 1 count.protected

let test_live_instance_stays () = check_eligible [] (plan ~live:[ "0001" ] [ binding "0001"; binding "0002" ])

let test_unreleased_instance_stays () =
  check_eligible [] (plan [ binding ~release:S.Not_released "0001"; binding "0002" ])

let test_ownerless_instance_stays () = check_eligible [] (plan [ binding ~owner:None "0001"; binding ~owner:None "0002" ])

let test_faulted_owner_stays () = check_eligible [] (plan ~faulted:[ "lane" ] [ binding "0001"; binding "0002" ])

let test_other_visibility_diverges () =
  let count = plan [ binding ~visibility:"operator" "0001"; binding ~visibility:"operator" "0002"; binding "0003" ] in
  check_eligible [] count;
  Alcotest.(check int) "both differ from the representative" 2 count.diverging_bindings;
  Alcotest.(check int) "one revision group" 1 count.diverging_groups

let test_unusable_time_never_represents () =
  let count =
    plan [ binding "0001"; binding "0002"; binding ~minted_ms:2_000L "0003";
      { (binding "0004") with S.identity = S.Unminted } ]
  in
  check_eligible [ "0001" ] count;
  Alcotest.(check int) "the representative, the future and the unminted binding stay" 3 count.protected

let test_other_revision_is_its_own_group () =
  check_eligible [] (plan [ binding "0001"; binding ~owner:(Some (owner ~revision:"r2" "lane")) "0002" ])

let persistent runtime = S.Persistent { package_id = "package"; runtime }

let test_persistent_same_runtime_goes () =
  check_eligible [ "0001" ]
    (plan [ binding ~persistence:(persistent "docker") "0001"; binding ~persistence:(persistent "docker") "0002" ])

let test_persistent_other_runtime_diverges () =
  let count =
    plan [ binding ~persistence:(persistent "podman") "0001"; binding ~persistence:(persistent "docker") "0002" ]
  in
  check_eligible [] count;
  Alcotest.(check int) "one persistent group" 1 count.diverging_groups

let test_persistent_representative_stays () =
  check_eligible []
    (plan [ binding ~persistence:(persistent "docker") "0001"; binding "0002" ])

let test_unreadable_package_stays () =
  check_eligible [] (plan [ binding ~persistence:S.Package_unreadable "0001"; binding "0002" ])

let test_unclaimed_folders () =
  let unclaimed claims =
    S.unclaimed ~folder_key:fst ~instance_key:(fun id -> "key-" ^ id) claims
      [ ("key-kept", "observations"); ("key-gone", "observations"); ("key-kept", "actions"); ("key-none", "actions") ]
    |> List.map snd in
  Alcotest.(check (list string)) "a folder no claimed instance names goes, in listing order"
    [ "observations"; "actions" ] (unclaimed (S.Claimed [ "kept" ]));
  Alcotest.(check (list string)) "a record that names no instance keeps every folder" []
    (unclaimed S.Unattributed)

module Census = Lane_addon_superseded_census

let rec mkdir_p path =
  if not (Sys.file_exists path) then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700)

let write_file ~root relative size =
  let path = Filename.concat root relative in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel (String.make size 'x'))

(* An eligible and a kept instance, a directory with no binding, a symbolic
   link and a kept instance with no files at all. *)
let test_census_counts_each_instance_files () =
  let root = Filename.temp_dir "lane-superseded-census" "" in
  let observation id name = Filename.concat (Lane_addon_store.observation_dir id) name in
  write_file ~root (Lane_addon_store.binding_path "0001") 10;
  write_file ~root (observation "0001" "a.jsonl") 100;
  write_file ~root (observation "0001" "nested/b.jsonl") 50;
  write_file ~root (Lane_addon_store.action_path ~instance_id:"0001" ~request_id:"r") 5;
  write_file ~root (Lane_addon_store.binding_path "0002") 20;
  write_file ~root (observation "0002" "a.jsonl") 7;
  write_file ~root (observation "unbound" "a.jsonl") 1000;
  Unix.symlink
    (Filename.concat root (observation "unbound" "a.jsonl"))
    (Filename.concat root (observation "0001" "link.jsonl"));
  match Census.count ~root ~eligible:[ "0001" ] ~kept:[ "0002"; "0003" ] with
  | Error detail -> Alcotest.fail detail
  | Ok report ->
    Alcotest.(check (pair int int)) "instances" (1, 2) (report.eligible, report.kept);
    Alcotest.(check int64) "eligible binding, observations and actions" 165L report.eligible_bytes;
    Alcotest.(check int64) "kept instances, the one without files as zero" 27L report.kept_bytes;
    Alcotest.(check int64) "every observation file, the link not followed" 1157L
      report.observations_bytes

module Gc = struct
  include Lane_addon_retained_gc

  (* A whole sweep: what is chosen goes at once. *)
  let sweep_unreachable ?now ?in_flight_grace_sec ?domains ?go_on ~lane_addons_root () =
    Result.bind
      (choose ?now ?in_flight_grace_sec ?domains ?go_on ~lane_addons_root ())
      (fun chosen -> delete ?domains ?go_on chosen)
end

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
      Unix.unlink path

let with_temp_root prefix f =
  let root = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> remove_tree root) (fun () -> f root)

let write_text ~root relative contents =
  let path = Filename.concat root relative in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel contents);
  path

let set_mtime path mtime = Unix.utimes path mtime mtime

let make_digest prefix fill = prefix ^ String.make 62 fill

let test_gc_missing_root_and_invalid_grace () =
  with_temp_root "lane-retained-gc-missing-" (fun parent ->
    let missing = Filename.concat parent "absent" in
    (match Gc.sweep_unreachable ~lane_addons_root:missing () with
     | Error detail -> Alcotest.fail detail
     | Ok r ->
         Alcotest.(check int) "kept files" 0 r.kept_files;
         Alcotest.(check int) "protected in flight" 0 r.protected_in_flight;
         Alcotest.(check int) "deleted evidence" 0 r.deleted_evidence_files;
         Alcotest.(check int) "deleted sequences" 0 r.deleted_sequence_files;
         Alcotest.(check int64) "deleted bytes" 0L r.deleted_bytes;
         Alcotest.(check int) "pruned shards" 0 r.pruned_shard_dirs);
    Alcotest.(check bool) "negative grace refused" true
      (Result.is_error (Gc.sweep_unreachable ~in_flight_grace_sec:(-1.0) ~lane_addons_root:missing ()));
    Alcotest.(check bool) "nan grace refused" true
      (Result.is_error (Gc.sweep_unreachable ~in_flight_grace_sec:Float.nan ~lane_addons_root:missing ())))

let test_gc_flat_and_sharded_retention_deletion_and_shard_prune () =
  let now = 10_000.0 in
  let old = now -. 600.0 in
  let live_json = make_digest "aa" '1' in
  let dead_json = make_digest "aa" '2' in
  let live_png = make_digest "22" '1' in
  let live_wav = make_digest "33" '1' in
  let flat_live_json = make_digest "44" '1' in
  let live_seq = make_digest "55" '1' in
  let dead_png = make_digest "bb" '1' in
  let dead_wav = make_digest "cc" '1' in
  let flat_dead_png = make_digest "dd" '1' in
  let dead_seq = make_digest "ee" '1' in
  with_temp_root "lane-retained-gc-sweep-" (fun root ->
    ignore
      (write_text ~root "bindings/inst.json"
         (Printf.sprintf
            {|{"e":"lane-evidence:%s","p":"lane-png:%s","w":"lane-wav:%s","f":"%s","s":"lane-sequence:%s"}|}
            live_json live_png live_wav flat_live_json live_seq));
    let p_live_json = write_text ~root ("evidence/aa/" ^ live_json ^ ".json") "{}" in
    let p_dead_json = write_text ~root ("evidence/aa/" ^ dead_json ^ ".json") (String.make 11 'x') in
    let p_live_png = write_text ~root ("evidence/22/" ^ live_png ^ ".png") "png" in
    let p_live_wav = write_text ~root ("evidence/33/" ^ live_wav ^ ".wav") "wav" in
    let p_flat_live = write_text ~root ("evidence/" ^ flat_live_json ^ ".json") "{}" in
    let p_dead_png = write_text ~root ("evidence/bb/" ^ dead_png ^ ".png") (String.make 22 'x') in
    let p_dead_wav = write_text ~root ("evidence/cc/" ^ dead_wav ^ ".wav") (String.make 33 'x') in
    let p_flat_dead_png = write_text ~root ("evidence/" ^ flat_dead_png ^ ".png") (String.make 44 'x') in
    let p_tmp = write_text ~root "evidence/.tmp-staged" "temp" in
    let p_live_seq = write_text ~root ("sequences/55/" ^ live_seq ^ ".json") "{}" in
    let p_dead_seq = write_text ~root ("sequences/ee/" ^ dead_seq ^ ".json") (String.make 55 'x') in
    List.iter (fun path -> set_mtime path old)
      [ p_dead_json; p_dead_png; p_dead_wav; p_flat_dead_png; p_dead_seq; p_tmp ];
    match Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root () with
    | Error detail -> Alcotest.fail detail
    | Ok r ->
        Alcotest.(check int) "kept files" 5 r.kept_files;
        Alcotest.(check int) "protected in flight" 0 r.protected_in_flight;
        Alcotest.(check int) "deleted evidence files" 4 r.deleted_evidence_files;
        Alcotest.(check int) "deleted sequence files" 1 r.deleted_sequence_files;
        Alcotest.(check int64) "deleted bytes" 165L r.deleted_bytes;
        Alcotest.(check int) "pruned shard dirs" 3 r.pruned_shard_dirs;
        List.iter
          (fun path -> Alcotest.(check bool) (path ^ " remains") true (Sys.file_exists path))
          [ p_live_json; p_live_png; p_live_wav; p_flat_live; p_live_seq; p_tmp;
            Filename.concat root "evidence/aa" ];
        List.iter
          (fun path -> Alcotest.(check bool) (path ^ " deleted") false (Sys.file_exists path))
          [ p_dead_json; p_dead_png; p_dead_wav; p_flat_dead_png; p_dead_seq;
            Filename.concat root "evidence/bb";
            Filename.concat root "evidence/cc";
            Filename.concat root "sequences/ee" ])

let test_gc_transitive_frozen_bundle_and_sequence_chain () =
  let now = 10_000.0 in
  let old = now -. 600.0 in
  let bundle_root = make_digest "10" 'a' in
  let nested_ev = make_digest "11" 'b' in
  let bundle_png = make_digest "12" 'c' in
  let bundle_wav = make_digest "13" 'd' in
  let seq_head = make_digest "20" 'e' in
  let seq_prev = make_digest "21" 'f' in
  let seq_root = make_digest "22" '0' in
  let orphan = make_digest "99" '1' in
  let orphan_child = make_digest "98" '2' in
  with_temp_root "lane-retained-gc-transitive-" (fun root ->
    ignore (write_text ~root "observations/inst/1.json" (Printf.sprintf {|{"bundle":"%s"}|} bundle_root));
    let p_bundle =
      write_text ~root ("evidence/10/" ^ bundle_root ^ ".json")
        (Printf.sprintf
           {|{"ev":"lane-evidence:%s","png":"lane-png:%s","wav":"lane-wav:%s","seq":"lane-sequence:%s"}|}
           nested_ev bundle_png bundle_wav seq_head)
    in
    let p_nested = write_text ~root ("evidence/" ^ nested_ev ^ ".json") "{}" in
    let p_png = write_text ~root ("evidence/12/" ^ bundle_png ^ ".png") "png" in
    let p_wav = write_text ~root ("evidence/13/" ^ bundle_wav ^ ".wav") "wav" in
    let p_seq_head =
      write_text ~root ("sequences/20/" ^ seq_head ^ ".json")
        (Printf.sprintf {|{"previous":"lane-sequence:%s"}|} seq_prev)
    in
    let p_seq_prev =
      write_text ~root ("sequences/" ^ seq_prev ^ ".json")
        (Printf.sprintf {|{"previous":"lane-sequence:%s"}|} seq_root)
    in
    let p_seq_root = write_text ~root ("sequences/22/" ^ seq_root ^ ".json") "{}" in
    let p_orphan =
      write_text ~root ("evidence/99/" ^ orphan ^ ".json")
        (Printf.sprintf {|{"child":"lane-evidence:%s"}|} orphan_child)
    in
    let p_orphan_child = write_text ~root ("evidence/98/" ^ orphan_child ^ ".json") "dead" in
    List.iter (fun path -> set_mtime path old) [ p_orphan; p_orphan_child ];
    match Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root () with
    | Error detail -> Alcotest.fail detail
    | Ok r ->
        Alcotest.(check int) "kept files" 7 r.kept_files;
        Alcotest.(check int) "deleted evidence files" 2 r.deleted_evidence_files;
        Alcotest.(check int) "deleted sequence files" 0 r.deleted_sequence_files;
        Alcotest.(check int) "pruned shard dirs" 2 r.pruned_shard_dirs;
        List.iter
          (fun path -> Alcotest.(check bool) (path ^ " kept") true (Sys.file_exists path))
          [ p_bundle; p_nested; p_png; p_wav; p_seq_head; p_seq_prev; p_seq_root ];
        List.iter
          (fun path -> Alcotest.(check bool) (path ^ " deleted") false (Sys.file_exists path))
          [ p_orphan; p_orphan_child ])

(* The files are read in pieces of 64 KiB. *)
let test_gc_reads_a_digest_that_two_reads_cut () =
  let now = 10_000.0 in
  let cut = make_digest "11" 'a' in
  let part_of_a_longer_run = make_digest "22" 'b' in
  with_temp_root "lane-retained-gc-cut-" (fun root ->
    ignore
      (write_text ~root "observations/inst/1.jsonl"
         (String.make (65536 - 10) ' ' ^ cut ^ " " ^ part_of_a_longer_run ^ "0"));
    let p_cut = write_text ~root ("evidence/11/" ^ cut ^ ".png") "png" in
    let p_longer = write_text ~root ("evidence/22/" ^ part_of_a_longer_run ^ ".png") "png" in
    List.iter (fun path -> set_mtime path (now -. 600.0)) [ p_cut; p_longer ];
    match Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root () with
    | Error detail -> Alcotest.fail detail
    | Ok (_ : Gc.report) ->
        Alcotest.(check bool) "the cut digest keeps its file" true (Sys.file_exists p_cut);
        Alcotest.(check bool) "a longer run of digits names no file" false
          (Sys.file_exists p_longer))

let test_gc_in_flight_grace_protects_recent_unreachable_only () =
  let now = 10_000.0 in
  let live = make_digest "11" 'a' in
  let recent_dead = make_digest "22" 'b' in
  let old_dead = make_digest "33" 'c' in
  with_temp_root "lane-retained-gc-grace-" (fun root ->
    ignore (write_text ~root "bindings/live.json" live);
    let p_live = write_text ~root ("evidence/11/" ^ live ^ ".json") "{}" in
    let p_recent = write_text ~root ("evidence/22/" ^ recent_dead ^ ".json") "recent" in
    let p_old = write_text ~root ("evidence/33/" ^ old_dead ^ ".json") "old" in
    set_mtime p_live 1.0;
    set_mtime p_recent (now -. 10.0);
    set_mtime p_old (now -. 301.0);
    match Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root () with
    | Error detail -> Alcotest.fail detail
    | Ok r ->
        Alcotest.(check int) "kept ancient reachable file" 1 r.kept_files;
        Alcotest.(check int) "protected recent unreachable file" 1 r.protected_in_flight;
        Alcotest.(check int) "deleted expired unreachable file" 1 r.deleted_evidence_files;
        Alcotest.(check int) "pruned old shard only" 1 r.pruned_shard_dirs;
        Alcotest.(check bool) "live file kept" true (Sys.file_exists p_live);
        Alcotest.(check bool) "recent unreachable kept" true (Sys.file_exists p_recent);
        Alcotest.(check bool) "old unreachable deleted" false (Sys.file_exists p_old))

let test_gc_fail_closed_on_unreadable_record () =
  if Unix.geteuid () <> 0 then
    let now = 10_000.0 in
    let dead = make_digest "ff" '1' in
    with_temp_root "lane-retained-gc-unreadable-" (fun root ->
      let p_dead = write_text ~root ("evidence/ff/" ^ dead ^ ".json") "dead" in
      set_mtime p_dead (now -. 600.0);
      let p_bad = write_text ~root "bindings/unreadable.json" "{}" in
      Unix.chmod p_bad 0o000;
      Fun.protect
        ~finally:(fun () -> Unix.chmod p_bad 0o600)
        (fun () ->
          Alcotest.(check bool) "unreadable record aborts sweep" true
            (Result.is_error (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
          Alcotest.(check bool) "dead file untouched on fail-closed abort" true
            (Sys.file_exists p_dead)))

let test_gc_fail_closed_on_symlink_and_hardlink () =
  let now = 10_000.0 in
  let old = now -. 600.0 in
  let valid_dead = make_digest "aa" '9' in
  let symlink_dead = make_digest "ff" '9' in
  let hardlink_dead = make_digest "fe" '9' in
  with_temp_root "lane-retained-gc-unsafe-" (fun root ->
    let p_valid = write_text ~root ("evidence/aa/" ^ valid_dead ^ ".json") "valid" in
    set_mtime p_valid old;
    let target = write_text ~root "outside-target.txt" "target" in
    let p_sym = Filename.concat root ("evidence/" ^ symlink_dead ^ ".json") in
    Unix.symlink target p_sym;
    Alcotest.(check bool) "symlink candidate aborts sweep" true
      (Result.is_error (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
    Alcotest.(check bool) "valid sibling untouched when symlink fails closed" true
      (Sys.file_exists p_valid);
    Unix.unlink p_sym;
    let p_hl = write_text ~root ("evidence/fe/" ^ hardlink_dead ^ ".json") "shared" in
    set_mtime p_hl old;
    let p_hl_alias = Filename.concat root "alias.json" in
    Unix.link p_hl p_hl_alias;
    Alcotest.(check bool) "multi-hardlink candidate aborts sweep" true
      (Result.is_error (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
    Alcotest.(check bool) "valid sibling untouched when hardlink fails closed" true
      (Sys.file_exists p_valid))

let test_gc_fail_closed_on_live_and_shard_symlinks () =
  let now = 10_000.0 in
  let old = now -. 600.0 in
  let valid_dead = make_digest "aa" '8' in
  let shard_digest = make_digest "bb" '8' in
  with_temp_root "lane-retained-gc-symlinks-" (fun root ->
    with_temp_root "lane-retained-gc-outside-" (fun outside ->
      let p_valid = write_text ~root ("evidence/aa/" ^ valid_dead ^ ".json") "valid" in
      set_mtime p_valid old;
      let live_target = write_text ~root:outside "live-target.json" "{}" in
      let live_link = Filename.concat root "bindings/live-link.json" in
      mkdir_p (Filename.dirname live_link);
      Unix.symlink live_target live_link;
      Alcotest.(check bool) "symlink in live record dir aborts sweep" true
        (Result.is_error
           (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
      Alcotest.(check bool) "valid evidence untouched on live symlink abort" true
        (Sys.file_exists p_valid);
      Alcotest.(check bool) "live symlink target untouched" true (Sys.file_exists live_target);
      Unix.unlink live_link;
      let outside_shard = Filename.concat outside "shard-bb" in
      let outside_blob = write_text ~root:outside_shard (shard_digest ^ ".json") "{}" in
      let p_ref = write_text ~root "bindings/ref.json" shard_digest in
      let shard_link = Filename.concat root "evidence/bb" in
      Unix.symlink outside_shard shard_link;
      Alcotest.(check bool) "symlink evidence shard during closure aborts sweep" true
        (Result.is_error
           (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
      Alcotest.(check bool) "valid evidence untouched on closure shard symlink abort" true
        (Sys.file_exists p_valid);
      Alcotest.(check bool) "outside shard blob untouched" true (Sys.file_exists outside_blob);
      Unix.unlink p_ref;
      Alcotest.(check bool) "unreferenced symlink evidence shard aborts sweep" true
        (Result.is_error
           (Gc.sweep_unreachable ~now ~in_flight_grace_sec:300.0 ~lane_addons_root:root ()));
      Alcotest.(check bool) "valid evidence untouched on candidate shard symlink abort" true
        (Sys.file_exists p_valid);
      Alcotest.(check bool) "outside shard blob still untouched" true
        (Sys.file_exists outside_blob)))

let create_native_owner ~workspace_root ~installation_id ~package_id =
  match Lane_addon_worker_state.create_owner ~workspace_root ~installation_id ~package_id with
  | Ok owner -> owner
  | Error detail -> Alcotest.fail detail

let ensure_native_state ~root owner =
  match Lane_addon_worker_state.ensure_native_directory ~root owner with
  | Ok state_dir -> state_dir
  | Error detail -> Alcotest.fail detail

let read_text path = In_channel.with_open_bin path In_channel.input_all

let test_prune_unclaimed_native_state () =
  with_temp_root "lane-native-state-gc-" (fun root ->
    (match Gc.prune_unclaimed_native_state ~lane_addons_root:root ~claimed_owners:[] with
     | Ok removed -> Alcotest.(check (list string)) "absent native-state" [] removed
     | Error detail -> Alcotest.fail detail);
    let owner_claimed =
      create_native_owner ~workspace_root:root ~installation_id:"inst-a" ~package_id:"pkg-a"
    in
    let owner_b =
      create_native_owner ~workspace_root:root ~installation_id:"inst-b" ~package_id:"pkg-b"
    in
    let owner_c =
      create_native_owner ~workspace_root:root ~installation_id:"inst-c" ~package_id:"pkg-c"
    in
    let claimed_state = ensure_native_state ~root owner_claimed in
    let b_state = ensure_native_state ~root owner_b in
    let c_state = ensure_native_state ~root owner_c in
    let claimed_dir = Filename.dirname claimed_state in
    let b_dir = Filename.dirname b_state in
    let c_dir = Filename.dirname c_state in
    let claimed_name = Lane_addon_worker_state.native_entry_name owner_claimed in
    let b_name = Lane_addon_worker_state.native_entry_name owner_b in
    let c_name = Lane_addon_worker_state.native_entry_name owner_c in
    Alcotest.(check string) "claimed dir uses native_entry_name" claimed_name
      (Filename.basename claimed_dir);
    let claimed_owner_file = Filename.concat claimed_dir "owner" in
    let expected_owner_text = read_text claimed_owner_file in
    let claimed_data = write_text ~root:claimed_state "data" "keep" in
    ignore (write_text ~root:b_state "data" "drop-b");
    ignore (write_text ~root:c_state "data" "drop-c");
    let expected_removed = List.sort String.compare [ b_name; c_name ] in
    (match
       Gc.prune_unclaimed_native_state ~lane_addons_root:root ~claimed_owners:[ owner_claimed ]
     with
     | Ok removed ->
         Alcotest.(check (list string)) "removed unclaimed hashed dirs" expected_removed removed
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "claimed dir stays" true (Sys.file_exists claimed_dir);
    Alcotest.(check string) "claimed owner file intact" expected_owner_text
      (read_text claimed_owner_file);
    Alcotest.(check string) "claimed state payload intact" "keep" (read_text claimed_data);
    Alcotest.(check bool) "unclaimed b dir gone" false (Sys.file_exists b_dir);
    Alcotest.(check bool) "unclaimed c dir gone" false (Sys.file_exists c_dir);
    with_temp_root "lane-native-state-outside-" (fun outside ->
      let owner_d =
        create_native_owner ~workspace_root:root ~installation_id:"inst-d" ~package_id:"pkg-d"
      in
      let d_state = ensure_native_state ~root owner_d in
      let d_dir = Filename.dirname d_state in
      ignore (write_text ~root:d_state "data" "keep-on-error");
      Unix.symlink outside (Filename.concat root "native-state/evil-link");
      Alcotest.(check bool) "symlink in native-state fails closed" true
        (Result.is_error
           (Gc.prune_unclaimed_native_state ~lane_addons_root:root
              ~claimed_owners:[ owner_claimed ]));
      Alcotest.(check bool) "unclaimed d untouched on fail-closed error" true
        (Sys.file_exists d_dir);
      Alcotest.(check bool) "outside symlink target untouched" true (Sys.file_exists outside)))

(* Sweeps on one domain, so that the files come in the same order each time.
   [at n] runs before each of them, where [n] came before it. Also answers how
   often it ran. *)
let sweep_step_by_step ?in_flight_grace_sec ~at root =
  let steps = ref 0 in
  let go_on () =
    let before = !steps in
    incr steps;
    at before
  in
  let swept =
    Gc.sweep_unreachable ?in_flight_grace_sec ~domains:1 ~go_on ~lane_addons_root:root ()
  in
  (swept, !steps)

let every_step (_ : int) = Ok ()

let test_gc_ends_where_it_is_told_to () =
  with_temp_root "lane-retained-gc-stop-" (fun root ->
    let path = write_text ~root ("evidence/aa/" ^ make_digest "aa" '1' ^ ".json") "{}" in
    set_mtime path 1.0;
    (* With this grace no file is old enough to go, so the sweep only reads. *)
    let _, reads = sweep_step_by_step ~in_flight_grace_sec:Float.max_float ~at:every_step root in
    List.iter
      (fun last ->
        let swept, _ =
          sweep_step_by_step ~at:(fun before -> if before = last then Error "stop" else Ok ()) root
        in
        Alcotest.(check bool) "the sweep ends" true (Result.is_error swept);
        Alcotest.(check bool) "and leaves the file to the next one" true (Sys.file_exists path))
      (List.init (reads + 1) Fun.id);
    let swept, _ = sweep_step_by_step ~at:every_step root in
    Alcotest.(check bool) "a sweep that may go on ends well" true (Result.is_ok swept);
    Alcotest.(check bool) "and deletes the file" false (Sys.file_exists path))

(* A server start chooses before it knows whether it goes on. *)
let test_gc_choosing_deletes_nothing () =
  with_temp_root "lane-retained-gc-choose-" (fun root ->
    let path = write_text ~root ("evidence/aa/" ^ make_digest "aa" '1' ^ ".json") "{}" in
    set_mtime path 1.0;
    match Gc.choose ~domains:1 ~lane_addons_root:root () with
    | Error detail -> Alcotest.fail detail
    | Ok chosen ->
      Alcotest.(check bool) "the chosen file is still there" true (Sys.file_exists path);
      Alcotest.(check bool) "deleting ends well" true (Result.is_ok (Gc.delete chosen));
      Alcotest.(check bool) "and takes the file" false (Sys.file_exists path))

(* Evidence that is read through the store moves from the area into its shard.
   Whenever that happens during a sweep, what the evidence names stays. *)
let test_gc_keeps_what_moving_evidence_names () =
  let listing = make_digest "aa" '1' in
  let picture = make_digest "bb" '1' in
  let store root =
    ignore (write_text ~root "actions/one.json" (Printf.sprintf {|{"evidence":"%s"}|} listing));
    let flat =
      write_text ~root ("evidence/" ^ listing ^ ".json")
        (Printf.sprintf {|{"picture":"%s"}|} picture)
    in
    let named = write_text ~root ("evidence/bb/" ^ picture ^ ".png") "png" in
    mkdir_p (Filename.concat root "evidence/aa");
    List.iter (fun path -> set_mtime path 1.0) [ flat; named ];
    (flat, named)
  in
  let sweep_with_move moment =
    with_temp_root "lane-retained-gc-move-" (fun root ->
      let flat, named = store root in
      let moved = Filename.concat root ("evidence/aa/" ^ listing ^ ".json") in
      let at before =
        if Some before = moment then Unix.rename flat moved;
        Ok ()
      in
      let _, steps = sweep_step_by_step ~at root in
      Alcotest.(check bool) "the picture stays" true (Sys.file_exists named);
      steps)
  in
  let steps = sweep_with_move None in
  List.iter (fun moment -> ignore (sweep_with_move (Some moment))) (List.init steps Fun.id)

let () =
  Alcotest.run "lane addon superseded"
    [ ( "section 4.1",
        [ Alcotest.test_case "a superseded released binding goes" `Quick test_superseded_release_goes;
          Alcotest.test_case "a live instance stays" `Quick test_live_instance_stays;
          Alcotest.test_case "an unreleased instance stays" `Quick test_unreleased_instance_stays;
          Alcotest.test_case "an ownerless instance stays" `Quick test_ownerless_instance_stays;
          Alcotest.test_case "an owner with an unreadable record stays" `Quick test_faulted_owner_stays;
          Alcotest.test_case "another visibility diverges" `Quick test_other_visibility_diverges;
          Alcotest.test_case "a future or unminted id never represents" `Quick test_unusable_time_never_represents;
          Alcotest.test_case "another revision is its own group" `Quick test_other_revision_is_its_own_group;
          Alcotest.test_case "a persistent binding of the same runtime goes" `Quick test_persistent_same_runtime_goes;
          Alcotest.test_case "a persistent binding of another runtime diverges" `Quick
            test_persistent_other_runtime_diverges;
          Alcotest.test_case "the persistent representative stays" `Quick test_persistent_representative_stays;
          Alcotest.test_case "an unreadable package stays" `Quick test_unreadable_package_stays ] );
      ( "section 4.3",
        [ Alcotest.test_case "only folders no instance claims go" `Quick test_unclaimed_folders ] );
      ( "layer one bytes",
        [ Alcotest.test_case "each instance's files are counted once" `Quick
            test_census_counts_each_instance_files ] );
      ( "retained gc",
        [ Alcotest.test_case "missing root and invalid grace" `Quick
            test_gc_missing_root_and_invalid_grace;
          Alcotest.test_case "flat and sharded retention, deletion and shard pruning" `Quick
            test_gc_flat_and_sharded_retention_deletion_and_shard_prune;
          Alcotest.test_case "transitive frozen bundle and sequence chain" `Quick
            test_gc_transitive_frozen_bundle_and_sequence_chain;
          Alcotest.test_case "a digest that two reads cut" `Quick
            test_gc_reads_a_digest_that_two_reads_cut;
          Alcotest.test_case "in-flight grace protects recent unreachable only" `Quick
            test_gc_in_flight_grace_protects_recent_unreachable_only;
          Alcotest.test_case "fail closed on unreadable record" `Quick
            test_gc_fail_closed_on_unreadable_record;
          Alcotest.test_case "fail closed on symlink and hardlink" `Quick
            test_gc_fail_closed_on_symlink_and_hardlink;
          Alcotest.test_case "fail closed on live and shard symlinks" `Quick
            test_gc_fail_closed_on_live_and_shard_symlinks;
          Alcotest.test_case "prune unclaimed native-state" `Quick
            test_prune_unclaimed_native_state;
          Alcotest.test_case "ends at the file where it is told to" `Quick
            test_gc_ends_where_it_is_told_to;
          Alcotest.test_case "choosing deletes nothing" `Quick test_gc_choosing_deletes_nothing;
          Alcotest.test_case "evidence that moves during the sweep" `Quick
            test_gc_keeps_what_moving_evidence_names ] ) ]
